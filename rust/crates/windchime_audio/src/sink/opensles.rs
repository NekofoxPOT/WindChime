//! Direct hand-written `extern "C"` bindings to Android NDK `libOpenSLES.so` (D11).
//!
//! Provides a zero-dependency, lock-free, allocation-free stereo PCM output backend using
//! `SLAndroidSimpleBufferQueueItf` double-buffered ping-pong callbacks (`2 × 480` frames = 20ms).
//! Supports live hot-switching with [`super::aaudio::AAudioOutputStream`] while preserving
//! the bound [`RealtimeConsumer`], and lays the foundation for Android 7+ compatibility.

#![allow(non_camel_case_types)]

use std::cell::UnsafeCell;
use std::ffi::c_void;
use std::ptr::{null, null_mut};
use std::sync::atomic::{AtomicBool, Ordering};

use crate::ring::RealtimeConsumer;
use crate::sink::{
    candidate_output_sample_rates, normalize_target_sample_rate, AudioBackendKind, AudioSinkError,
    RealtimeOutputStream,
};

type SLuint32 = u32;
type SLint32 = i32;
type SLuint16 = u16;
type SLint16 = i16;
type SLboolean = SLuint32;
type SLresult = SLuint32;
type SLInterfaceID = *const c_void;

type SLObjectItf = *const *const SLObjectItf_;
type SLEngineItf = *const *const SLEngineItf_;
type SLPlayItf = *const *const SLPlayItf_;
type SLAndroidSimpleBufferQueueItf = *const *const SLAndroidSimpleBufferQueueItf_;

type SLAndroidSimpleBufferQueueCallback =
    extern "C" fn(caller: SLAndroidSimpleBufferQueueItf, p_context: *mut c_void);

const SL_RESULT_SUCCESS: SLresult = 0x0000_0000;
const SL_BOOLEAN_FALSE: SLboolean = 0x0000_0000;
const SL_BOOLEAN_TRUE: SLboolean = 0x0000_0001;

const SL_DATALOCATOR_OUTPUTMIX: SLuint32 = 0x0000_0004;
const SL_DATALOCATOR_ANDROIDSIMPLEBUFFERQUEUE: SLuint32 = 0x8000_07BD;
const SL_DATAFORMAT_PCM: SLuint32 = 0x0000_0002;
const SL_PCMSAMPLEFORMAT_FIXED_16: SLuint32 = 0x0010;
const SL_SPEAKER_FRONT_LEFT: SLuint32 = 0x0000_0001;
const SL_SPEAKER_FRONT_RIGHT: SLuint32 = 0x0000_0002;
const SL_BYTEORDER_LITTLEENDIAN: SLuint32 = 0x0000_0002;

const SL_PLAYSTATE_STOPPED: SLuint32 = 0x0000_0001;
const SL_PLAYSTATE_PAUSED: SLuint32 = 0x0000_0002;
const SL_PLAYSTATE_PLAYING: SLuint32 = 0x0000_0003;

const SL_SAMPLINGRATE_44_1: SLuint32 = 44_100_000;
const SL_SAMPLINGRATE_48: SLuint32 = 48_000_000;
const SL_SAMPLINGRATE_88_2: SLuint32 = 88_200_000;
const SL_SAMPLINGRATE_96: SLuint32 = 96_000_000;
const SL_SAMPLINGRATE_176_4: SLuint32 = 176_400_000;
const SL_SAMPLINGRATE_192: SLuint32 = 192_000_000;

const FRAMES_PER_BUFFER: usize = 960;
const SAMPLES_PER_BUFFER: usize = FRAMES_PER_BUFFER * 2;
const NUM_BUFFERS: usize = 4;

#[repr(C)]
struct SLDataLocator_AndroidSimpleBufferQueue {
    locator_type: SLuint32,
    num_buffers: SLuint32,
}

#[repr(C)]
struct SLDataLocator_OutputMix {
    locator_type: SLuint32,
    output_mix: SLObjectItf,
}

#[repr(C)]
struct SLDataFormat_PCM {
    format_type: SLuint32,
    num_channels: SLuint32,
    samples_per_sec: SLuint32,
    bits_per_sample: SLuint32,
    container_size: SLuint32,
    channel_mask: SLuint32,
    endianness: SLuint32,
}

#[repr(C)]
struct SLDataSource {
    p_locator: *mut c_void,
    p_format: *mut c_void,
}

#[repr(C)]
struct SLDataSink {
    p_locator: *mut c_void,
    p_format: *mut c_void,
}

#[repr(C)]
struct SLAndroidSimpleBufferQueueState {
    count: SLuint32,
    index: SLuint32,
}

#[repr(C)]
struct SLObjectItf_ {
    realize: extern "C" fn(self_: SLObjectItf, async_: SLboolean) -> SLresult,
    resume: extern "C" fn(self_: SLObjectItf, async_: SLboolean) -> SLresult,
    get_state: extern "C" fn(self_: SLObjectItf, p_state: *mut SLuint32) -> SLresult,
    get_interface:
        extern "C" fn(self_: SLObjectItf, iid: SLInterfaceID, p_interface: *mut c_void) -> SLresult,
    register_callback: extern "C" fn(
        self_: SLObjectItf,
        callback: *const c_void,
        p_context: *mut c_void,
    ) -> SLresult,
    abort_async_operation: extern "C" fn(self_: SLObjectItf),
    destroy: extern "C" fn(self_: SLObjectItf),
    set_priority:
        extern "C" fn(self_: SLObjectItf, priority: SLint32, preemptable: SLboolean) -> SLresult,
    get_priority: extern "C" fn(
        self_: SLObjectItf,
        p_priority: *mut SLint32,
        p_preemptable: *mut SLboolean,
    ) -> SLresult,
    set_loss_of_control_interfaces: extern "C" fn(
        self_: SLObjectItf,
        num_interfaces: SLint16,
        p_interface_ids: *mut SLInterfaceID,
        enabled: SLboolean,
    ) -> SLresult,
}

#[repr(C)]
struct SLEngineItf_ {
    create_led_device: *const c_void,
    create_vibra_device: *const c_void,
    create_audio_player: extern "C" fn(
        self_: SLEngineItf,
        p_player: *mut SLObjectItf,
        p_audio_src: *mut SLDataSource,
        p_audio_snk: *mut SLDataSink,
        num_interfaces: SLuint32,
        p_interface_ids: *const SLInterfaceID,
        p_interface_required: *const SLboolean,
    ) -> SLresult,
    create_audio_recorder: *const c_void,
    create_midi_player: *const c_void,
    create_listener: *const c_void,
    create_3d_group: *const c_void,
    create_output_mix: extern "C" fn(
        self_: SLEngineItf,
        p_mix: *mut SLObjectItf,
        num_interfaces: SLuint32,
        p_interface_ids: *const SLInterfaceID,
        p_interface_required: *const SLboolean,
    ) -> SLresult,
}

#[repr(C)]
struct SLPlayItf_ {
    set_play_state: extern "C" fn(self_: SLPlayItf, state: SLuint32) -> SLresult,
    get_play_state: extern "C" fn(self_: SLPlayItf, p_state: *mut SLuint32) -> SLresult,
}

#[repr(C)]
struct SLAndroidSimpleBufferQueueItf_ {
    enqueue: extern "C" fn(
        self_: SLAndroidSimpleBufferQueueItf,
        p_buffer: *const c_void,
        size: SLuint32,
    ) -> SLresult,
    clear: extern "C" fn(self_: SLAndroidSimpleBufferQueueItf) -> SLresult,
    get_state: extern "C" fn(
        self_: SLAndroidSimpleBufferQueueItf,
        p_state: *mut SLAndroidSimpleBufferQueueState,
    ) -> SLresult,
    register_callback: extern "C" fn(
        self_: SLAndroidSimpleBufferQueueItf,
        callback: SLAndroidSimpleBufferQueueCallback,
        p_context: *mut c_void,
    ) -> SLresult,
}

#[link(name = "OpenSLES")]
extern "C" {
    static SL_IID_ENGINE: SLInterfaceID;
    static SL_IID_PLAY: SLInterfaceID;
    static SL_IID_ANDROIDSIMPLEBUFFERQUEUE: SLInterfaceID;

    fn slCreateEngine(
        p_engine: *mut SLObjectItf,
        num_options: SLuint32,
        p_engine_options: *const c_void,
        num_interfaces: SLuint32,
        p_interface_ids: *const SLInterfaceID,
        p_interface_required: *const SLboolean,
    ) -> SLresult;
}

/// Lock-free, zero-allocation callback context owned by [`OpenSlEsOutputStream`].
struct OpenSlEsCallbackContext {
    consumer: UnsafeCell<RealtimeConsumer>,
    f32_scratch: UnsafeCell<[f32; SAMPLES_PER_BUFFER]>,
    pcm_buffers: UnsafeCell<[[i16; SAMPLES_PER_BUFFER]; NUM_BUFFERS]>,
    next_buf_idx: UnsafeCell<usize>,
    active: AtomicBool,
}

#[inline]
unsafe fn fill_and_enqueue_next(bq: SLAndroidSimpleBufferQueueItf, ctx: &OpenSlEsCallbackContext) {
    let consumer = &mut *ctx.consumer.get();
    let scratch = &mut *ctx.f32_scratch.get();
    let buffers = &mut *ctx.pcm_buffers.get();
    let idx_slot = &mut *ctx.next_buf_idx.get();

    let idx = *idx_slot % NUM_BUFFERS;
    *idx_slot = (idx + 1) % NUM_BUFFERS;

    consumer.fill_stereo_output(scratch);
    let dst = &mut buffers[idx];
    for (out, &sample) in dst.iter_mut().zip(scratch.iter()) {
        *out = (sample.clamp(-1.0, 1.0) * 32767.0) as i16;
    }

    let byte_len = (SAMPLES_PER_BUFFER * std::mem::size_of::<i16>()) as SLuint32;
    let _ = ((**bq).enqueue)(bq, dst.as_ptr() as *const c_void, byte_len);
}

extern "C" fn opensles_bq_callback(caller: SLAndroidSimpleBufferQueueItf, p_context: *mut c_void) {
    if caller.is_null() || p_context.is_null() {
        return;
    }
    let ctx = unsafe { &*(p_context as *const OpenSlEsCallbackContext) };
    if !ctx.active.load(Ordering::Acquire) {
        return;
    }
    unsafe {
        fill_and_enqueue_next(caller, ctx);
    }
}

fn to_opensles_milli_hz(sr: u32) -> Option<SLuint32> {
    match sr {
        44_100 => Some(SL_SAMPLINGRATE_44_1),
        48_000 => Some(SL_SAMPLINGRATE_48),
        88_200 => Some(SL_SAMPLINGRATE_88_2),
        96_000 => Some(SL_SAMPLINGRATE_96),
        176_400 => Some(SL_SAMPLINGRATE_176_4),
        192_000 => Some(SL_SAMPLINGRATE_192),
        _ => None,
    }
}

struct OpenSlEsHandles {
    engine_obj: SLObjectItf,
    output_mix_obj: SLObjectItf,
    player_obj: SLObjectItf,
    play_itf: SLPlayItf,
    bq_itf: SLAndroidSimpleBufferQueueItf,
    actual_sr: u32,
}

pub struct OpenSlEsOutputStream {
    handles: Option<OpenSlEsHandles>,
    ctx_ptr: *mut OpenSlEsCallbackContext,
    requested_sample_rate_hz: u32,
    actual_sample_rate_hz: u32,
}

unsafe impl Send for OpenSlEsOutputStream {}

impl OpenSlEsOutputStream {
    pub fn open_or_return(
        requested_sample_rate_hz: u32,
        consumer: RealtimeConsumer,
    ) -> Result<Self, (AudioSinkError, RealtimeConsumer)> {
        let ctx_ptr = Box::into_raw(Box::new(OpenSlEsCallbackContext {
            consumer: UnsafeCell::new(consumer),
            f32_scratch: UnsafeCell::new([0.0; SAMPLES_PER_BUFFER]),
            pcm_buffers: UnsafeCell::new([[0; SAMPLES_PER_BUFFER]; NUM_BUFFERS]),
            next_buf_idx: UnsafeCell::new(0),
            active: AtomicBool::new(false),
        }));

        let normalized_req = normalize_target_sample_rate(requested_sample_rate_hz);
        match Self::create_handles(normalized_req, ctx_ptr) {
            Ok(handles) => {
                let actual_sr = handles.actual_sr;
                Ok(Self {
                    handles: Some(handles),
                    ctx_ptr,
                    requested_sample_rate_hz: normalized_req,
                    actual_sample_rate_hz: actual_sr,
                })
            }
            Err(err) => {
                let ctx = unsafe { Box::from_raw(ctx_ptr) };
                Err((err, ctx.consumer.into_inner()))
            }
        }
    }

    fn create_handles(
        requested_sample_rate_hz: u32,
        ctx_ptr: *mut OpenSlEsCallbackContext,
    ) -> Result<OpenSlEsHandles, AudioSinkError> {
        let mut last_err: Option<AudioSinkError> = None;
        for sr in candidate_output_sample_rates(requested_sample_rate_hz) {
            let Some(sl_sr) = to_opensles_milli_hz(sr) else {
                continue;
            };
            match Self::create_handles_for_rate(sr, sl_sr, ctx_ptr) {
                Ok(h) => return Ok(h),
                Err(e) => last_err = Some(e),
            }
        }
        Err(last_err.unwrap_or_else(|| {
            AudioSinkError::BackendFailure("OpenSL ES failed to open any candidate rate".into())
        }))
    }

    fn create_handles_for_rate(
        actual_sr: u32,
        sl_sr: SLuint32,
        ctx_ptr: *mut OpenSlEsCallbackContext,
    ) -> Result<OpenSlEsHandles, AudioSinkError> {
        let mut engine_obj: SLObjectItf = null();
        let rc = unsafe { slCreateEngine(&mut engine_obj, 0, null(), 0, null(), null()) };
        if rc != SL_RESULT_SUCCESS || engine_obj.is_null() {
            return Err(AudioSinkError::BackendFailure(format!(
                "slCreateEngine failed ({rc})"
            )));
        }

        let realize_eng = unsafe { ((**engine_obj).realize)(engine_obj, SL_BOOLEAN_FALSE) };
        if realize_eng != SL_RESULT_SUCCESS {
            unsafe { ((**engine_obj).destroy)(engine_obj) };
            return Err(AudioSinkError::BackendFailure(format!(
                "OpenSL ES engine Realize failed ({realize_eng})"
            )));
        }

        let mut engine_itf: SLEngineItf = null();
        let get_eng = unsafe {
            ((**engine_obj).get_interface)(
                engine_obj,
                SL_IID_ENGINE,
                &mut engine_itf as *mut SLEngineItf as *mut c_void,
            )
        };
        if get_eng != SL_RESULT_SUCCESS || engine_itf.is_null() {
            unsafe { ((**engine_obj).destroy)(engine_obj) };
            return Err(AudioSinkError::BackendFailure(format!(
                "OpenSL ES GetInterface(ENGINE) failed ({get_eng})"
            )));
        }

        let mut output_mix_obj: SLObjectItf = null();
        let mk_mix = unsafe {
            ((**engine_itf).create_output_mix)(engine_itf, &mut output_mix_obj, 0, null(), null())
        };
        if mk_mix != SL_RESULT_SUCCESS || output_mix_obj.is_null() {
            unsafe { ((**engine_obj).destroy)(engine_obj) };
            return Err(AudioSinkError::BackendFailure(format!(
                "OpenSL ES CreateOutputMix failed ({mk_mix})"
            )));
        }

        let realize_mix = unsafe { ((**output_mix_obj).realize)(output_mix_obj, SL_BOOLEAN_FALSE) };
        if realize_mix != SL_RESULT_SUCCESS {
            unsafe {
                ((**output_mix_obj).destroy)(output_mix_obj);
                ((**engine_obj).destroy)(engine_obj);
            }
            return Err(AudioSinkError::BackendFailure(format!(
                "OpenSL ES outputMix Realize failed ({realize_mix})"
            )));
        }

        let mut loc_bufq = SLDataLocator_AndroidSimpleBufferQueue {
            locator_type: SL_DATALOCATOR_ANDROIDSIMPLEBUFFERQUEUE,
            num_buffers: NUM_BUFFERS as SLuint32,
        };
        let mut format_pcm = SLDataFormat_PCM {
            format_type: SL_DATAFORMAT_PCM,
            num_channels: 2,
            samples_per_sec: sl_sr,
            bits_per_sample: SL_PCMSAMPLEFORMAT_FIXED_16,
            container_size: SL_PCMSAMPLEFORMAT_FIXED_16,
            channel_mask: SL_SPEAKER_FRONT_LEFT | SL_SPEAKER_FRONT_RIGHT,
            endianness: SL_BYTEORDER_LITTLEENDIAN,
        };
        let mut audio_src = SLDataSource {
            p_locator: &mut loc_bufq as *mut _ as *mut c_void,
            p_format: &mut format_pcm as *mut _ as *mut c_void,
        };

        let mut loc_outmix = SLDataLocator_OutputMix {
            locator_type: SL_DATALOCATOR_OUTPUTMIX,
            output_mix: output_mix_obj,
        };
        let mut audio_snk = SLDataSink {
            p_locator: &mut loc_outmix as *mut _ as *mut c_void,
            p_format: null_mut(),
        };

        let ids = [unsafe { SL_IID_ANDROIDSIMPLEBUFFERQUEUE }];
        let req = [SL_BOOLEAN_TRUE];
        let mut player_obj: SLObjectItf = null();
        let mk_player = unsafe {
            ((**engine_itf).create_audio_player)(
                engine_itf,
                &mut player_obj,
                &mut audio_src,
                &mut audio_snk,
                ids.len() as SLuint32,
                ids.as_ptr(),
                req.as_ptr(),
            )
        };
        if mk_player != SL_RESULT_SUCCESS || player_obj.is_null() {
            unsafe {
                ((**output_mix_obj).destroy)(output_mix_obj);
                ((**engine_obj).destroy)(engine_obj);
            }
            return Err(AudioSinkError::BackendFailure(format!(
                "OpenSL ES CreateAudioPlayer failed ({mk_player})"
            )));
        }

        let realize_player = unsafe { ((**player_obj).realize)(player_obj, SL_BOOLEAN_FALSE) };
        if realize_player != SL_RESULT_SUCCESS {
            unsafe {
                ((**player_obj).destroy)(player_obj);
                ((**output_mix_obj).destroy)(output_mix_obj);
                ((**engine_obj).destroy)(engine_obj);
            }
            return Err(AudioSinkError::BackendFailure(format!(
                "OpenSL ES player Realize failed ({realize_player})"
            )));
        }

        let mut play_itf: SLPlayItf = null();
        let get_play = unsafe {
            ((**player_obj).get_interface)(
                player_obj,
                SL_IID_PLAY,
                &mut play_itf as *mut SLPlayItf as *mut c_void,
            )
        };
        let mut bq_itf: SLAndroidSimpleBufferQueueItf = null();
        let get_bq = unsafe {
            ((**player_obj).get_interface)(
                player_obj,
                SL_IID_ANDROIDSIMPLEBUFFERQUEUE,
                &mut bq_itf as *mut SLAndroidSimpleBufferQueueItf as *mut c_void,
            )
        };
        if get_play != SL_RESULT_SUCCESS
            || play_itf.is_null()
            || get_bq != SL_RESULT_SUCCESS
            || bq_itf.is_null()
        {
            unsafe {
                ((**player_obj).destroy)(player_obj);
                ((**output_mix_obj).destroy)(output_mix_obj);
                ((**engine_obj).destroy)(engine_obj);
            }
            return Err(AudioSinkError::BackendFailure(
                "OpenSL ES GetInterface(PLAY/BQ) failed".into(),
            ));
        }

        let reg_cb = unsafe {
            ((**bq_itf).register_callback)(bq_itf, opensles_bq_callback, ctx_ptr as *mut c_void)
        };
        if reg_cb != SL_RESULT_SUCCESS {
            unsafe {
                ((**player_obj).destroy)(player_obj);
                ((**output_mix_obj).destroy)(output_mix_obj);
                ((**engine_obj).destroy)(engine_obj);
            }
            return Err(AudioSinkError::BackendFailure(format!(
                "OpenSL ES RegisterCallback failed ({reg_cb})"
            )));
        }

        Ok(OpenSlEsHandles {
            engine_obj,
            output_mix_obj,
            player_obj,
            play_itf,
            bq_itf,
            actual_sr,
        })
    }

    fn destroy_handles(&mut self) {
        if !self.ctx_ptr.is_null() {
            unsafe {
                (*self.ctx_ptr).active.store(false, Ordering::Release);
            }
        }
        if let Some(h) = self.handles.take() {
            unsafe {
                let _ = ((**h.play_itf).set_play_state)(h.play_itf, SL_PLAYSTATE_STOPPED);
                let _ = ((**h.bq_itf).clear)(h.bq_itf);
                // Destroy in strict reverse creation order: player -> output mix -> engine.
                ((**h.player_obj).destroy)(h.player_obj);
                ((**h.output_mix_obj).destroy)(h.output_mix_obj);
                ((**h.engine_obj).destroy)(h.engine_obj);
            }
        }
    }

    fn prime_queue_if_empty(&self, h: &OpenSlEsHandles) {
        if self.ctx_ptr.is_null() {
            return;
        }
        let mut state = SLAndroidSimpleBufferQueueState { count: 0, index: 0 };
        let rc = unsafe { ((**h.bq_itf).get_state)(h.bq_itf, &mut state) };
        if rc == SL_RESULT_SUCCESS && state.count == 0 {
            let ctx = unsafe { &*self.ctx_ptr };
            for _ in 0..NUM_BUFFERS {
                unsafe {
                    fill_and_enqueue_next(h.bq_itf, ctx);
                }
            }
        }
    }
}

impl RealtimeOutputStream for OpenSlEsOutputStream {
    fn backend_kind(&self) -> AudioBackendKind {
        AudioBackendKind::OpenSlEs
    }

    fn actual_sample_rate_hz(&self) -> u32 {
        self.actual_sample_rate_hz
    }

    fn requested_sample_rate_hz(&self) -> u32 {
        self.requested_sample_rate_hz
    }

    fn is_disconnected(&self) -> bool {
        self.handles.is_none()
    }

    fn start(&mut self) -> Result<(), AudioSinkError> {
        if self.handles.is_none() {
            let _ = self.recover_stream()?;
            return Ok(());
        }
        if !self.ctx_ptr.is_null() {
            unsafe {
                (*self.ctx_ptr).active.store(true, Ordering::Release);
            }
        }
        let h = self.handles.as_ref().unwrap();
        let rc = unsafe { ((**h.play_itf).set_play_state)(h.play_itf, SL_PLAYSTATE_PLAYING) };
        if rc != SL_RESULT_SUCCESS {
            let _ = self.recover_stream()?;
            return Ok(());
        }
        self.prime_queue_if_empty(h);
        Ok(())
    }

    fn pause(&mut self) -> Result<(), AudioSinkError> {
        let Some(h) = self.handles.as_ref() else {
            return Ok(());
        };
        let rc = unsafe { ((**h.play_itf).set_play_state)(h.play_itf, SL_PLAYSTATE_PAUSED) };
        if rc != SL_RESULT_SUCCESS {
            return Err(AudioSinkError::BackendFailure(format!(
                "OpenSL ES SetPlayState(PAUSED) failed ({rc})"
            )));
        }
        Ok(())
    }

    fn stop(&mut self) -> Result<(), AudioSinkError> {
        if !self.ctx_ptr.is_null() {
            unsafe {
                (*self.ctx_ptr).active.store(false, Ordering::Release);
            }
        }
        let Some(h) = self.handles.as_ref() else {
            return Ok(());
        };
        let _ = unsafe { ((**h.play_itf).set_play_state)(h.play_itf, SL_PLAYSTATE_STOPPED) };
        let _ = unsafe { ((**h.bq_itf).clear)(h.bq_itf) };
        Ok(())
    }

    fn ensure_running(&mut self) -> Result<u32, AudioSinkError> {
        if self.handles.is_none() {
            return self.recover_stream();
        }
        if !self.ctx_ptr.is_null() {
            unsafe {
                (*self.ctx_ptr).active.store(true, Ordering::Release);
            }
        }
        let h = self.handles.as_ref().unwrap();
        let mut play_state: SLuint32 = SL_PLAYSTATE_STOPPED;
        let rc = unsafe { ((**h.play_itf).get_play_state)(h.play_itf, &mut play_state) };
        if rc == SL_RESULT_SUCCESS && play_state == SL_PLAYSTATE_PLAYING {
            self.prime_queue_if_empty(h);
            return Ok(self.actual_sample_rate_hz);
        }
        let set_rc = unsafe { ((**h.play_itf).set_play_state)(h.play_itf, SL_PLAYSTATE_PLAYING) };
        if set_rc == SL_RESULT_SUCCESS {
            self.prime_queue_if_empty(h);
            return Ok(self.actual_sample_rate_hz);
        }
        self.recover_stream()
    }

    fn reconfigure_sample_rate(&mut self, requested_hz: u32) -> Result<u32, AudioSinkError> {
        let normalized = normalize_target_sample_rate(requested_hz);
        if self.handles.is_some() && self.requested_sample_rate_hz == normalized {
            return self.ensure_running();
        }
        self.requested_sample_rate_hz = normalized;
        self.recover_stream()
    }

    fn recover_stream(&mut self) -> Result<u32, AudioSinkError> {
        self.destroy_handles();
        if self.ctx_ptr.is_null() {
            return Err(AudioSinkError::NotOpened);
        }
        unsafe {
            (*(*self.ctx_ptr).consumer.get()).discard_stale_now();
        }
        let handles = Self::create_handles(self.requested_sample_rate_hz, self.ctx_ptr)?;
        let actual_sr = handles.actual_sr;
        self.actual_sample_rate_hz = actual_sr;
        unsafe {
            (*self.ctx_ptr).active.store(true, Ordering::Release);
            let rc = ((**handles.play_itf).set_play_state)(handles.play_itf, SL_PLAYSTATE_PLAYING);
            if rc != SL_RESULT_SUCCESS {
                self.handles = Some(handles);
                self.destroy_handles();
                return Err(AudioSinkError::BackendFailure(format!(
                    "OpenSL ES SetPlayState(PLAYING) after reopen failed ({rc})"
                )));
            }
        }
        self.prime_queue_if_empty(&handles);
        self.handles = Some(handles);
        Ok(actual_sr)
    }

    fn into_consumer(mut self: Box<Self>) -> Option<RealtimeConsumer> {
        self.destroy_handles();
        if self.ctx_ptr.is_null() {
            return None;
        }
        let ctx = unsafe { Box::from_raw(self.ctx_ptr) };
        self.ctx_ptr = null_mut();
        Some(ctx.consumer.into_inner())
    }
}

impl Drop for OpenSlEsOutputStream {
    fn drop(&mut self) {
        self.destroy_handles();
        if !self.ctx_ptr.is_null() {
            unsafe {
                drop(Box::from_raw(self.ctx_ptr));
            }
            self.ctx_ptr = null_mut();
        }
    }
}
