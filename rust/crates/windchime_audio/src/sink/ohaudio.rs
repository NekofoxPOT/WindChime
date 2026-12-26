//! Direct hand-written `extern "C"` bindings to OpenHarmony NDK `libohaudio.so`
//! (OHAudio renderer, API 10/12+), the HarmonyOS replacement for Android AAudio.
//!
//! Mirrors the AAudio backend contract: a lock-free, allocation-free real-time write
//! callback that only drains the pre-filled `rtrb` [`RealtimeConsumer`] into the OS
//! float32 interleaved buffer, plus state-aware sample-rate reconfiguration, legal
//! pause-flush-start seek flushing, device-disconnect auto-pause, error recovery, and
//! full audio-focus (transient/permanent/duck/unduck) coexistence.

#![allow(non_camel_case_types)]

use std::cell::UnsafeCell;
use std::ffi::c_void;
use std::ptr::null_mut;
use std::sync::atomic::{AtomicBool, AtomicI32, Ordering};

use crate::ring::RealtimeConsumer;
use crate::sink::{
    candidate_output_sample_rates, normalize_target_sample_rate, AudioBackendKind, AudioSinkError,
    FocusEvent, RealtimeOutputStream,
};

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
/// `OH_AudioChannelLayout` enum in `native_audio_channel_layout.h` (`uint64_t` bitmask).
type OH_AudioChannelLayout = u64;

/// `OH_AudioRenderer_OnWriteDataCallback` (`native_audiostream_base.h`).
type OH_AudioRenderer_OnWriteDataCallback = extern "C" fn(
    renderer: *mut OH_AudioRenderer,
    user_data: *mut c_void,
    audio_data: *mut c_void,
    audio_data_size: i32,
) -> OH_AudioData_Callback_Result;

/// `OH_AudioRenderer_OnInterruptCallback` (`native_audiorenderer.h`).
type OH_AudioRenderer_OnInterruptCallback = extern "C" fn(
    renderer: *mut OH_AudioRenderer,
    user_data: *mut c_void,
    force_type: i32,
    hint: i32,
);

/// `OH_AudioRenderer_OnErrorCallback` (`native_audiorenderer.h`).
type OH_AudioRenderer_OnErrorCallback =
    extern "C" fn(renderer: *mut OH_AudioRenderer, user_data: *mut c_void, error: i32);

/// `OH_AudioRenderer_OutputDeviceChangeCallback` (`native_audiostream_base.h`).
type OH_AudioRenderer_OutputDeviceChangeCallback =
    extern "C" fn(renderer: *mut OH_AudioRenderer, user_data: *mut c_void, reason: i32);

// OH_AudioStream_Result
const AUDIOSTREAM_SUCCESS: OH_AudioStream_Result = 0;

// OH_AudioStream_Type
const AUDIOSTREAM_TYPE_RENDERER: i32 = 1;

// OH_AudioStream_SampleFormat
const AUDIOSTREAM_SAMPLE_F32LE: i32 = 4;

// OH_AudioStream_EncodingType
const AUDIOSTREAM_ENCODING_TYPE_RAW: i32 = 0;

// OH_AudioStream_Usage
const AUDIOSTREAM_USAGE_MUSIC: i32 = 1;

// OH_AudioChannelLayout (`CH_SET_FRONT_LEFT | CH_SET_FRONT_RIGHT`)
const CH_LAYOUT_STEREO: OH_AudioChannelLayout = 0x3;

// OH_AudioStream_LatencyMode
const AUDIOSTREAM_LATENCY_MODE_NORMAL: i32 = 0;
const AUDIOSTREAM_LATENCY_MODE_FAST: i32 = 1;

// OH_AudioData_Callback_Result
const AUDIO_DATA_CALLBACK_RESULT_VALID: OH_AudioData_Callback_Result = 0;

// OH_AudioStream_State
const AUDIOSTREAM_STATE_INVALID: i32 = -1;
const AUDIOSTREAM_STATE_NEW: i32 = 0;
const AUDIOSTREAM_STATE_PREPARED: i32 = 1;
const AUDIOSTREAM_STATE_RUNNING: i32 = 2;
const AUDIOSTREAM_STATE_STOPPED: i32 = 3;
const AUDIOSTREAM_STATE_RELEASED: i32 = 4;
const AUDIOSTREAM_STATE_PAUSED: i32 = 5;

// OH_AudioInterrupt_Hint
const AUDIOSTREAM_INTERRUPT_HINT_RESUME: i32 = 1;
const AUDIOSTREAM_INTERRUPT_HINT_PAUSE: i32 = 2;
const AUDIOSTREAM_INTERRUPT_HINT_STOP: i32 = 3;
const AUDIOSTREAM_INTERRUPT_HINT_DUCK: i32 = 4;
const AUDIOSTREAM_INTERRUPT_HINT_UNDUCK: i32 = 5;
const AUDIOSTREAM_INTERRUPT_HINT_MUTE: i32 = 6;
const AUDIOSTREAM_INTERRUPT_HINT_UNMUTE: i32 = 7;

// OH_AudioStream_DeviceChangeReason
const REASON_OLD_DEVICE_UNAVAILABLE: i32 = 2;

/// Pending focus transitions: 0 = none, 1 = TransientPause, 2 = PermanentPause, 3 = Resume.
static PENDING_FOCUS: AtomicI32 = AtomicI32::new(0);
/// Pending duck transitions kept separate so duck/unduck never clobber pause/resume.
/// 0 = none, 1 = Duck, 2 = Unduck.
static PENDING_DUCK: AtomicI32 = AtomicI32::new(0);

/// Drains one focus or duck transition raised by OHAudio interrupt/device callbacks.
/// Prioritizes focus transitions over duck transitions so neither is dropped.
pub fn take_pending_focus_event() -> Option<FocusEvent> {
    match PENDING_FOCUS.swap(0, Ordering::AcqRel) {
        1 => return Some(FocusEvent::TransientPause),
        2 => return Some(FocusEvent::PermanentPause),
        3 => return Some(FocusEvent::Resume),
        _ => {}
    }
    match PENDING_DUCK.swap(0, Ordering::AcqRel) {
        1 => Some(FocusEvent::Duck),
        2 => Some(FocusEvent::Unduck),
        _ => None,
    }
}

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
        channel_layout: OH_AudioChannelLayout,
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
    fn OH_AudioStreamBuilder_SetRendererInterruptCallback(
        builder: *mut OH_AudioStreamBuilder,
        callback: OH_AudioRenderer_OnInterruptCallback,
        user_data: *mut c_void,
    ) -> OH_AudioStream_Result;
    fn OH_AudioStreamBuilder_SetRendererErrorCallback(
        builder: *mut OH_AudioStreamBuilder,
        callback: OH_AudioRenderer_OnErrorCallback,
        user_data: *mut c_void,
    ) -> OH_AudioStream_Result;
    fn OH_AudioStreamBuilder_SetRendererOutputDeviceChangeCallback(
        builder: *mut OH_AudioStreamBuilder,
        callback: OH_AudioRenderer_OutputDeviceChangeCallback,
        user_data: *mut c_void,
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
    fn OH_AudioRenderer_Flush(renderer: *mut OH_AudioRenderer) -> OH_AudioStream_Result;
    fn OH_AudioRenderer_Release(renderer: *mut OH_AudioRenderer) -> OH_AudioStream_Result;
    fn OH_AudioRenderer_GetCurrentState(
        renderer: *mut OH_AudioRenderer,
        state: *mut i32,
    ) -> OH_AudioStream_Result;
    fn OH_AudioRenderer_GetSamplingRate(
        renderer: *mut OH_AudioRenderer,
        rate: *mut i32,
    ) -> OH_AudioStream_Result;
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
        return AUDIO_DATA_CALLBACK_RESULT_VALID;
    }
    let ctx = unsafe { &*(user_data as *const OHCallbackContext) };
    let consumer = unsafe { &mut *ctx.consumer.get() };
    // OHAudio interleaved stereo float32: `audio_data_size` is in bytes.
    let sample_count = (audio_data_size as usize) / std::mem::size_of::<f32>();
    let out_slice = unsafe { std::slice::from_raw_parts_mut(audio_data as *mut f32, sample_count) };
    consumer.fill_stereo_output(out_slice);
    AUDIO_DATA_CALLBACK_RESULT_VALID
}

/// Audio-focus interrupt callback: records the transition for the decode thread and lets
/// the OS handle stream suspension itself. Never blocks, allocates, or logs.
extern "C" fn ohos_interrupt_callback(
    _renderer: *mut OH_AudioRenderer,
    _user_data: *mut c_void,
    _force_type: i32,
    hint: i32,
) {
    match hint {
        AUDIOSTREAM_INTERRUPT_HINT_PAUSE | AUDIOSTREAM_INTERRUPT_HINT_MUTE => {
            PENDING_FOCUS.store(1, Ordering::Release);
        }
        AUDIOSTREAM_INTERRUPT_HINT_STOP => {
            PENDING_FOCUS.store(2, Ordering::Release);
        }
        AUDIOSTREAM_INTERRUPT_HINT_RESUME | AUDIOSTREAM_INTERRUPT_HINT_UNMUTE => {
            PENDING_FOCUS.store(3, Ordering::Release);
        }
        AUDIOSTREAM_INTERRUPT_HINT_DUCK => {
            PENDING_DUCK.store(1, Ordering::Release);
        }
        AUDIOSTREAM_INTERRUPT_HINT_UNDUCK => {
            PENDING_DUCK.store(2, Ordering::Release);
        }
        _ => {}
    }
}

/// Lock-free error callback: flags stream as disconnected so the decode thread reopens it.
extern "C" fn ohos_error_callback(
    _renderer: *mut OH_AudioRenderer,
    user_data: *mut c_void,
    _error: i32,
) {
    if user_data.is_null() {
        return;
    }
    let ctx = unsafe { &*(user_data as *const OHCallbackContext) };
    ctx.disconnected.store(true, Ordering::Release);
}

/// Output device change callback: auto-pauses when headphones / Bluetooth route disconnects.
extern "C" fn ohos_device_change_callback(
    _renderer: *mut OH_AudioRenderer,
    _user_data: *mut c_void,
    reason: i32,
) {
    if reason == REASON_OLD_DEVICE_UNAVAILABLE {
        PENDING_FOCUS.store(2, Ordering::Release);
    }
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

        let normalized_req = normalize_target_sample_rate(requested_sample_rate_hz);
        match Self::open_raw_renderer(normalized_req, ctx_ptr) {
            Ok((renderer, actual_sr)) => Ok(Self {
                renderer,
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

    fn open_raw_renderer(
        requested_sample_rate_hz: u32,
        ctx_ptr: *mut OHCallbackContext,
    ) -> Result<(*mut OH_AudioRenderer, u32), AudioSinkError> {
        let candidates = candidate_output_sample_rates(requested_sample_rate_hz);
        let mut last_err: Option<AudioSinkError> = None;

        // D-4 Option A: prefer `NORMAL` for Bluetooth / USB DAC / Hi-Res / low-power background
        // playback, falling back to `FAST` only if `NORMAL` fails to generate.
        for sr in candidates {
            for latency_mode in [AUDIOSTREAM_LATENCY_MODE_NORMAL, AUDIOSTREAM_LATENCY_MODE_FAST] {
                match Self::open_raw_renderer_once(sr, latency_mode, ctx_ptr) {
                    Ok(opened) => return Ok(opened),
                    Err(err) => last_err = Some(err),
                }
            }
        }

        Err(last_err.unwrap_or_else(|| {
            AudioSinkError::BackendFailure("OHAudio failed to open any candidate sample rate".into())
        }))
    }

    fn open_raw_renderer_once(
        sample_rate_hz: u32,
        latency_mode: i32,
        ctx_ptr: *mut OHCallbackContext,
    ) -> Result<(*mut OH_AudioRenderer, u32), AudioSinkError> {
        let mut builder: *mut OH_AudioStreamBuilder = null_mut();
        let rc = unsafe { OH_AudioStreamBuilder_Create(&mut builder, AUDIOSTREAM_TYPE_RENDERER) };
        if rc != AUDIOSTREAM_SUCCESS || builder.is_null() {
            return Err(AudioSinkError::BackendFailure(format!(
                "OH_AudioStreamBuilder_Create failed ({rc})"
            )));
        }

        let sample_rate = sample_rate_hz.max(8_000) as i32;
        unsafe {
            OH_AudioStreamBuilder_SetSamplingRate(builder, sample_rate);
            OH_AudioStreamBuilder_SetChannelLayout(builder, CH_LAYOUT_STEREO);
            OH_AudioStreamBuilder_SetChannelCount(builder, 2);
            OH_AudioStreamBuilder_SetSampleFormat(builder, AUDIOSTREAM_SAMPLE_F32LE);
            OH_AudioStreamBuilder_SetEncodingType(builder, AUDIOSTREAM_ENCODING_TYPE_RAW);
            OH_AudioStreamBuilder_SetLatencyMode(builder, latency_mode);
            OH_AudioStreamBuilder_SetRendererInfo(builder, AUDIOSTREAM_USAGE_MUSIC);
            OH_AudioStreamBuilder_SetRendererWriteDataCallback(
                builder,
                ohos_write_data_callback,
                ctx_ptr as *mut c_void,
            );
            OH_AudioStreamBuilder_SetRendererInterruptCallback(
                builder,
                ohos_interrupt_callback,
                ctx_ptr as *mut c_void,
            );
            OH_AudioStreamBuilder_SetRendererErrorCallback(
                builder,
                ohos_error_callback,
                ctx_ptr as *mut c_void,
            );
            OH_AudioStreamBuilder_SetRendererOutputDeviceChangeCallback(
                builder,
                ohos_device_change_callback,
                ctx_ptr as *mut c_void,
            );
        }

        let mut renderer: *mut OH_AudioRenderer = null_mut();
        let gen_rc = unsafe { OH_AudioStreamBuilder_GenerateRenderer(builder, &mut renderer) };
        unsafe {
            OH_AudioStreamBuilder_Destroy(builder);
        }

        if gen_rc != AUDIOSTREAM_SUCCESS || renderer.is_null() {
            return Err(AudioSinkError::BackendFailure(format!(
                "OH_AudioStreamBuilder_GenerateRenderer failed ({gen_rc}, sr={sample_rate_hz}, mode={latency_mode})"
            )));
        }

        let mut negotiated_sr: i32 = 0;
        let query_rc = unsafe { OH_AudioRenderer_GetSamplingRate(renderer, &mut negotiated_sr) };
        let actual_sr = if query_rc == AUDIOSTREAM_SUCCESS && negotiated_sr >= 8_000 {
            negotiated_sr as u32
        } else {
            sample_rate_hz.max(8_000)
        };
        Ok((renderer, actual_sr))
    }

    fn raw_state(&self) -> i32 {
        if self.renderer.is_null() {
            return AUDIOSTREAM_STATE_RELEASED;
        }
        let mut state: i32 = AUDIOSTREAM_STATE_INVALID;
        let rc = unsafe { OH_AudioRenderer_GetCurrentState(self.renderer, &mut state) };
        if rc != AUDIOSTREAM_SUCCESS {
            AUDIOSTREAM_STATE_INVALID
        } else {
            state
        }
    }

    fn close_current_renderer(&mut self) {
        if !self.renderer.is_null() {
            unsafe {
                let _ = OH_AudioRenderer_Stop(self.renderer);
                // `OH_AudioRenderer_Release` blocks until callbacks have exited,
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

    fn requested_sample_rate_hz(&self) -> u32 {
        self.requested_sample_rate_hz
    }

    fn is_disconnected(&self) -> bool {
        if self.renderer.is_null() {
            return true;
        }
        if unsafe { (*self.ctx_ptr).disconnected.load(Ordering::Acquire) } {
            return true;
        }
        matches!(
            self.raw_state(),
            AUDIOSTREAM_STATE_INVALID | AUDIOSTREAM_STATE_RELEASED
        )
    }

    fn start(&mut self) -> Result<(), AudioSinkError> {
        let _ = self.ensure_running()?;
        Ok(())
    }

    fn pause(&mut self) -> Result<(), AudioSinkError> {
        if self.renderer.is_null() || self.is_disconnected() {
            return Ok(());
        }
        let state = self.raw_state();
        if matches!(
            state,
            AUDIOSTREAM_STATE_PAUSED
                | AUDIOSTREAM_STATE_STOPPED
                | AUDIOSTREAM_STATE_PREPARED
                | AUDIOSTREAM_STATE_NEW
        ) {
            return Ok(());
        }
        let rc = unsafe { OH_AudioRenderer_Pause(self.renderer) };
        if rc != AUDIOSTREAM_SUCCESS {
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
        if rc != AUDIOSTREAM_SUCCESS {
            return Err(AudioSinkError::BackendFailure(format!(
                "OH_AudioRenderer_Stop failed ({rc})"
            )));
        }
        Ok(())
    }

    fn flush(&mut self) -> Result<(), AudioSinkError> {
        if self.renderer.is_null() || self.is_disconnected() {
            return Ok(());
        }
        let state = self.raw_state();
        // OHAudio NDK contract: `OH_AudioRenderer_Flush` is legal only in PAUSED or STOPPED state.
        if state == AUDIOSTREAM_STATE_RUNNING {
            let pause_rc = unsafe { OH_AudioRenderer_Pause(self.renderer) };
            if pause_rc == AUDIOSTREAM_SUCCESS {
                let _ = unsafe { OH_AudioRenderer_Flush(self.renderer) };
            }
            let start_rc = unsafe { OH_AudioRenderer_Start(self.renderer) };
            if start_rc != AUDIOSTREAM_SUCCESS {
                let _ = self.recover_stream()?;
            }
        } else if matches!(state, AUDIOSTREAM_STATE_PAUSED | AUDIOSTREAM_STATE_STOPPED) {
            let _ = unsafe { OH_AudioRenderer_Flush(self.renderer) };
        }
        Ok(())
    }

    fn ensure_running(&mut self) -> Result<u32, AudioSinkError> {
        if self.is_disconnected() {
            return self.recover_stream();
        }
        let state = self.raw_state();
        if state == AUDIOSTREAM_STATE_RUNNING {
            return Ok(self.actual_sample_rate_hz);
        }
        let rc = unsafe { OH_AudioRenderer_Start(self.renderer) };
        if rc == AUDIOSTREAM_SUCCESS {
            return Ok(self.actual_sample_rate_hz);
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
        self.close_current_renderer();
        unsafe {
            (*self.ctx_ptr).disconnected.store(false, Ordering::Release);
            // Stream is closed so RT callback has exited; flush any stale pre-seek/pre-switch
            // samples immediately so `rtrb` has full room before the new stream starts.
            (*(*self.ctx_ptr).consumer.get()).discard_stale_now();
        }
        match Self::open_raw_renderer(self.requested_sample_rate_hz, self.ctx_ptr) {
            Ok((new_renderer, actual_sr)) => {
                self.renderer = new_renderer;
                self.actual_sample_rate_hz = actual_sr;
                let start_rc = unsafe { OH_AudioRenderer_Start(self.renderer) };
                if start_rc != AUDIOSTREAM_SUCCESS {
                    unsafe {
                        (*self.ctx_ptr).disconnected.store(true, Ordering::Release);
                    }
                    return Err(AudioSinkError::BackendFailure(format!(
                        "OH_AudioRenderer_Start after reopen failed ({start_rc})"
                    )));
                }
                Ok(actual_sr)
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
