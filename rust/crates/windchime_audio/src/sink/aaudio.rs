//! Direct hand-written `extern "C"` bindings to Android NDK `libaaudio.so` (doc/08 §4.5).
//!
//! Avoids `oboe-sys` CMake cross-compilation overhead, requires API 27+ (mainline targets API 31),
//! and reports the true OS-negotiated sample rate via `AAudioStream_getSampleRate` (D8).

#![allow(non_camel_case_types)]

use std::ffi::c_void;
use std::ptr::null_mut;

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
type AAudioDataCallback = extern "C" fn(
    stream: *mut AAudioStream,
    user_data: *mut c_void,
    audio_data: *mut c_void,
    num_frames: i32,
) -> i32;

const AAUDIO_OK: AAudioResult = 0;
const AAUDIO_DIRECTION_OUTPUT: i32 = 0;
const AAUDIO_FORMAT_PCM_FLOAT: i32 = 2;
const AAUDIO_SHARING_MODE_SHARED: i32 = 0;
const AAUDIO_PERFORMANCE_MODE_NONE: i32 = 10;
const AAUDIO_USAGE_MEDIA: i32 = 1;
const AAUDIO_CONTENT_TYPE_MUSIC: i32 = 2;
const AAUDIO_CALLBACK_RESULT_CONTINUE: i32 = 0;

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
    fn AAudioStreamBuilder_openStream(
        builder: *mut AAudioStreamBuilder,
        stream: *mut *mut AAudioStream,
    ) -> AAudioResult;
    fn AAudioStream_getSampleRate(stream: *mut AAudioStream) -> i32;
    fn AAudioStream_requestStart(stream: *mut AAudioStream) -> AAudioResult;
    fn AAudioStream_requestPause(stream: *mut AAudioStream) -> AAudioResult;
    fn AAudioStream_requestStop(stream: *mut AAudioStream) -> AAudioResult;
    fn AAudioStream_close(stream: *mut AAudioStream) -> AAudioResult;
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
    let consumer = unsafe { &mut *(user_data as *mut RealtimeConsumer) };
    let sample_count = (num_frames as usize) * 2;
    let out_slice = unsafe { std::slice::from_raw_parts_mut(audio_data as *mut f32, sample_count) };
    consumer.fill_stereo_output(out_slice);
    AAUDIO_CALLBACK_RESULT_CONTINUE
}

pub struct AAudioOutputStream {
    stream: *mut AAudioStream,
    consumer_ptr: *mut RealtimeConsumer,
    actual_sample_rate_hz: u32,
}

unsafe impl Send for AAudioOutputStream {}

impl AAudioOutputStream {
    pub fn open(
        requested_sample_rate_hz: u32,
        consumer: RealtimeConsumer,
    ) -> Result<Self, AudioSinkError> {
        let mut builder: *mut AAudioStreamBuilder = null_mut();
        let rc = unsafe { AAudio_createStreamBuilder(&mut builder) };
        if rc != AAUDIO_OK || builder.is_null() {
            return Err(AudioSinkError::BackendFailure(format!(
                "AAudio_createStreamBuilder failed ({rc})"
            )));
        }

        let consumer_ptr = Box::into_raw(Box::new(consumer));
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
                consumer_ptr as *mut c_void,
            );
        }

        let open_rc = unsafe { AAudioStreamBuilder_openStream(builder, &mut stream) };
        unsafe {
            AAudioStreamBuilder_delete(builder);
        }

        if open_rc != AAUDIO_OK || stream.is_null() {
            unsafe {
                drop(Box::from_raw(consumer_ptr));
            }
            return Err(AudioSinkError::BackendFailure(format!(
                "AAudioStreamBuilder_openStream failed ({open_rc})"
            )));
        }

        let actual_sr = unsafe { AAudioStream_getSampleRate(stream) }.max(8_000) as u32;
        Ok(Self {
            stream,
            consumer_ptr,
            actual_sample_rate_hz: actual_sr,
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
        let rc = unsafe { AAudioStream_requestStart(self.stream) };
        if rc != AAUDIO_OK {
            return Err(AudioSinkError::BackendFailure(format!(
                "AAudioStream_requestStart failed ({rc})"
            )));
        }
        Ok(())
    }

    fn pause(&mut self) -> Result<(), AudioSinkError> {
        let rc = unsafe { AAudioStream_requestPause(self.stream) };
        if rc != AAUDIO_OK {
            return Err(AudioSinkError::BackendFailure(format!(
                "AAudioStream_requestPause failed ({rc})"
            )));
        }
        Ok(())
    }

    fn stop(&mut self) -> Result<(), AudioSinkError> {
        let rc = unsafe { AAudioStream_requestStop(self.stream) };
        if rc != AAUDIO_OK {
            return Err(AudioSinkError::BackendFailure(format!(
                "AAudioStream_requestStop failed ({rc})"
            )));
        }
        Ok(())
    }
}

impl Drop for AAudioOutputStream {
    fn drop(&mut self) {
        unsafe {
            let _ = AAudioStream_requestStop(self.stream);
            let _ = AAudioStream_close(self.stream);
            drop(Box::from_raw(self.consumer_ptr));
        }
    }
}
