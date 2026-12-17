//! Direct hand-written `extern "C"` bindings to OpenHarmony NDK `libohaudio.so`
//! (OHAudio renderer, API 12+), the HarmonyOS replacement for Android AAudio.
//!
//! Mirrors the AAudio backend contract: a lock-free, allocation-free real-time write
//! callback that only drains the pre-filled `rtrb` [`RealtimeConsumer`] into the OS
//! float32 interleaved buffer, plus a non-RT `recover_stream` seam so route changes /
//! interruptions can transparently reopen the renderer.

#![allow(non_camel_case_types)]

use std::cell::UnsafeCell;
use std::ffi::c_void;
use std::ptr::null_mut;
use std::sync::atomic::{AtomicBool, Ordering};

use crate::ring::RealtimeConsumer;
use crate::sink::{AudioBackendKind, AudioSinkError, RealtimeOutputStream};

#[repr(C)]
struct OH_AudioStreamBuilder {
    _private: [u8; 0],
}

#[repr(C)]
struct OH_AudioRenderer {
    _private: [u8; 0],
}

type OH_AudioStream_Result = i32;
type OH_AudioData_Callback_Result = i32;

/// `OH_AudioRenderer_OnWriteDataCallback` (`native_audio_stream.h`).
type OH_AudioRenderer_OnWriteDataCallback = extern "C" fn(
    renderer: *mut OH_AudioRenderer,
    user_data: *mut c_void,
    audio_data: *mut c_void,
    audio_data_size: i32,
) -> OH_AudioData_Callback_Result;

const OH_AUDIO_STREAM_OK: OH_AudioStream_Result = 0;

// OH_AudioStream_Type
const OH_AUDIO_STREAM_TYPE_RENDER: i32 = 1;
// OH_AudioStream_SampleFormat
const OH_AUDIO_STREAM_SAMPLE_FORMAT_F32LE: i32 = 4;
// OH_AudioStream_EncodingType
const OH_AUDIO_STREAM_ENCODING_TYPE_RAW: i32 = 0;
// OH_AudioStream_Usage
const OH_AUDIO_STREAM_USAGE_MEDIA: i32 = 1;
// OH_AudioChannelLayout
const OH_AUDIO_CHANNEL_LAYOUT_STEREO: i32 = 3;
// OH_AudioStream_LatencyMode
const OH_AUDIO_STREAM_LATENCY_MODE_NORMAL: i32 = 0;
// OH_AudioData_Callback_Result
const OH_AUDIO_DATA_CALLBACK_RESULT_VALID: OH_AudioData_Callback_Result = 0;

#[link(name = "ohaudio")]
extern "C" {
    fn OH_AudioStreamBuilder_Create(
        builder: *mut *mut OH_AudioStreamBuilder,
        stream_type: i32,
    ) -> OH_AudioStream_Result;
    fn OH_AudioStreamBuilder_SetSamplingRate(
        builder: *mut OH_AudioStreamBuilder,
        sampling_rate: i32,
    ) -> OH_AudioStream_Result;
    fn OH_AudioStreamBuilder_SetChannelLayout(
        builder: *mut OH_AudioStreamBuilder,
        channel_layout: i32,
    ) -> OH_AudioStream_Result;
    fn OH_AudioStreamBuilder_SetChannelCount(
        builder: *mut OH_AudioStreamBuilder,
        channel_count: i32,
    ) -> OH_AudioStream_Result;
    fn OH_AudioStreamBuilder_SetSampleFormat(
        builder: *mut OH_AudioStreamBuilder,
        format: i32,
    ) -> OH_AudioStream_Result;
    fn OH_AudioStreamBuilder_SetEncodingType(
        builder: *mut OH_AudioStreamBuilder,
        encoding_type: i32,
    ) -> OH_AudioStream_Result;
    fn OH_AudioStreamBuilder_SetLatencyMode(
        builder: *mut OH_AudioStreamBuilder,
        latency_mode: i32,
    ) -> OH_AudioStream_Result;
    fn OH_AudioStreamBuilder_SetRendererInfo(
        builder: *mut OH_AudioStreamBuilder,
        usage: i32,
    ) -> OH_AudioStream_Result;
    fn OH_AudioStreamBuilder_SetRendererWriteDataCallback(
        builder: *mut OH_AudioStreamBuilder,
        callback: OH_AudioRenderer_OnWriteDataCallback,
        user_data: *mut c_void,
    ) -> OH_AudioStream_Result;
    fn OH_AudioStreamBuilder_GenerateRenderer(
        builder: *mut OH_AudioStreamBuilder,
        renderer: *mut *mut OH_AudioRenderer,
    ) -> OH_AudioStream_Result;
    fn OH_AudioStreamBuilder_Destroy(builder: *mut OH_AudioStreamBuilder) -> OH_AudioStream_Result;

    fn OH_AudioRenderer_Start(renderer: *mut OH_AudioRenderer) -> OH_AudioStream_Result;
    fn OH_AudioRenderer_Pause(renderer: *mut OH_AudioRenderer) -> OH_AudioStream_Result;
    fn OH_AudioRenderer_Stop(renderer: *mut OH_AudioRenderer) -> OH_AudioStream_Result;
    fn OH_AudioRenderer_Release(renderer: *mut OH_AudioRenderer) -> OH_AudioStream_Result;
}

/// Shared callback context kept alive across renderer reopenings so the bound lock-free
/// [`RealtimeConsumer`] survives interruptions & audio-route changes seamlessly.
struct OHCallbackContext {
    consumer: UnsafeCell<RealtimeConsumer>,
    disconnected: AtomicBool,
}

extern "C" fn ohos_write_data_callback(
    _renderer: *mut OH_AudioRenderer,
    user_data: *mut c_void,
    audio_data: *mut c_void,
    audio_data_size: i32,
) -> OH_AudioData_Callback_Result {
    if user_data.is_null() || audio_data.is_null() || audio_data_size <= 0 {
        return OH_AUDIO_DATA_CALLBACK_RESULT_VALID;
    }
    let ctx = unsafe { &*(user_data as *const OHCallbackContext) };
    let consumer = unsafe { &mut *ctx.consumer.get() };
    // OHAudio interleaved stereo float32: `audio_data_size` is in bytes.
    let sample_count = (audio_data_size as usize) / std::mem::size_of::<f32>();
    let out_slice =
        unsafe { std::slice::from_raw_parts_mut(audio_data as *mut f32, sample_count) };
    consumer.fill_stereo_output(out_slice);
    OH_AUDIO_DATA_CALLBACK_RESULT_VALID
}

/// OHAudio native renderer output stream.
pub struct OHOSAudioOutputStream {
    renderer: *mut OH_AudioRenderer,
    ctx_ptr: *mut OHCallbackContext,
    requested_sample_rate_hz: u32,
    actual_sample_rate_hz: u32,
}

unsafe impl Send for OHOSAudioOutputStream {}

impl OHOSAudioOutputStream {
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
        let ctx_ptr = Box::into_raw(Box::new(OHCallbackContext {
            consumer: UnsafeCell::new(consumer),
            disconnected: AtomicBool::new(false),
        }));

        match Self::open_raw_renderer(requested_sample_rate_hz, ctx_ptr) {
            Ok(renderer) => Ok(Self {
                renderer,
                ctx_ptr,
                requested_sample_rate_hz,
                actual_sample_rate_hz: requested_sample_rate_hz.max(8_000),
            }),
            Err(err) => {
                let ctx = unsafe { Box::from_raw(ctx_ptr) };
                Err((err, ctx.consumer.into_inner()))
            }
        }
    }

    fn open_raw_renderer(
        requested_sample_rate_hz: u32,
        ctx_ptr: *mut OHCallbackContext,
    ) -> Result<*mut OH_AudioRenderer, AudioSinkError> {
        let mut builder: *mut OH_AudioStreamBuilder = null_mut();
        let rc = unsafe {
            OH_AudioStreamBuilder_Create(&mut builder, OH_AUDIO_STREAM_TYPE_RENDER)
        };
        if rc != OH_AUDIO_STREAM_OK || builder.is_null() {
            return Err(AudioSinkError::BackendFailure(format!(
                "OH_AudioStreamBuilder_Create failed ({rc})"
            )));
        }

        let sample_rate = requested_sample_rate_hz.max(8_000) as i32;
        unsafe {
            OH_AudioStreamBuilder_SetSamplingRate(builder, sample_rate);
            OH_AudioStreamBuilder_SetChannelLayout(builder, OH_AUDIO_CHANNEL_LAYOUT_STEREO);
            OH_AudioStreamBuilder_SetChannelCount(builder, 2);
            OH_AudioStreamBuilder_SetSampleFormat(
                builder,
                OH_AUDIO_STREAM_SAMPLE_FORMAT_F32LE,
            );
            OH_AudioStreamBuilder_SetEncodingType(
                builder,
                OH_AUDIO_STREAM_ENCODING_TYPE_RAW,
            );
            OH_AudioStreamBuilder_SetLatencyMode(
                builder,
                OH_AUDIO_STREAM_LATENCY_MODE_NORMAL,
            );
            OH_AudioStreamBuilder_SetRendererInfo(builder, OH_AUDIO_STREAM_USAGE_MEDIA);
            OH_AudioStreamBuilder_SetRendererWriteDataCallback(
                builder,
                ohos_write_data_callback,
                ctx_ptr as *mut c_void,
            );
        }

        let mut renderer: *mut OH_AudioRenderer = null_mut();
        let gen_rc = unsafe { OH_AudioStreamBuilder_GenerateRenderer(builder, &mut renderer) };
        unsafe {
            OH_AudioStreamBuilder_Destroy(builder);
        }

        if gen_rc != OH_AUDIO_STREAM_OK || renderer.is_null() {
            return Err(AudioSinkError::BackendFailure(format!(
                "OH_AudioStreamBuilder_GenerateRenderer failed ({gen_rc})"
            )));
        }
        Ok(renderer)
    }

    fn close_current_renderer(&mut self) {
        if !self.renderer.is_null() {
            unsafe {
                let _ = OH_AudioRenderer_Stop(self.renderer);
                // `OH_AudioRenderer_Release` blocks until the write callback has exited,
                // guaranteeing exclusive safety before reusing or dropping `ctx_ptr`.
                let _ = OH_AudioRenderer_Release(self.renderer);
            }
            self.renderer = null_mut();
        }
    }
}

impl RealtimeOutputStream for OHOSAudioOutputStream {
    fn backend_kind(&self) -> AudioBackendKind {
        AudioBackendKind::OhAudio
    }

    fn actual_sample_rate_hz(&self) -> u32 {
        self.actual_sample_rate_hz
    }

    fn is_disconnected(&self) -> bool {
        if self.renderer.is_null() {
            return true;
        }
        unsafe { (*self.ctx_ptr).disconnected.load(Ordering::Acquire) }
    }

    fn start(&mut self) -> Result<(), AudioSinkError> {
        if self.is_disconnected() {
            let _ = self.recover_stream()?;
            return Ok(());
        }
        let rc = unsafe { OH_AudioRenderer_Start(self.renderer) };
        if rc != OH_AUDIO_STREAM_OK {
            let _ = self.recover_stream()?;
        }
        Ok(())
    }

    fn pause(&mut self) -> Result<(), AudioSinkError> {
        if self.renderer.is_null() || self.is_disconnected() {
            return Ok(());
        }
        let rc = unsafe { OH_AudioRenderer_Pause(self.renderer) };
        if rc != OH_AUDIO_STREAM_OK {
            return Err(AudioSinkError::BackendFailure(format!(
                "OH_AudioRenderer_Pause failed ({rc})"
            )));
        }
        Ok(())
    }

    fn stop(&mut self) -> Result<(), AudioSinkError> {
        if self.renderer.is_null() {
            return Ok(());
        }
        let rc = unsafe { OH_AudioRenderer_Stop(self.renderer) };
        if rc != OH_AUDIO_STREAM_OK {
            return Err(AudioSinkError::BackendFailure(format!(
                "OH_AudioRenderer_Stop failed ({rc})"
            )));
        }
        Ok(())
    }

    fn ensure_running(&mut self) -> Result<u32, AudioSinkError> {
        if self.is_disconnected() {
            return self.recover_stream();
        }
        let rc = unsafe { OH_AudioRenderer_Start(self.renderer) };
        if rc == OH_AUDIO_STREAM_OK {
            return Ok(self.actual_sample_rate_hz);
        }
        self.recover_stream()
    }

    fn recover_stream(&mut self) -> Result<u32, AudioSinkError> {
        self.close_current_renderer();
        unsafe {
            (*self.ctx_ptr).disconnected.store(false, Ordering::Release);
        }
        match Self::open_raw_renderer(self.requested_sample_rate_hz, self.ctx_ptr) {
            Ok(new_renderer) => {
                self.renderer = new_renderer;
                self.actual_sample_rate_hz = self.requested_sample_rate_hz.max(8_000);
                let start_rc = unsafe { OH_AudioRenderer_Start(self.renderer) };
                if start_rc != OH_AUDIO_STREAM_OK {
                    unsafe {
                        (*self.ctx_ptr).disconnected.store(true, Ordering::Release);
                    }
                    return Err(AudioSinkError::BackendFailure(format!(
                        "OH_AudioRenderer_Start after reopen failed ({start_rc})"
                    )));
                }
                Ok(self.actual_sample_rate_hz)
            }
            Err(err) => {
                unsafe {
                    (*self.ctx_ptr).disconnected.store(true, Ordering::Release);
                }
                Err(err)
            }
        }
    }

    fn into_consumer(mut self: Box<Self>) -> Option<RealtimeConsumer> {
        self.close_current_renderer();
        if self.ctx_ptr.is_null() {
            return None;
        }
        let ctx = unsafe { Box::from_raw(self.ctx_ptr) };
        self.ctx_ptr = null_mut();
        Some(ctx.consumer.into_inner())
    }
}

impl Drop for OHOSAudioOutputStream {
    fn drop(&mut self) {
        self.close_current_renderer();
        if !self.ctx_ptr.is_null() {
            unsafe {
                drop(Box::from_raw(self.ctx_ptr));
            }
            self.ctx_ptr = null_mut();
        }
    }
}
