//! Runtime-dynamically-loaded bindings to Android NDK `libaaudio.so` (doc/08 §4.5, D11).
//!
//! CRITICAL FOR ANDROID 7 (API 24–25) COMPATIBILITY:
//! `libaaudio.so` does NOT exist on Android 7.x, so we MUST NEVER emit a static
//! `DT_NEEDED: libaaudio.so` linker entry (`#[link(name = "aaudio")]`). Instead we load
//! `libaaudio.so` via `dlopen` / `dlsym` at runtime once (`OnceLock`):
//! - API 24–25 (Android 7): `is_aaudio_available()` returns `false` -> engine uses OpenSL ES.
//! - API 26–27 (Android 8.x): resolves core API 26 symbols; optional API 28 `setUsage` /
//!   `setContentType` are skipped safely when absent.
//! - API 28+ (Android 9–17): resolves full symbol set including `POWER_SAVING` (`DEEP_BUFFER`),
//!   `USAGE_MEDIA`, and `CONTENT_TYPE_MUSIC` for Hi-Fi DAC direct sample-rate bypass.

#![allow(non_camel_case_types)]

use std::cell::UnsafeCell;
use std::ffi::{c_char, c_int, c_void, CStr};
use std::ptr::null_mut;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::OnceLock;

use crate::ring::RealtimeConsumer;
use crate::sink::{
    candidate_output_sample_rates, normalize_target_sample_rate, AudioBackendKind, AudioSinkError,
    RealtimeOutputStream,
};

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
/// Routes AAudio through `AUDIO_OUTPUT_FLAG_DEEP_BUFFER (0x8)` instead of `PRIMARY (0x2)`:
/// required by Android Hi-Fi / DAP audio policies (e.g. MediaTek/Moondrop MIAD01
/// `hifiAudio_addOutput`) to unlock native DAC sample-rate switching without 48 kHz SRC,
/// while also reducing screen-off power draw and xrun risk during music playback.
const AAUDIO_PERFORMANCE_MODE_POWER_SAVING: i32 = 11;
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

// POSIX dlopen flags on Android bionic
const RTLD_NOW: c_int = 0x0002;
const RTLD_LOCAL: c_int = 0x0000;

#[link(name = "dl")]
extern "C" {
    fn dlopen(filename: *const c_char, flags: c_int) -> *mut c_void;
    fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
}

extern "C" {
    fn __system_property_get(name: *const c_char, value: *mut c_char) -> c_int;
}

type FnCreateStreamBuilder =
    unsafe extern "C" fn(builder: *mut *mut AAudioStreamBuilder) -> AAudioResult;
type FnDeleteStreamBuilder =
    unsafe extern "C" fn(builder: *mut AAudioStreamBuilder) -> AAudioResult;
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

struct AAudioFns {
    create_stream_builder: FnCreateStreamBuilder,
    delete_stream_builder: FnDeleteStreamBuilder,
    set_direction: FnBuilderSetI32,
    set_sharing_mode: FnBuilderSetI32,
    set_sample_rate: FnBuilderSetI32,
    set_channel_count: FnBuilderSetI32,
    set_format: FnBuilderSetI32,
    set_performance_mode: FnBuilderSetI32,
    /// Optional API 28+ (Android 9) symbol
    set_usage: Option<FnBuilderSetI32>,
    /// Optional API 28+ (Android 9) symbol
    set_content_type: Option<FnBuilderSetI32>,
    set_data_callback: FnBuilderSetDataCallback,
    set_error_callback: FnBuilderSetErrorCallback,
    open_stream: FnBuilderOpenStream,
    get_sample_rate: FnStreamGetI32,
    get_state: FnStreamGetI32,
    request_start: FnStreamAction,
    request_pause: FnStreamAction,
    request_stop: FnStreamAction,
    close: FnStreamAction,
}

unsafe impl Send for AAudioFns {}
unsafe impl Sync for AAudioFns {}

static AAUDIO_FNS: OnceLock<Option<AAudioFns>> = OnceLock::new();

/// Queries Android's runtime API level (`ro.build.version.sdk`, safe since API 3).
pub fn android_api_level() -> i32 {
    let mut buf = [0u8; 92];
    let len = unsafe {
        __system_property_get(
            c"ro.build.version.sdk".as_ptr(),
            buf.as_mut_ptr() as *mut c_char,
        )
    };
    if len <= 0 {
        return 0;
    }
    let slice = &buf[..(len as usize).min(buf.len() - 1)];
    std::str::from_utf8(slice)
        .ok()
        .and_then(|s| s.trim().parse::<i32>().ok())
        .unwrap_or(0)
}

unsafe fn load_sym<T: Copy>(handle: *mut c_void, name: &CStr) -> Option<T> {
    let ptr = dlsym(handle, name.as_ptr());
    if ptr.is_null() {
        return None;
    }
    Some(std::mem::transmute_copy(&ptr))
}

fn load_aaudio_fns() -> Option<&'static AAudioFns> {
    AAUDIO_FNS
        .get_or_init(|| {
            // AAudio requires Android 8.0 (API 26+). Explicitly disable on Android 7 (API 24–25).
            let api = android_api_level();
            if api > 0 && api < 26 {
                return None;
            }
            unsafe {
                let handle = dlopen(c"libaaudio.so".as_ptr(), RTLD_NOW | RTLD_LOCAL);
                if handle.is_null() {
                    return None;
                }
                Some(AAudioFns {
                    create_stream_builder: load_sym(handle, c"AAudio_createStreamBuilder")?,
                    delete_stream_builder: load_sym(handle, c"AAudioStreamBuilder_delete")?,
                    set_direction: load_sym(handle, c"AAudioStreamBuilder_setDirection")?,
                    set_sharing_mode: load_sym(handle, c"AAudioStreamBuilder_setSharingMode")?,
                    set_sample_rate: load_sym(handle, c"AAudioStreamBuilder_setSampleRate")?,
                    set_channel_count: load_sym(handle, c"AAudioStreamBuilder_setChannelCount")?,
                    set_format: load_sym(handle, c"AAudioStreamBuilder_setFormat")?,
                    set_performance_mode: load_sym(
                        handle,
                        c"AAudioStreamBuilder_setPerformanceMode",
                    )?,
                    set_usage: load_sym(handle, c"AAudioStreamBuilder_setUsage"),
                    set_content_type: load_sym(handle, c"AAudioStreamBuilder_setContentType"),
                    set_data_callback: load_sym(handle, c"AAudioStreamBuilder_setDataCallback")?,
                    set_error_callback: load_sym(handle, c"AAudioStreamBuilder_setErrorCallback")?,
                    open_stream: load_sym(handle, c"AAudioStreamBuilder_openStream")?,
                    get_sample_rate: load_sym(handle, c"AAudioStream_getSampleRate")?,
                    get_state: load_sym(handle, c"AAudioStream_getState")?,
                    request_start: load_sym(handle, c"AAudioStream_requestStart")?,
                    request_pause: load_sym(handle, c"AAudioStream_requestPause")?,
                    request_stop: load_sym(handle, c"AAudioStream_requestStop")?,
                    close: load_sym(handle, c"AAudioStream_close")?,
                })
            }
        })
        .as_ref()
}

/// Returns `true` iff this Android device supports AAudio (API 26+ and `libaaudio.so` loaded).
pub fn is_aaudio_available() -> bool {
    load_aaudio_fns().is_some()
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
    fns: &'static AAudioFns,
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
        let Some(fns) = load_aaudio_fns() else {
            return Err((
                AudioSinkError::BackendFailure(
                    "AAudio is unavailable on this Android version (requires API 26+)".into(),
                ),
                consumer,
            ));
        };

        let ctx_ptr = Box::into_raw(Box::new(AAudioCallbackContext {
            consumer: UnsafeCell::new(consumer),
            disconnected: AtomicBool::new(false),
        }));

        let normalized_req = normalize_target_sample_rate(requested_sample_rate_hz);
        match Self::open_raw_stream(fns, normalized_req, ctx_ptr) {
            Ok((stream, actual_sr)) => Ok(Self {
                fns,
                stream,
                ctx_ptr,
                requested_sample_rate_hz: normalized_req,
                actual_sample_rate_hz: actual_sr,
            }),
            Err(err) => {
                let ctx = unsafe { Box::from_raw(ctx_ptr) };
                Err((err, ctx.consumer.into_inner()))
            }
        }
    }

    fn open_raw_stream(
        fns: &'static AAudioFns,
        requested_sample_rate_hz: u32,
        ctx_ptr: *mut AAudioCallbackContext,
    ) -> Result<(*mut AAudioStream, u32), AudioSinkError> {
        let candidates = candidate_output_sample_rates(requested_sample_rate_hz);
        let mut last_err: Option<AudioSinkError> = None;

        for sr in candidates {
            for perf_mode in [
                AAUDIO_PERFORMANCE_MODE_POWER_SAVING,
                AAUDIO_PERFORMANCE_MODE_NONE,
            ] {
                match Self::open_raw_stream_once(fns, sr, perf_mode, ctx_ptr) {
                    Ok(opened) => return Ok(opened),
                    Err(err) => last_err = Some(err),
                }
            }
        }

        Err(last_err.unwrap_or_else(|| {
            AudioSinkError::BackendFailure("AAudio failed to open any candidate sample rate".into())
        }))
    }

    fn open_raw_stream_once(
        fns: &'static AAudioFns,
        sample_rate_hz: u32,
        performance_mode: i32,
        ctx_ptr: *mut AAudioCallbackContext,
    ) -> Result<(*mut AAudioStream, u32), AudioSinkError> {
        let mut builder: *mut AAudioStreamBuilder = null_mut();
        let rc = unsafe { (fns.create_stream_builder)(&mut builder) };
        if rc != AAUDIO_OK || builder.is_null() {
            return Err(AudioSinkError::BackendFailure(format!(
                "AAudio_createStreamBuilder failed ({rc})"
            )));
        }

        let mut stream: *mut AAudioStream = null_mut();
        unsafe {
            (fns.set_direction)(builder, AAUDIO_DIRECTION_OUTPUT);
            (fns.set_sharing_mode)(builder, AAUDIO_SHARING_MODE_SHARED);
            (fns.set_channel_count)(builder, 2);
            (fns.set_format)(builder, AAUDIO_FORMAT_PCM_FLOAT);
            (fns.set_performance_mode)(builder, performance_mode);
            if let Some(set_usage) = fns.set_usage {
                set_usage(builder, AAUDIO_USAGE_MEDIA);
            }
            if let Some(set_content_type) = fns.set_content_type {
                set_content_type(builder, AAUDIO_CONTENT_TYPE_MUSIC);
            }
            if sample_rate_hz > 0 {
                (fns.set_sample_rate)(builder, sample_rate_hz as i32);
            }
            (fns.set_data_callback)(builder, aaudio_data_callback, ctx_ptr as *mut c_void);
            (fns.set_error_callback)(builder, aaudio_error_callback, ctx_ptr as *mut c_void);
        }

        let open_rc = unsafe { (fns.open_stream)(builder, &mut stream) };
        unsafe {
            (fns.delete_stream_builder)(builder);
        }

        if open_rc != AAUDIO_OK || stream.is_null() {
            return Err(AudioSinkError::BackendFailure(format!(
                "AAudioStreamBuilder_openStream failed ({open_rc}, sr={sample_rate_hz}, mode={performance_mode})"
            )));
        }

        let actual_sr = unsafe { (fns.get_sample_rate)(stream) }.max(8_000) as u32;
        Ok((stream, actual_sr))
    }

    fn close_current_stream(&mut self) {
        if !self.stream.is_null() {
            unsafe {
                let _ = (self.fns.request_stop)(self.stream);
                // `AAudioStream_close` blocks until data/error callbacks have fully exited,
                // guaranteeing exclusive safety before reusing or dropping `ctx_ptr`.
                let _ = (self.fns.close)(self.stream);
            }
            self.stream = null_mut();
        }
    }

    fn raw_state(&self) -> AAudioStreamState {
        if self.stream.is_null() {
            return AAUDIO_STREAM_STATE_CLOSED;
        }
        unsafe { (self.fns.get_state)(self.stream) }
    }
}

impl RealtimeOutputStream for AAudioOutputStream {
    fn backend_kind(&self) -> AudioBackendKind {
        AudioBackendKind::AAudio
    }

    fn actual_sample_rate_hz(&self) -> u32 {
        self.actual_sample_rate_hz
    }

    fn requested_sample_rate_hz(&self) -> u32 {
        self.requested_sample_rate_hz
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
        let rc = unsafe { (self.fns.request_start)(self.stream) };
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
        let rc = unsafe { (self.fns.request_pause)(self.stream) };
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
        let rc = unsafe { (self.fns.request_stop)(self.stream) };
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
            let rc = unsafe { (self.fns.request_start)(self.stream) };
            if rc == AAUDIO_OK {
                return Ok(self.actual_sample_rate_hz);
            }
        }
        self.recover_stream()
    }

    fn reconfigure_sample_rate(&mut self, requested_hz: u32) -> Result<u32, AudioSinkError> {
        let normalized = normalize_target_sample_rate(requested_hz);
        if !self.is_disconnected() && self.requested_sample_rate_hz == normalized {
            return self.ensure_running();
        }
        self.requested_sample_rate_hz = normalized;
        self.recover_stream()
    }

    fn recover_stream(&mut self) -> Result<u32, AudioSinkError> {
        self.close_current_stream();
        unsafe {
            (*self.ctx_ptr).disconnected.store(false, Ordering::Release);
            // Stream is closed so RT callback has exited; flush any stale pre-seek/pre-switch
            // samples immediately so `rtrb` has maximum room before the new stream starts.
            (*(*self.ctx_ptr).consumer.get()).discard_stale_now();
        }
        match Self::open_raw_stream(self.fns, self.requested_sample_rate_hz, self.ctx_ptr) {
            Ok((new_stream, actual_sr)) => {
                self.stream = new_stream;
                self.actual_sample_rate_hz = actual_sr;
                let start_rc = unsafe { (self.fns.request_start)(self.stream) };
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
