//! Direct hand-written `extern "C"` bindings to Android NDK `libaaudio.so` (doc/08 §4.5).
//!
//! Avoids `oboe-sys` CMake cross-compilation overhead, requires API 27+ (mainline targets API 31),
//! reports the true OS-negotiated sample rate via `AAudioStream_getSampleRate` (D8), and
//! transparently recovers from OS stream disconnects (phone calls, Bluetooth/headset switches,
//! AudioFlinger restarts) via `AAudioStreamBuilder_setErrorCallback` + stream state inspection.

#![allow(non_camel_case_types)]

use std::cell::UnsafeCell;
use std::ffi::c_void;
use std::ptr::null_mut;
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

#[link(name = "aaudio")]
extern "C" {
    fn AAudio_createStreamBuilder(builder: *mut *mut AAudioStreamBuilder) -> AAudioResult;
    fn AAudioStreamBuilder_delete(builder: *mut AAudioStreamBuilder) -> AAudioResult;
    fn AAudioStreamBuilder_setDirection(builder: *mut AAudioStreamBuilder, direction: i32);
    fn AAudioStreamBuilder_setSharingMode(builder: *mut AAudioStreamBuilder, sharing_mode: i32);
    fn AAudioStreamBuilder_setSampleRate(builder: *mut AAudioStreamBuilder, sample_rate: i32);
    fn AAudioStreamBuilder_setChannelCount(builder: *mut AAudioStreamBuilder, channel_count: i32);
    fn AAudioStreamBuilder_setFormat(builder: *mut AAudioStreamBuilder, format: i32);
    fn AAudioStreamBuilder_setPerformanceMode(builder: *mut AAudioStreamBuilder, mode: i32);
    fn AAudioStreamBuilder_setUsage(builder: *mut AAudioStreamBuilder, usage: i32);
    fn AAudioStreamBuilder_setContentType(builder: *mut AAudioStreamBuilder, content_type: i32);
    fn AAudioStreamBuilder_setDataCallback(
        builder: *mut AAudioStreamBuilder,
        callback: AAudioDataCallback,
        user_data: *mut c_void,
    );
    fn AAudioStreamBuilder_setErrorCallback(
        builder: *mut AAudioStreamBuilder,
        callback: AAudioErrorCallback,
        user_data: *mut c_void,
    );
    fn AAudioStreamBuilder_openStream(
        builder: *mut AAudioStreamBuilder,
        stream: *mut *mut AAudioStream,
    ) -> AAudioResult;
    fn AAudioStream_getSampleRate(stream: *mut AAudioStream) -> i32;
    fn AAudioStream_getState(stream: *mut AAudioStream) -> AAudioStreamState;
    fn AAudioStream_requestStart(stream: *mut AAudioStream) -> AAudioResult;
    fn AAudioStream_requestPause(stream: *mut AAudioStream) -> AAudioResult;
    fn AAudioStream_requestStop(stream: *mut AAudioStream) -> AAudioResult;
    fn AAudioStream_close(stream: *mut AAudioStream) -> AAudioResult;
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
        let mut builder: *mut AAudioStreamBuilder = null_mut();
        let rc = unsafe { AAudio_createStreamBuilder(&mut builder) };
        if rc != AAUDIO_OK || builder.is_null() {
            return Err(AudioSinkError::BackendFailure(format!(
                "AAudio_createStreamBuilder failed ({rc})"
            )));
        }

        let mut stream: *mut AAudioStream = null_mut();
        unsafe {
            AAudioStreamBuilder_setDirection(builder, AAUDIO_DIRECTION_OUTPUT);
            AAudioStreamBuilder_setSharingMode(builder, AAUDIO_SHARING_MODE_SHARED);
            AAudioStreamBuilder_setChannelCount(builder, 2);
            AAudioStreamBuilder_setFormat(builder, AAUDIO_FORMAT_PCM_FLOAT);
            AAudioStreamBuilder_setPerformanceMode(builder, AAUDIO_PERFORMANCE_MODE_NONE);
            AAudioStreamBuilder_setUsage(builder, AAUDIO_USAGE_MEDIA);
            AAudioStreamBuilder_setContentType(builder, AAUDIO_CONTENT_TYPE_MUSIC);
            if requested_sample_rate_hz > 0 {
                AAudioStreamBuilder_setSampleRate(builder, requested_sample_rate_hz as i32);
            }
            AAudioStreamBuilder_setDataCallback(
                builder,
                aaudio_data_callback,
                ctx_ptr as *mut c_void,
            );
            AAudioStreamBuilder_setErrorCallback(
                builder,
                aaudio_error_callback,
                ctx_ptr as *mut c_void,
            );
        }

        let open_rc = unsafe { AAudioStreamBuilder_openStream(builder, &mut stream) };
        unsafe {
            AAudioStreamBuilder_delete(builder);
        }

        if open_rc != AAUDIO_OK || stream.is_null() {
            return Err(AudioSinkError::BackendFailure(format!(
                "AAudioStreamBuilder_openStream failed ({open_rc})"
            )));
        }

        let actual_sr = unsafe { AAudioStream_getSampleRate(stream) }.max(8_000) as u32;
        Ok((stream, actual_sr))
    }

    fn close_current_stream(&mut self) {
        if !self.stream.is_null() {
            unsafe {
                let _ = AAudioStream_requestStop(self.stream);
                // `AAudioStream_close` blocks until data/error callbacks have fully exited,
                // guaranteeing exclusive safety before reusing or dropping `ctx_ptr`.
                let _ = AAudioStream_close(self.stream);
            }
            self.stream = null_mut();
        }
    }

    fn raw_state(&self) -> AAudioStreamState {
        if self.stream.is_null() {
            return AAUDIO_STREAM_STATE_CLOSED;
        }
        unsafe { AAudioStream_getState(self.stream) }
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
        let rc = unsafe { AAudioStream_requestStart(self.stream) };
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
        let rc = unsafe { AAudioStream_requestPause(self.stream) };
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
        let rc = unsafe { AAudioStream_requestStop(self.stream) };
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
            let rc = unsafe { AAudioStream_requestStart(self.stream) };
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
                let start_rc = unsafe { AAudioStream_requestStart(self.stream) };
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
