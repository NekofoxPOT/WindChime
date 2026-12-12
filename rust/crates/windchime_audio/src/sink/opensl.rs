//! Hand-written OpenSL ES 1.0.1 `extern "C"` bindings for Android 7.0 (API 24) output.
//!
//! `libaaudio.so` only exists from API 26, so the `android-nougat` branch (D11) needs a
//! fallback that is available down to API 21. This sink streams interleaved stereo `f32`
//! PCM through the platform's `SLAndroidSimpleBufferQueue` interface.
//!
//! The buffer-queue callback runs on the platform audio thread and MUST stay real-time:
//! it only pulls frames from the lock-free [`RealtimeConsumer`] and re-enqueues the freed
//! buffer — no locks, no heap allocation, no file I/O, no logging, no FFI into Flutter.
//!
//! Interface/vtable layouts below are transcribed from the NDK headers
//! (`SLES/OpenSLES.h`, `SLES/OpenSLES_Android.h`) so the build needs no C compiler and no
//! extra crate.

#![allow(non_camel_case_types, non_snake_case)]

use std::ffi::c_void;
use std::ptr::null_mut;

use crate::ring::RealtimeConsumer;
use crate::sink::{AudioBackendKind, AudioSinkError, RealtimeOutputStream};

type SLuint32 = u32;
type SLboolean = u32;
type SLresult = u32;

type SLInterfaceID = *const SLInterfaceID_;
type SLObjectItf = *const *const SLObjectItfVtbl;
type SLEngineItf = *const *const SLEngineItfVtbl;
type SLPlayItf = *const *const SLPlayItfVtbl;
type SLAndroidSimpleBufferQueueItf = *const *const SLAndroidSimpleBufferQueueItfVtbl;

const SL_RESULT_SUCCESS: SLresult = 0;
const SL_BOOLEAN_FALSE: SLboolean = 0;
const SL_BOOLEAN_TRUE: SLboolean = 1;

const SL_DATALOCATOR_ANDROIDSIMPLEBUFFERQUEUE: SLuint32 = 0x8000_07BD;
const SL_DATALOCATOR_OUTPUTMIX: SLuint32 = 0x0000_0004;

const SL_DATAFORMAT_PCM: SLuint32 = 0x0000_0002;
const SL_ANDROID_DATAFORMAT_PCM_EX: SLuint32 = 0x0000_0004;
const SL_ANDROID_PCM_REPRESENTATION_SIGNED_INT: SLuint32 = 0x0000_0001;
const SL_ANDROID_PCM_REPRESENTATION_FLOAT: SLuint32 = 0x0000_0003;
const SL_BYTEORDER_LITTLEENDIAN: SLuint32 = 0x0000_0002;
const SL_SPEAKER_FRONT_LEFT: SLuint32 = 0x0000_0001;
const SL_SPEAKER_FRONT_RIGHT: SLuint32 = 0x0000_0002;

const SL_PLAYSTATE_STOPPED: SLuint32 = 0x0000_0001;
const SL_PLAYSTATE_PAUSED: SLuint32 = 0x0000_0002;
const SL_PLAYSTATE_PLAYING: SLuint32 = 0x0000_0003;

/// Stereo frames per OpenSL ES buffer: 1024 frames ≈ 21 ms at 48 kHz.
const FRAMES_PER_BUFFER: usize = 1024;
const BUFFER_COUNT: usize = 2;

/// Opaque `SLInterfaceID` (an interface UUID pointer).
#[repr(C)]
struct SLInterfaceID_ {
    _id: SLuint32,
}

/// `struct SLObjectItf_` (NDK `SLES/OpenSLES.h` §SLObjectItf_). Only the slots we call are
/// named; the placeholders keep the exact vtable offsets (`Alloc` 0 / `Dealloc` 1 /
/// `GetState` 2 / `GetInterface` 3 / `RegisterCallback` 4 / `AbortAsyncOperation` 5 /
/// `Destroy` 6).
#[repr(C)]
struct SLObjectItfVtbl {
    realize: extern "C" fn(SLObjectItf, SLboolean) -> SLresult,
    _resume: *const c_void,
    _get_state: *const c_void,
    get_interface: extern "C" fn(SLObjectItf, SLInterfaceID, *mut c_void) -> SLresult,
    _register_callback: *const c_void,
    _abort_async_operation: *const c_void,
    destroy: extern "C" fn(SLObjectItf),
}

/// `struct SLEngineItf_` (NDK `SLES/OpenSLES.h`). Slots: 0 `CreateLEDDevice`,
/// 1 `CreateVibraDevice`, 2 `CreateAudioPlayer`, 3 `CreateAudioRecorder`,
/// 4 `CreateMidiPlayer`, 5 `CreateListener`, 6 `Create3DGroup`, 7 `CreateOutputMix`.
#[repr(C)]
struct SLEngineItfVtbl {
    _create_led_device: *const c_void,
    _create_vibra_device: *const c_void,
    create_audio_player: extern "C" fn(
        SLEngineItf,
        *mut SLObjectItf,
        *mut SLDataSource,
        *mut SLDataSink,
        SLuint32,
        *const SLInterfaceID,
        *const SLboolean,
    ) -> SLresult,
    _create_audio_recorder: *const c_void,
    _create_midi_player: *const c_void,
    _create_listener: *const c_void,
    _create_3d_group: *const c_void,
    create_output_mix: extern "C" fn(
        SLEngineItf,
        *mut SLObjectItf,
        SLuint32,
        *const SLInterfaceID,
        *const SLboolean,
    ) -> SLresult,
}

/// `struct SLPlayItf_` (NDK `SLES/OpenSLES.h`). Only `SetPlayState` is used.
#[repr(C)]
struct SLPlayItfVtbl {
    set_play_state: extern "C" fn(SLPlayItf, SLuint32) -> SLresult,
}

/// `struct SLAndroidSimpleBufferQueueItf_` (NDK `SLES/OpenSLES_Android.h`).
/// Slots: 0 `Enqueue`, 1 `Clear`, 2 `GetState`, 3 `RegisterCallback`.
#[repr(C)]
struct SLAndroidSimpleBufferQueueItfVtbl {
    enqueue: extern "C" fn(SLAndroidSimpleBufferQueueItf, *const c_void, SLuint32) -> SLresult,
    _clear: *const c_void,
    _get_state: *const c_void,
    register_callback:
        extern "C" fn(SLAndroidSimpleBufferQueueItf, SLAndroidSimpleBufferQueueCallback, *mut c_void) -> SLresult,
}

type SLAndroidSimpleBufferQueueCallback =
    extern "C" fn(SLAndroidSimpleBufferQueueItf, *mut c_void);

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
struct SLAndroidDataFormat_PCM_EX {
    format_type: SLuint32,
    num_channels: SLuint32,
    sample_rate: SLuint32,
    bits_per_sample: SLuint32,
    container_size: SLuint32,
    channel_mask: SLuint32,
    endianness: SLuint32,
    representation: SLuint32,
}

#[repr(C)]
struct SLDataSource {
    p_locator: *const c_void,
    p_format: *const c_void,
}

#[repr(C)]
struct SLDataSink {
    p_locator: *const c_void,
    p_format: *const c_void,
}

#[repr(C)]
struct SLEngineOption {
    feature: SLuint32,
    data: SLuint32,
}

#[link(name = "OpenSLES")]
extern "C" {
    fn slCreateEngine(
        p_engine: *mut SLObjectItf,
        num_options: SLuint32,
        engine_options: *const SLEngineOption,
        num_interfaces: SLuint32,
        interface_ids: *const SLInterfaceID,
        interface_required: *const SLboolean,
    ) -> SLresult;

    static SL_IID_ENGINE: SLInterfaceID;
    static SL_IID_PLAY: SLInterfaceID;
    static SL_IID_ANDROIDSIMPLEBUFFERQUEUE: SLInterfaceID;
}

/// RAII guard for an OpenSL ES object so partial construction never leaks native objects.
struct SlObject(SLObjectItf);

impl Drop for SlObject {
    fn drop(&mut self) {
        unsafe { destroy_object(self.0) }
    }
}

unsafe fn destroy_object(object: SLObjectItf) {
    if !object.is_null() {
        ((*(*object)).destroy)(object);
    }
}

unsafe fn realize_object(object: SLObjectItf, what: &str) -> Result<(), AudioSinkError> {
    let rc = ((*(*object)).realize)(object, SL_BOOLEAN_FALSE);
    if rc == SL_RESULT_SUCCESS {
        Ok(())
    } else {
        Err(sl_error(what, rc))
    }
}

unsafe fn get_interface(
    object: SLObjectItf,
    interface_id: SLInterfaceID,
    out: *mut c_void,
) -> SLresult {
    ((*(*object)).get_interface)(object, interface_id, out)
}

fn sl_error(what: &str, rc: SLresult) -> AudioSinkError {
    AudioSinkError::BackendFailure(format!("{what} failed (SLresult=0x{rc:08X})"))
}

/// Temporary bring-up diagnostics: append backend-init lines to the app's external files
/// dir (writable on API 24 without extra permissions). Remove once Android 7 output is
/// verified stable.
const DEBUG_LOG_PATH: &str =
    "/storage/emulated/0/Android/data/com.nekofox.windchime/files/opensl_debug.log";

fn debug_log(line: &str) {
    if let Some(parent) = std::path::Path::new(DEBUG_LOG_PATH).parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    if let Ok(mut file) = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(DEBUG_LOG_PATH)
    {
        use std::io::Write as _;
        let _ = writeln!(file, "{line}");
    }
}

/// Wire format of the samples handed to the platform mixer. Some Android 7 devices reject
/// float PCM in `CreateAudioPlayer` (MTK Meizu does), so the sink falls back to 16-bit
/// signed integer and converts in the real-time callback.
#[derive(Clone, Copy, Debug)]
enum PcmFormat {
    Float32,
    Int16,
    /// Legacy `SLDataFormat_PCM`: 16-bit integer identified by the classic (non-EX)
    /// format type. Some OEM OpenSL ES implementations (MTK/Meizu Android 7) reject
    /// `SLAndroidDataFormat_PCM_EX` with `SL_RESULT_FEATURE_UNSUPPORTED`.
    Int16Legacy,
}

impl PcmFormat {
    fn bits_per_sample(self) -> SLuint32 {
        match self {
            Self::Float32 => 32,
            Self::Int16 | Self::Int16Legacy => 16,
        }
    }

    fn is_int16(self) -> bool {
        matches!(self, Self::Int16 | Self::Int16Legacy)
    }

    fn representation(self) -> SLuint32 {
        match self {
            Self::Float32 => SL_ANDROID_PCM_REPRESENTATION_FLOAT,
            Self::Int16 | Self::Int16Legacy => SL_ANDROID_PCM_REPRESENTATION_SIGNED_INT,
        }
    }
}

/// Shared state handed to the OpenSL ES buffer-queue callback.
struct OpenSlEsState {
    consumer: RealtimeConsumer,
    format: PcmFormat,
    buffers: [[f32; FRAMES_PER_BUFFER * 2]; BUFFER_COUNT],
    int16_buffers: [[i16; FRAMES_PER_BUFFER * 2]; BUFFER_COUNT],
    next: usize,
}

/// Converts buffer `index` to the wire format (allocating nothing) and enqueues it.
unsafe fn enqueue_state_buffer(
    buffer_queue: SLAndroidSimpleBufferQueueItf,
    state: &mut OpenSlEsState,
    index: usize,
) -> SLresult {
    let byte_len: SLuint32;
    let pointer: *const c_void;
    match state.format {
        PcmFormat::Float32 => {
            let buffer = &state.buffers[index];
            byte_len = (buffer.len() * std::mem::size_of::<f32>()) as SLuint32;
            pointer = buffer.as_ptr().cast::<c_void>();
        }
        PcmFormat::Int16 | PcmFormat::Int16Legacy => {
            let source = &state.buffers[index];
            let target = &mut state.int16_buffers[index];
            for (sample, slot) in source.iter().zip(target.iter_mut()) {
                *slot = (sample.clamp(-1.0, 1.0) * i16::MAX as f32) as i16;
            }
            byte_len = (target.len() * std::mem::size_of::<i16>()) as SLuint32;
            pointer = target.as_ptr().cast::<c_void>();
        }
    }
    ((*(*buffer_queue)).enqueue)(buffer_queue, pointer, byte_len)
}

/// Platform audio thread callback: refill the just-freed buffer and re-enqueue it.
extern "C" fn on_buffer_complete(
    buffer_queue: SLAndroidSimpleBufferQueueItf,
    context: *mut c_void,
) {
    if context.is_null() || buffer_queue.is_null() {
        return;
    }
    unsafe {
        let state = &mut *(context as *mut OpenSlEsState);
        let index = state.next;
        state.next ^= 1;
        state
            .consumer
            .fill_stereo_output(&mut state.buffers[index]);
        let _ = enqueue_state_buffer(buffer_queue, state, index);
    }
}

pub struct OpenSlEsOutputStream {
    play: SLPlayItf,
    state: *mut OpenSlEsState,
    player: SlObject,
    output_mix: SlObject,
    engine: SlObject,
    actual_sample_rate_hz: u32,
}

// OpenSL ES objects are controlled from the engine thread while callbacks are delivered on
// a platform-owned thread; the raw pointers are valid for the lifetime of `self`.
unsafe impl Send for OpenSlEsOutputStream {}

/// Objects produced by one `CreateAudioPlayer` attempt, before the consumer is attached.
struct PlayerParts {
    play: SLPlayItf,
    buffer_queue: SLAndroidSimpleBufferQueueItf,
    player: SlObject,
    output_mix: SlObject,
    engine: SlObject,
    sample_rate_hz: u32,
}

impl OpenSlEsOutputStream {
    pub fn open(
        requested_sample_rate_hz: u32,
        consumer: RealtimeConsumer,
    ) -> Result<Self, AudioSinkError> {
        debug_log(&format!(
            "opensl::open requested_sr={requested_sample_rate_hz}"
        ));
        let mut last_error = AudioSinkError::BackendFailure(
            "OpenSL ES: no supported PCM representation".to_string(),
        );
        let mut chosen: Option<(PlayerParts, PcmFormat)> = None;
        // Some Android 7 devices reject float PCM in `CreateAudioPlayer`; fall back to
        // packed 16-bit integer and convert inside the real-time callback.
        for pcm_format in [PcmFormat::Float32, PcmFormat::Int16, PcmFormat::Int16Legacy] {
            match Self::open_parts(requested_sample_rate_hz, pcm_format) {
                Ok(parts) => {
                    chosen = Some((parts, pcm_format));
                    break;
                }
                Err(error) => {
                    debug_log(&format!(
                        "opensl::open FAILED format={pcm_format:?}: {error}"
                    ));
                    last_error = error;
                }
            }
        }
        let Some((parts, pcm_format)) = chosen else {
            return Err(last_error);
        };
        let stream = Self::attach(parts, pcm_format, consumer)?;
        debug_log(&format!(
            "opensl::open OK format={pcm_format:?} sr={}",
            stream.actual_sample_rate_hz
        ));
        Ok(stream)
    }

    fn open_parts(
        requested_sample_rate_hz: u32,
        pcm_format: PcmFormat,
    ) -> Result<PlayerParts, AudioSinkError> {
        let sample_rate_hz = if requested_sample_rate_hz > 0 {
            requested_sample_rate_hz
        } else {
            48_000
        };

        let engine_object = unsafe {
            let mut engine_object: SLObjectItf = null_mut();
            let rc = slCreateEngine(
                &mut engine_object,
                0,
                std::ptr::null(),
                0,
                std::ptr::null(),
                std::ptr::null(),
            );
            if rc != SL_RESULT_SUCCESS {
                return Err(sl_error("slCreateEngine", rc));
            }
            if engine_object.is_null() {
                return Err(AudioSinkError::BackendFailure(
                    "slCreateEngine returned a null engine object".to_string(),
                ));
            }
            engine_object
        };
        let engine = SlObject(engine_object);

        unsafe {
            realize_object(engine.0, "engine.Realize")?;
            debug_log("opensl step: engine realized");
        }

        let mut engine_itf: SLEngineItf = null_mut();
        unsafe {
            let rc = get_interface(
                engine.0,
                SL_IID_ENGINE,
                (&mut engine_itf as *mut SLEngineItf).cast::<c_void>(),
            );
            if rc != SL_RESULT_SUCCESS {
                return Err(sl_error("engine.GetInterface(SL_IID_ENGINE)", rc));
            }
        }

        let output_mix_object = unsafe {
            let mut output_mix_object: SLObjectItf = null_mut();
            let rc = ((*(*engine_itf)).create_output_mix)(
                engine_itf,
                &mut output_mix_object,
                0,
                std::ptr::null(),
                std::ptr::null(),
            );
            if rc != SL_RESULT_SUCCESS {
                return Err(sl_error("engine.CreateOutputMix", rc));
            }
            if output_mix_object.is_null() {
                return Err(AudioSinkError::BackendFailure(
                    "engine.CreateOutputMix returned a null object".to_string(),
                ));
            }
            output_mix_object
        };
        let output_mix = SlObject(output_mix_object);
        unsafe {
            realize_object(output_mix.0, "outputMix.Realize")?;
        }

        let mut locator = SLDataLocator_AndroidSimpleBufferQueue {
            locator_type: SL_DATALOCATOR_ANDROIDSIMPLEBUFFERQUEUE,
            num_buffers: BUFFER_COUNT as SLuint32,
        };
        let mut data_format_ex = SLAndroidDataFormat_PCM_EX {
            format_type: SL_ANDROID_DATAFORMAT_PCM_EX,
            num_channels: 2,
            sample_rate: sample_rate_hz,
            bits_per_sample: pcm_format.bits_per_sample(),
            container_size: pcm_format.bits_per_sample(),
            channel_mask: SL_SPEAKER_FRONT_LEFT | SL_SPEAKER_FRONT_RIGHT,
            endianness: SL_BYTEORDER_LITTLEENDIAN,
            representation: pcm_format.representation(),
        };
        let mut data_format_legacy = SLDataFormat_PCM {
            format_type: SL_DATAFORMAT_PCM,
            num_channels: 2,
            // The classic structure expresses the sample rate in milliHertz.
            samples_per_sec: sample_rate_hz.saturating_mul(1000),
            bits_per_sample: 16,
            container_size: 16,
            channel_mask: SL_SPEAKER_FRONT_LEFT | SL_SPEAKER_FRONT_RIGHT,
            endianness: SL_BYTEORDER_LITTLEENDIAN,
        };
        let source = SLDataSource {
            p_locator: (&mut locator as *mut SLDataLocator_AndroidSimpleBufferQueue)
                .cast::<c_void>(),
            p_format: match pcm_format {
                PcmFormat::Int16Legacy => {
                    (&mut data_format_legacy as *mut SLDataFormat_PCM).cast::<c_void>()
                }
                PcmFormat::Float32 | PcmFormat::Int16 => {
                    (&mut data_format_ex as *mut SLAndroidDataFormat_PCM_EX).cast::<c_void>()
                }
            },
        };
        let mut output_locator = SLDataLocator_OutputMix {
            locator_type: SL_DATALOCATOR_OUTPUTMIX,
            output_mix: output_mix.0,
        };
        let sink = SLDataSink {
            p_locator: (&mut output_locator as *mut SLDataLocator_OutputMix).cast::<c_void>(),
            p_format: std::ptr::null(),
        };

        let player_object = unsafe {
            let interface_ids: [SLInterfaceID; 2] =
                [SL_IID_ANDROIDSIMPLEBUFFERQUEUE, SL_IID_PLAY];
            let interface_required: [SLboolean; 2] = [SL_BOOLEAN_TRUE, SL_BOOLEAN_TRUE];
            let mut player_object: SLObjectItf = null_mut();
            let rc = ((*(*engine_itf)).create_audio_player)(
                engine_itf,
                &mut player_object,
                &source as *const SLDataSource as *mut SLDataSource,
                &sink as *const SLDataSink as *mut SLDataSink,
                2,
                interface_ids.as_ptr(),
                interface_required.as_ptr(),
            );
            if rc != SL_RESULT_SUCCESS {
                return Err(sl_error("engine.CreateAudioPlayer", rc));
            }
            if player_object.is_null() {
                return Err(AudioSinkError::BackendFailure(
                    "engine.CreateAudioPlayer returned a null object".to_string(),
                ));
            }
            player_object
        };
        let player = SlObject(player_object);

        unsafe {
            realize_object(player.0, "player.Realize")?;
            debug_log("opensl step: player realized");
        }

        let mut play_itf: SLPlayItf = null_mut();
        unsafe {
            let rc = get_interface(
                player.0,
                SL_IID_PLAY,
                (&mut play_itf as *mut SLPlayItf).cast::<c_void>(),
            );
            if rc != SL_RESULT_SUCCESS {
                return Err(sl_error("player.GetInterface(SL_IID_PLAY)", rc));
            }
        }

        let mut buffer_queue: SLAndroidSimpleBufferQueueItf = null_mut();
        unsafe {
            let rc = get_interface(
                player.0,
                SL_IID_ANDROIDSIMPLEBUFFERQUEUE,
                (&mut buffer_queue as *mut SLAndroidSimpleBufferQueueItf).cast::<c_void>(),
            );
            if rc != SL_RESULT_SUCCESS {
                return Err(sl_error(
                    "player.GetInterface(SL_IID_ANDROIDSIMPLEBUFFERQUEUE)",
                    rc,
                ));
            }
        }

        debug_log(&format!(
            "opensl step: player ready format={pcm_format:?} sr={sample_rate_hz}"
        ));
        Ok(PlayerParts {
            play: play_itf,
            buffer_queue,
            player,
            output_mix,
            engine,
            sample_rate_hz,
        })
    }

    fn attach(
        parts: PlayerParts,
        pcm_format: PcmFormat,
        consumer: RealtimeConsumer,
    ) -> Result<Self, AudioSinkError> {
        let PlayerParts {
            play,
            buffer_queue,
            player,
            output_mix,
            engine,
            sample_rate_hz,
        } = parts;
        let mut state = Box::new(OpenSlEsState {
            consumer,
            format: pcm_format,
            buffers: [[0.0_f32; FRAMES_PER_BUFFER * 2]; BUFFER_COUNT],
            int16_buffers: [[0_i16; FRAMES_PER_BUFFER * 2]; BUFFER_COUNT],
            next: 0,
        });
        unsafe {
            let rc = ((*(*buffer_queue)).register_callback)(
                buffer_queue,
                on_buffer_complete,
                (&mut *state as *mut OpenSlEsState).cast::<c_void>(),
            );
            if rc != SL_RESULT_SUCCESS {
                return Err(sl_error("bufferQueue.RegisterCallback", rc));
            }
            // Prefill both buffers so playback starts with no initial underrun.
            for index in 0..BUFFER_COUNT {
                state
                    .consumer
                    .fill_stereo_output(&mut state.buffers[index]);
                let rc = enqueue_state_buffer(buffer_queue, &mut state, index);
                if rc != SL_RESULT_SUCCESS {
                    return Err(sl_error("bufferQueue.Enqueue", rc));
                }
            }
        }
        let state_ptr = Box::into_raw(state);
        debug_log("opensl step: buffers prefilled + callback registered");
        Ok(Self {
            play,
            state: state_ptr,
            player,
            output_mix,
            engine,
            actual_sample_rate_hz: sample_rate_hz,
        })
    }

    fn set_play_state(&mut self, state: SLuint32) -> Result<(), AudioSinkError> {
        let rc = unsafe { ((*(*self.play)).set_play_state)(self.play, state) };
        if rc == SL_RESULT_SUCCESS {
            Ok(())
        } else {
            Err(sl_error("play.SetPlayState", rc))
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

    fn start(&mut self) -> Result<(), AudioSinkError> {
        self.set_play_state(SL_PLAYSTATE_PLAYING)
    }

    fn pause(&mut self) -> Result<(), AudioSinkError> {
        self.set_play_state(SL_PLAYSTATE_PAUSED)
    }

    fn stop(&mut self) -> Result<(), AudioSinkError> {
        self.set_play_state(SL_PLAYSTATE_STOPPED)
    }
}

impl Drop for OpenSlEsOutputStream {
    fn drop(&mut self) {
        unsafe {
            if !self.play.is_null() {
                let _ = ((*(*self.play)).set_play_state)(self.play, SL_PLAYSTATE_STOPPED);
            }
            // Destroying the player object drains the buffer queue and stops the callback
            // before the shared state is released.
            let player = std::mem::replace(&mut self.player, SlObject(null_mut()));
            drop(player);
            if !self.state.is_null() {
                drop(Box::from_raw(self.state));
                self.state = null_mut();
            }
            let _ = self.output_mix;
            let _ = self.engine;
        }
    }
}
