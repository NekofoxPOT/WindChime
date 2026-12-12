//! AAudio (Android NDK) output, resolved **dynamically** through `dlopen`/`dlsym`.
//!
//! `libaaudio.so` only exists from Android 8.1 (API 26). The `android-nougat` branch
//! (D11) must keep installable on Android 7.0, so the symbol table is loaded at runtime:
//! on API 24/25 [`AAudioOutputStream::is_available`] reports `false` and the caller can
//! fall back to the OpenSL ES sink. This keeps the produced `.so` free of a static
//! `DT_NEEDED` entry for `libaaudio`, which would otherwise make the Rust library fail
//! to load on Android 7 even before Flutter starts.
//!
//! The data callback still runs on the platform audio thread and MUST stay real-time:
//! it only drains the lock-free [`RealtimeConsumer`] — no locks, heap allocation, I/O,
//! logging or FFI calls into Flutter.

use std::ffi::{c_char, c_void, CStr};
use std::ptr::null_mut;
use std::sync::OnceLock;

use crate::ring::RealtimeConsumer;
use crate::sink::{AudioBackendKind, AudioSinkError, RealtimeOutputStream};

/// Opaque `AAudioStreamBuilder` (NDK `aaudio/AAudio.h`).
#[repr(C)]
pub struct AAudioStreamBuilder_ {
    _private: [u8; 0],
}

/// Opaque `AAudioStream` (NDK `aaudio/AAudio.h`).
#[repr(C)]
pub struct AAudioStream_ {
    _private: [u8; 0],
}

pub type AAudioStreamBuilder = *mut AAudioStreamBuilder_;
pub type AAudioStream = *mut AAudioStream_;

pub type AAudioDataCallback =
    unsafe extern "C" fn(AAudioStream, *mut c_void, *mut c_void, i32) -> i32;

const AAUDIO_OK: i32 = 0;
const AAUDIO_FORMAT_PCM_FLOAT: i32 = 2;
const AAUDIO_DIRECTION_OUTPUT: i32 = 0;
const AAUDIO_SHARING_MODE_SHARED: i32 = 0;
const AAUDIO_PERFORMANCE_MODE_NONE: i32 = 10;
const AAUDIO_USAGE_MEDIA: i32 = 1;
const AAUDIO_CONTENT_TYPE_MUSIC: i32 = 2;
const AAUDIO_CALLBACK_RESULT_CONTINUE: i32 = 0;

const RTLD_NOW: i32 = 2;

#[link(name = "dl")]
extern "C" {
    fn dlopen(filename: *const c_char, flags: i32) -> *mut c_void;
    fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
}

type CreateStreamBuilder = unsafe extern "C" fn(*mut AAudioStreamBuilder) -> i32;
type BuilderDelete = unsafe extern "C" fn(AAudioStreamBuilder);
type BuilderSetInt = unsafe extern "C" fn(AAudioStreamBuilder, i32) -> i32;
type BuilderSetCallback =
    unsafe extern "C" fn(AAudioStreamBuilder, Option<AAudioDataCallback>, *mut c_void) -> i32;
type BuilderOpen = unsafe extern "C" fn(AAudioStreamBuilder, *mut AAudioStream) -> i32;
type StreamGetSampleRate = unsafe extern "C" fn(AAudioStream) -> i32;
type StreamRequest = unsafe extern "C" fn(AAudioStream) -> i32;
type StreamClose = unsafe extern "C" fn(AAudioStream);

/// Resolved `libaaudio.so` entry points, loaded once per process.
struct AaudioApi {
    create_stream_builder: CreateStreamBuilder,
    builder_delete: BuilderDelete,
    builder_set_direction: BuilderSetInt,
    builder_set_sharing_mode: BuilderSetInt,
    builder_set_sample_rate: BuilderSetInt,
    builder_set_channel_count: BuilderSetInt,
    builder_set_format: BuilderSetInt,
    builder_set_performance_mode: BuilderSetInt,
    builder_set_usage: BuilderSetInt,
    builder_set_content_type: BuilderSetInt,
    builder_set_data_callback: BuilderSetCallback,
    builder_open_stream: BuilderOpen,
    stream_get_sample_rate: StreamGetSampleRate,
    stream_request_start: StreamRequest,
    stream_request_pause: StreamRequest,
    stream_request_stop: StreamRequest,
    stream_close: StreamClose,
}

static API: OnceLock<Option<AaudioApi>> = OnceLock::new();

fn api() -> Option<&'static AaudioApi> {
    API.get_or_init(|| unsafe { load_api() }).as_ref()
}

unsafe fn load_api() -> Option<AaudioApi> {
    let handle = dlopen(c"libaaudio.so".as_ptr(), RTLD_NOW);
    if handle.is_null() {
        return None;
    }
    Some(AaudioApi {
        create_stream_builder: load_symbol(handle, c"AAudio_createStreamBuilder")?,
        builder_delete: load_symbol(handle, c"AAudioStreamBuilder_delete")?,
        builder_set_direction: load_symbol(handle, c"AAudioStreamBuilder_setDirection")?,
        builder_set_sharing_mode: load_symbol(handle, c"AAudioStreamBuilder_setSharingMode")?,
        builder_set_sample_rate: load_symbol(handle, c"AAudioStreamBuilder_setSampleRate")?,
        builder_set_channel_count: load_symbol(handle, c"AAudioStreamBuilder_setChannelCount")?,
        builder_set_format: load_symbol(handle, c"AAudioStreamBuilder_setFormat")?,
        builder_set_performance_mode: load_symbol(
            handle,
            c"AAudioStreamBuilder_setPerformanceMode",
        )?,
        builder_set_usage: load_symbol(handle, c"AAudioStreamBuilder_setUsage")?,
        builder_set_content_type: load_symbol(handle, c"AAudioStreamBuilder_setContentType")?,
        builder_set_data_callback: load_symbol(handle, c"AAudioStreamBuilder_setDataCallback")?,
        builder_open_stream: load_symbol(handle, c"AAudioStreamBuilder_openStream")?,
        stream_get_sample_rate: load_symbol(handle, c"AAudioStream_getSampleRate")?,
        stream_request_start: load_symbol(handle, c"AAudioStream_requestStart")?,
        stream_request_pause: load_symbol(handle, c"AAudioStream_requestPause")?,
        stream_request_stop: load_symbol(handle, c"AAudioStream_requestStop")?,
        stream_close: load_symbol(handle, c"AAudioStream_close")?,
    })
}

unsafe fn load_symbol<T: Copy>(handle: *mut c_void, name: &'static CStr) -> Option<T> {
    let symbol = dlsym(handle, name.as_ptr());
    if symbol.is_null() {
        return None;
    }
    debug_assert_eq!(
        std::mem::size_of::<*mut c_void>(),
        std::mem::size_of::<T>(),
        "dlsym result must be a raw pointer-sized value"
    );
    Some(std::mem::transmute_copy(&symbol))
}

/// Real-time data callback delivered on the AAudio-owned audio thread.
unsafe extern "C" fn on_audio_data(
    _stream: AAudioStream,
    user_data: *mut c_void,
    audio_data: *mut c_void,
    num_frames: i32,
) -> i32 {
    if user_data.is_null() || audio_data.is_null() || num_frames <= 0 {
        return AAUDIO_CALLBACK_RESULT_CONTINUE;
    }
    let consumer = &mut *(user_data as *mut RealtimeConsumer);
    let sample_count = (num_frames as usize).saturating_mul(2);
    let output = std::slice::from_raw_parts_mut(audio_data as *mut f32, sample_count);
    consumer.fill_stereo_output(output);
    AAUDIO_CALLBACK_RESULT_CONTINUE
}

/// Frees the builder on every early-return path (`openStream` may fail, etc.).
struct BuilderGuard {
    api: &'static AaudioApi,
    builder: AAudioStreamBuilder,
}

impl Drop for BuilderGuard {
    fn drop(&mut self) {
        if !self.builder.is_null() {
            unsafe { (self.api.builder_delete)(self.builder) }
        }
    }
}

fn backend_error(what: &str, rc: i32) -> AudioSinkError {
    AudioSinkError::BackendFailure(format!("{what} failed (AAudio result {rc})"))
}

fn check(what: &str, rc: i32) -> Result<(), AudioSinkError> {
    if rc == AAUDIO_OK {
        Ok(())
    } else {
        Err(backend_error(what, rc))
    }
}

pub struct AAudioOutputStream {
    api: &'static AaudioApi,
    stream: AAudioStream,
    consumer_ptr: *mut c_void,
    actual_sample_rate_hz: u32,
}

// The stream is opened, started and closed from the engine thread while the callback is
// delivered on an AAudio-owned thread; the raw handles stay valid for `self`'s lifetime.
unsafe impl Send for AAudioOutputStream {}

impl AAudioOutputStream {
    /// `true` when `libaaudio.so` (API 26+) is present and every required symbol resolved.
    pub fn is_available() -> bool {
        api().is_some()
    }

    pub fn open(
        requested_sample_rate_hz: u32,
        consumer: RealtimeConsumer,
    ) -> Result<Self, AudioSinkError> {
        let api = api().ok_or_else(|| {
            AudioSinkError::BackendFailure(
                "libaaudio.so is not available on this Android release (pre-API 26)".to_string(),
            )
        })?;

        let mut builder: AAudioStreamBuilder = null_mut();
        let rc = unsafe { (api.create_stream_builder)(&mut builder) };
        check("AAudio_createStreamBuilder", rc)?;
        if builder.is_null() {
            return Err(AudioSinkError::BackendFailure(
                "AAudio_createStreamBuilder returned a null builder".to_string(),
            ));
        }
        let _builder_guard = BuilderGuard { api, builder };

        let consumer_ptr = Box::into_raw(Box::new(consumer)).cast::<c_void>();
        let rc = unsafe {
            let _ = (api.builder_set_direction)(builder, AAUDIO_DIRECTION_OUTPUT);
            let _ = (api.builder_set_sharing_mode)(builder, AAUDIO_SHARING_MODE_SHARED);
            let _ = (api.builder_set_sample_rate)(builder, requested_sample_rate_hz as i32);
            let _ = (api.builder_set_channel_count)(builder, 2);
            let _ = (api.builder_set_format)(builder, AAUDIO_FORMAT_PCM_FLOAT);
            let _ = (api.builder_set_performance_mode)(builder, AAUDIO_PERFORMANCE_MODE_NONE);
            let _ = (api.builder_set_usage)(builder, AAUDIO_USAGE_MEDIA);
            let _ = (api.builder_set_content_type)(builder, AAUDIO_CONTENT_TYPE_MUSIC);
            (api.builder_set_data_callback)(builder, Some(on_audio_data), consumer_ptr)
        };
        if rc != AAUDIO_OK {
            unsafe { drop(Box::from_raw(consumer_ptr.cast::<RealtimeConsumer>())) };
            return Err(backend_error("AAudioStreamBuilder_setDataCallback", rc));
        }

        let mut stream: AAudioStream = null_mut();
        let rc = unsafe { (api.builder_open_stream)(builder, &mut stream) };
        if rc != AAUDIO_OK {
            unsafe { drop(Box::from_raw(consumer_ptr.cast::<RealtimeConsumer>())) };
            return Err(backend_error("AAudioStreamBuilder_openStream", rc));
        }
        if stream.is_null() {
            unsafe { drop(Box::from_raw(consumer_ptr.cast::<RealtimeConsumer>())) };
            return Err(AudioSinkError::BackendFailure(
                "AAudioStreamBuilder_openStream returned a null stream".to_string(),
            ));
        }

        let actual_sample_rate_hz = unsafe { (api.stream_get_sample_rate)(stream) };
        if actual_sample_rate_hz <= 0 {
            unsafe {
                (api.stream_close)(stream);
                drop(Box::from_raw(consumer_ptr.cast::<RealtimeConsumer>()));
            }
            return Err(AudioSinkError::BackendFailure(format!(
                "AAudioStream_getSampleRate returned {actual_sample_rate_hz}"
            )));
        }

        let rc = unsafe { (api.stream_request_start)(stream) };
        if rc != AAUDIO_OK {
            unsafe {
                (api.stream_close)(stream);
                drop(Box::from_raw(consumer_ptr.cast::<RealtimeConsumer>()));
            }
            return Err(backend_error("AAudioStream_requestStart", rc));
        }

        Ok(Self {
            api,
            stream,
            consumer_ptr,
            actual_sample_rate_hz: actual_sample_rate_hz as u32,
        })
    }
}

impl RealtimeOutputStream for AAudioOutputStream {
    fn backend_kind(&self) -> AudioBackendKind {
        AudioBackendKind::AAudio
    }

    fn actual_sample_rate_hz(&self) -> u32 {
        self.actual_sample_rate_hz
    }

    fn start(&mut self) -> Result<(), AudioSinkError> {
        let rc = unsafe { (self.api.stream_request_start)(self.stream) };
        check("AAudioStream_requestStart", rc)
    }

    fn pause(&mut self) -> Result<(), AudioSinkError> {
        let rc = unsafe { (self.api.stream_request_pause)(self.stream) };
        check("AAudioStream_requestPause", rc)
    }

    fn stop(&mut self) -> Result<(), AudioSinkError> {
        let rc = unsafe { (self.api.stream_request_stop)(self.stream) };
        check("AAudioStream_requestStop", rc)
    }
}

impl Drop for AAudioOutputStream {
    fn drop(&mut self) {
        unsafe {
            if !self.stream.is_null() {
                let _ = (self.api.stream_request_stop)(self.stream);
                (self.api.stream_close)(self.stream);
            }
            if !self.consumer_ptr.is_null() {
                drop(Box::from_raw(self.consumer_ptr.cast::<RealtimeConsumer>()));
                self.consumer_ptr = null_mut();
            }
        }
    }
}
