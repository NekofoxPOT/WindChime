//! Hand-written bindings to Android NDK `libaaudio.so` (doc/08 §4.5), loaded dynamically at
//! runtime via `dlopen`/`dlsym` because AAudio only exists on Android 8.0 (API 26) and newer.
//!
//! Keeping the library optional lets the same APK run on Android 7.1 (API 24–25), where
//! [`is_available`] returns `false` and the audio engine transparently uses OpenSL ES instead.
//! Avoids `oboe-sys` CMake cross-compilation overhead, requires API 26+, reports the true
//! OS-negotiated sample rate via `AAudioStream_getSampleRate` (D8), and transparently recovers
//! from OS stream disconnects (phone calls, Bluetooth/headset switches, AudioFlinger restarts)
//! via `AAudioStreamBuilder_setErrorCallback` + stream state inspection.

#![allow(non_camel_case_types)]

use std::cell::UnsafeCell;
use std::ffi::{c_char, c_void};
use std::ptr::null_mut;
use std::sync::OnceLock;
use std::sync::atomic::{AtomicBool, Ordering};

use crate::ring::RealtimeConsumer;
use crate::sink::{AudioBackendKind, AudioSinkError, RealtimeOutputStream};

#[repr(C)]
struct AAudioStreamBuilder {
    _private: [u8; 0],
}

#[repr(C)]
struct AAudioStream {
    _private: [u8; 0],
}

type AAudioResult = i32;
type AAudioStreamState = i32;
type AAudioDataCallback = extern "C" fn(
    stream: *mut AAudioStream,
    user_data: *mut c_void,
    audio_data: *mut c_void,
    num_frames: i32,
) -> i32;
type AAudioErrorCallback =
    extern "C" fn(stream: *mut AAudioStream, user_data: *mut c_void, error: AAudioResult);

const AAUDIO_OK: AAudioResult = 0;
const AAUDIO_DIRECTION_OUTPUT: i32 = 0;
const AAUDIO_FORMAT_PCM_FLOAT: i32 = 2;
const AAUDIO_SHARING_MODE_SHARED: i32 = 0;
const AAUDIO_PERFORMANCE_MODE_NONE: i32 = 10;
const AAUDIO_USAGE_MEDIA: i32 = 1;
const AAUDIO_CONTENT_TYPE_MUSIC: i32 = 2;
const AAUDIO_CALLBACK_RESULT_CONTINUE: i32 = 0;

// Immutable Android NDK `aaudio_stream_state_t` constants (API 26+)
const AAUDIO_STREAM_STATE_OPEN: AAudioStreamState = 2;
const AAUDIO_STREAM_STATE_STARTING: AAudioStreamState = 3;
const AAUDIO_STREAM_STATE_STARTED: AAudioStreamState = 4;
const AAUDIO_STREAM_STATE_PAUSING: AAudioStreamState = 5;
const AAUDIO_STREAM_STATE_PAUSED: AAudioStreamState = 6;
const AAUDIO_STREAM_STATE_FLUSHED: AAudioStreamState = 8;
const AAUDIO_STREAM_STATE_STOPPED: AAudioStreamState = 10;
const AAUDIO_STREAM_STATE_CLOSING: AAudioStreamState = 11;
const AAUDIO_STREAM_STATE_CLOSED: AAudioStreamState = 12;
const AAUDIO_STREAM_STATE_DISCONNECTED: AAudioStreamState = 13;

const RTLD_NOW: i32 = 2;

#[link(name = "dl")]
extern "C" {
    fn dlopen(filename: *const c_char, flags: i32) -> *mut c_void;
    fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
}

type FnCreateStreamBuilder =
    unsafe extern "C" fn(builder: *mut *mut AAudioStreamBuilder) -> AAudioResult;
type FnBuilderDelete = unsafe extern "C" fn(builder: *mut AAudioStreamBuilder) -> AAudioResult;
type FnBuilderSetI32 = unsafe extern "C" fn(builder: *mut AAudioStreamBuilder, value: i32);
type FnBuilderSetDataCallback = unsafe extern "C" fn(
    builder: *mut AAudioStreamBuilder,
    callback: AAudioDataCallback,
    user_data: *mut c_void,
);
type FnBuilderSetErrorCallback = unsafe extern "C" fn(
    builder: *mut AAudioStreamBuilder,
    callback: AAudioErrorCallback,
    user_data: *mut c_void,
);
type FnBuilderOpenStream = unsafe extern "C" fn(
    builder: *mut AAudioStreamBuilder,
    stream: *mut *mut AAudioStream,
) -> AAudioResult;
type FnStreamGetI32 = unsafe extern "C" fn(stream: *mut AAudioStream) -> i32;
type FnStreamAction = unsafe extern "C" fn(stream: *mut AAudioStream) -> AAudioResult;

/// Resolved `libaaudio.so` entry points. All fields are `Copy` function pointers; the table
/// is initialized once and never mutated, so it is safe to share across threads.
struct AAudioApi {
    create_stream_builder: FnCreateStreamBuilder,
    builder_delete: FnBuilderDelete,
    builder_set_direction: FnBuilderSetI32,
    builder_set_sharing_mode: FnBuilderSetI32,
    builder_set_sample_rate: FnBuilderSetI32,
    builder_set_channel_count: FnBuilderSetI32,
    builder_set_format: FnBuilderSetI32,
    builder_set_performance_mode: FnBuilderSetI32,
    builder_set_usage: FnBuilderSetI32,
    builder_set_content_type: FnBuilderSetI32,
    builder_set_data_callback: FnBuilderSetDataCallback,
    builder_set_error_callback: FnBuilderSetErrorCallback,
    builder_open_stream: FnBuilderOpenStream,
    stream_get_sample_rate: FnStreamGetI32,
    stream_get_state: FnStreamGetI32,
    stream_request_start: FnStreamAction,
    stream_request_pause: FnStreamAction,
    stream_request_stop: FnStreamAction,
    stream_close: FnStreamAction,
}

unsafe impl Send for AAudioApi {}
unsafe impl Sync for AAudioApi {}

static API: OnceLock<Option<AAudioApi>> = OnceLock::new();

unsafe fn load_symbol<T: Copy>(handle: *mut c_void, name: &[u8]) -> Option<T> {
    let symbol = unsafe { dlsym(handle, name.as_ptr().cast::<c_char>()) };
    if symbol.is_null() {
        return None;
    }
    Some(unsafe { std::mem::transmute_copy::<*mut c_void, T>(&symbol) })
}

fn load_api() -> Option<AAudioApi> {
    unsafe {
        let handle = dlopen(c"libaaudio.so".as_ptr(), RTLD_NOW);
        if handle.is_null() {
            return None;
        }
        // Resolve every symbol we need; a partial table is treated as unavailable so we
        // never call through a null entry point.
        Some(AAudioApi {
            create_stream_builder: load_symbol(handle, b"AAudio_createStreamBuilder\0")?,
            builder_delete: load_symbol(handle, b"AAudioStreamBuilder_delete\0")?,
            builder_set_direction: load_symbol(handle, b"AAudioStreamBuilder_setDirection\0")?,
            builder_set_sharing_mode: load_symbol(
                handle,
                b"AAudioStreamBuilder_setSharingMode\0",
            )?,
            builder_set_sample_rate: load_symbol(handle, b"AAudioStreamBuilder_setSampleRate\0")?,
            builder_set_channel_count: load_symbol(
                handle,
                b"AAudioStreamBuilder_setChannelCount\0",
            )?,
            builder_set_format: load_symbol(handle, b"AAudioStreamBuilder_setFormat\0")?,
            builder_set_performance_mode: load_symbol(
                handle,
                b"AAudioStreamBuilder_setPerformanceMode\0",
            )?,
            builder_set_usage: load_symbol(handle, b"AAudioStreamBuilder_setUsage\0")?,
            builder_set_content_type: load_symbol(
                handle,
                b"AAudioStreamBuilder_setContentType\0",
            )?,
            builder_set_data_callback: load_symbol(
                handle,
                b"AAudioStreamBuilder_setDataCallback\0",
            )?,
            builder_set_error_callback: load_symbol(
                handle,
                b"AAudioStreamBuilder_setErrorCallback\0",
            )?,
            builder_open_stream: load_symbol(handle, b"AAudioStreamBuilder_openStream\0")?,
            stream_get_sample_rate: load_symbol(handle, b"AAudioStream_getSampleRate\0")?,
            stream_get_state: load_symbol(handle, b"AAudioStream_getState\0")?,
            stream_request_start: load_symbol(handle, b"AAudioStream_requestStart\0")?,
            stream_request_pause: load_symbol(handle, b"AAudioStream_requestPause\0")?,
            stream_request_stop: load_symbol(handle, b"AAudioStream_requestStop\0")?,
            stream_close: load_symbol(handle, b"AAudioStream_close\0")?,
        })
    }
}

fn api() -> Option<&'static AAudioApi> {
    API.get_or_init(load_api).as_ref()
}

/// Whether `libaaudio.so` is present on this device (Android 8.0 / API 26 and newer).
pub fn is_available() -> bool {
    api().is_some()
}

/// Shared callback context kept alive across AAudio stream reopenings so the bound
/// lock-free `rtrb` [`RealtimeConsumer`] survives phone calls & route changes seamlessly.
struct AAudioCallbackContext {
    consumer: UnsafeCell<RealtimeConsumer>,
    disconnected: AtomicBool,
}

extern "C" fn aaudio_data_callback(
    _stream: *mut AAudioStream,
    user_data: *mut c_void,
    audio_data: *mut c_void,
    num_frames: i32,
) -> i32 {
    if user_data.is_null() || audio_data.is_null() || num_frames <= 0 {
        return AAUDIO_CALLBACK_RESULT_CONTINUE;
    }
    let ctx = unsafe { &*(user_data as *const AAudioCallbackContext) };
    let consumer = unsafe { &mut *ctx.consumer.get() };
    let sample_count = (num_frames as usize) * 2;
    let out_slice = unsafe { std::slice::from_raw_parts_mut(audio_data as *mut f32, sample_count) };
    consumer.fill_stereo_output(out_slice);
    AAUDIO_CALLBACK_RESULT_CONTINUE
}

/// Lock-free, allocation-free AAudio error callback: ONLY sets an atomic disconnect flag.
/// Actual `AAudioStream_close` + reopen happens safely on the non-RT decode worker thread.
extern "C" fn aaudio_error_callback(
    _stream: *mut AAudioStream,
    user_data: *mut c_void,
    _error: AAudioResult,
) {
    if user_data.is_null() {
        return;
    }
    let ctx = unsafe { &*(user_data as *const AAudioCallbackContext) };
    ctx.disconnected.store(true, Ordering::Release);
}

pub struct AAudioOutputStream {
    stream: *mut AAudioStream,
    ctx_ptr: *mut AAudioCallbackContext,
    requested_sample_rate_hz: u32,
    actual_sample_rate_hz: u32,
}

unsafe impl Send for AAudioOutputStream {}

impl AAudioOutputStream {
    pub fn open(
        requested_sample_rate_hz: u32,
        consumer: RealtimeConsumer,
    ) -> Result<Self, AudioSinkError> {
        Self::open_or_return(requested_sample_rate_hz, consumer).map_err(|(e, _)| e)
    }

    pub fn open_or_return(
        requested_sample_rate_hz: u32,
        consumer: RealtimeConsumer,
    ) -> Result<Self, (AudioSinkError, RealtimeConsumer)> {
        let ctx_ptr = Box::into_raw(Box::new(AAudioCallbackContext {
            consumer: UnsafeCell::new(consumer),
            disconnected: AtomicBool::new(false),
        }));

        match Self::open_raw_stream(requested_sample_rate_hz, ctx_ptr) {
            Ok((stream, actual_sr)) => Ok(Self {
                stream,
                ctx_ptr,
                requested_sample_rate_hz,
                actual_sample_rate_hz: actual_sr,
            }),
            Err(err) => {
                let ctx = unsafe { Box::from_raw(ctx_ptr) };
                Err((err, ctx.consumer.into_inner()))
            }
        }
    }

    fn open_raw_stream(
        requested_sample_rate_hz: u32,
        ctx_ptr: *mut AAudioCallbackContext,
    ) -> Result<(*mut AAudioStream, u32), AudioSinkError> {
        let api = api().ok_or_else(|| {
            AudioSinkError::BackendFailure(
                "libaaudio.so unavailable on this device (requires Android 8.0 / API 26+)".into(),
            )
        })?;
        let mut builder: *mut AAudioStreamBuilder = null_mut();
        let rc = unsafe { (api.create_stream_builder)(&mut builder) };
        if rc != AAUDIO_OK || builder.is_null() {
            return Err(AudioSinkError::BackendFailure(format!(
                "AAudio_createStreamBuilder failed ({rc})"
            )));
        }

        let mut stream: *mut AAudioStream = null_mut();
        unsafe {
            (api.builder_set_direction)(builder, AAUDIO_DIRECTION_OUTPUT);
            (api.builder_set_sharing_mode)(builder, AAUDIO_SHARING_MODE_SHARED);
            (api.builder_set_channel_count)(builder, 2);
            (api.builder_set_format)(builder, AAUDIO_FORMAT_PCM_FLOAT);
            (api.builder_set_performance_mode)(builder, AAUDIO_PERFORMANCE_MODE_NONE);
            (api.builder_set_usage)(builder, AAUDIO_USAGE_MEDIA);
            (api.builder_set_content_type)(builder, AAUDIO_CONTENT_TYPE_MUSIC);
            if requested_sample_rate_hz > 0 {
                (api.builder_set_sample_rate)(builder, requested_sample_rate_hz as i32);
            }
            (api.builder_set_data_callback)(
                builder,
                aaudio_data_callback,
                ctx_ptr as *mut c_void,
            );
            (api.builder_set_error_callback)(
                builder,
                aaudio_error_callback,
                ctx_ptr as *mut c_void,
            );
        }

        let open_rc = unsafe { (api.builder_open_stream)(builder, &mut stream) };
        unsafe {
            (api.builder_delete)(builder);
        }

        if open_rc != AAUDIO_OK || stream.is_null() {
            return Err(AudioSinkError::BackendFailure(format!(
                "AAudioStreamBuilder_openStream failed ({open_rc})"
            )));
        }

        let actual_sr = unsafe { (api.stream_get_sample_rate)(stream) }.max(8_000) as u32;
        Ok((stream, actual_sr))
    }

    fn close_current_stream(&mut self) {
        if !self.stream.is_null() {
            let Some(api) = api() else {
                self.stream = null_mut();
                return;
            };
            unsafe {
                let _ = (api.stream_request_stop)(self.stream);
                // `AAudioStream_close` blocks until data/error callbacks have fully exited,
                // guaranteeing exclusive safety before reusing or dropping `ctx_ptr`.
                let _ = (api.stream_close)(self.stream);
            }
            self.stream = null_mut();
        }
    }

    fn raw_state(&self) -> AAudioStreamState {
        if self.stream.is_null() {
            return AAUDIO_STREAM_STATE_CLOSED;
        }
        match api() {
            Some(api) => unsafe { (api.stream_get_state)(self.stream) },
            None => AAUDIO_STREAM_STATE_CLOSED,
        }
    }
}

impl RealtimeOutputStream for AAudioOutputStream {
    fn backend_kind(&self) -> AudioBackendKind {
        AudioBackendKind::AAudio
    }

    fn actual_sample_rate_hz(&self) -> u32 {
        self.actual_sample_rate_hz
    }

    fn is_disconnected(&self) -> bool {
        if self.stream.is_null() {
            return true;
        }
        let flagged = unsafe { (*self.ctx_ptr).disconnected.load(Ordering::Acquire) };
        if flagged {
            return true;
        }
        matches!(
            self.raw_state(),
            AAUDIO_STREAM_STATE_DISCONNECTED
                | AAUDIO_STREAM_STATE_CLOSING
                | AAUDIO_STREAM_STATE_CLOSED
        )
    }

    fn start(&mut self) -> Result<(), AudioSinkError> {
        if self.is_disconnected() {
            let _ = self.recover_stream()?;
            return Ok(());
        }
        let Some(api) = api() else {
            return Err(AudioSinkError::BackendFailure(
                "libaaudio.so unavailable on this device".into(),
            ));
        };
        let rc = unsafe { (api.stream_request_start)(self.stream) };
        if rc != AAUDIO_OK {
            // Stream may have just disconnected right before requestStart -> reopen transparently!
            let _ = self.recover_stream()?;
        }
        Ok(())
    }

    fn pause(&mut self) -> Result<(), AudioSinkError> {
        if self.stream.is_null() || self.is_disconnected() {
            return Ok(());
        }
        let state = self.raw_state();
        if state == AAUDIO_STREAM_STATE_PAUSED
            || state == AAUDIO_STREAM_STATE_PAUSING
            || state == AAUDIO_STREAM_STATE_STOPPED
            || state == AAUDIO_STREAM_STATE_OPEN
        {
            return Ok(());
        }
        let Some(api) = api() else {
            return Err(AudioSinkError::BackendFailure(
                "libaaudio.so unavailable on this device".into(),
            ));
        };
        let rc = unsafe { (api.stream_request_pause)(self.stream) };
        if rc != AAUDIO_OK {
            return Err(AudioSinkError::BackendFailure(format!(
                "AAudioStream_requestPause failed ({rc})"
            )));
        }
        Ok(())
    }

    fn stop(&mut self) -> Result<(), AudioSinkError> {
        if self.stream.is_null() {
            return Ok(());
        }
        let Some(api) = api() else {
            return Err(AudioSinkError::BackendFailure(
                "libaaudio.so unavailable on this device".into(),
            ));
        };
        let rc = unsafe { (api.stream_request_stop)(self.stream) };
        if rc != AAUDIO_OK {
            return Err(AudioSinkError::BackendFailure(format!(
                "AAudioStream_requestStop failed ({rc})"
            )));
        }
        Ok(())
    }

    fn ensure_running(&mut self) -> Result<u32, AudioSinkError> {
        if self.is_disconnected() {
            return self.recover_stream();
        }
        let state = self.raw_state();
        if state == AAUDIO_STREAM_STATE_STARTED || state == AAUDIO_STREAM_STATE_STARTING {
            return Ok(self.actual_sample_rate_hz);
        }
        if matches!(
            state,
            AAUDIO_STREAM_STATE_OPEN
                | AAUDIO_STREAM_STATE_PAUSED
                | AAUDIO_STREAM_STATE_PAUSING
                | AAUDIO_STREAM_STATE_FLUSHED
                | AAUDIO_STREAM_STATE_STOPPED
        ) {
            let Some(api) = api() else {
                return self.recover_stream();
            };
            let rc = unsafe { (api.stream_request_start)(self.stream) };
            if rc == AAUDIO_OK {
                return Ok(self.actual_sample_rate_hz);
            }
        }
        self.recover_stream()
    }

    fn recover_stream(&mut self) -> Result<u32, AudioSinkError> {
        self.close_current_stream();
        unsafe {
            (*self.ctx_ptr).disconnected.store(false, Ordering::Release);
        }
        match Self::open_raw_stream(self.requested_sample_rate_hz, self.ctx_ptr) {
            Ok((new_stream, actual_sr)) => {
                self.stream = new_stream;
                self.actual_sample_rate_hz = actual_sr;
                let start_rc = match api() {
                    Some(api) => unsafe { (api.stream_request_start)(self.stream) },
                    None => return Err(AudioSinkError::BackendFailure(
                        "libaaudio.so unavailable on this device".into(),
                    )),
                };
                if start_rc != AAUDIO_OK {
                    unsafe {
                        (*self.ctx_ptr).disconnected.store(true, Ordering::Release);
                    }
                    return Err(AudioSinkError::BackendFailure(format!(
                        "AAudioStream_requestStart after reopen failed ({start_rc})"
                    )));
                }
                Ok(actual_sr)
            }
            Err(err) => {
                // Keep `ctx_ptr` alive and flagged disconnected so the next retry succeeds
                // as soon as the phone call / third-party exclusive audio lock finishes!
                unsafe {
                    (*self.ctx_ptr).disconnected.store(true, Ordering::Release);
                }
                Err(err)
            }
        }
    }

    fn into_consumer(mut self: Box<Self>) -> Option<RealtimeConsumer> {
        self.close_current_stream();
        if self.ctx_ptr.is_null() {
            return None;
        }
        let ctx = unsafe { Box::from_raw(self.ctx_ptr) };
        self.ctx_ptr = null_mut();
        Some(ctx.consumer.into_inner())
    }
}

impl Drop for AAudioOutputStream {
    fn drop(&mut self) {
        self.close_current_stream();
        if !self.ctx_ptr.is_null() {
            unsafe {
                drop(Box::from_raw(self.ctx_ptr));
            }
            self.ctx_ptr = null_mut();
        }
    }
}
