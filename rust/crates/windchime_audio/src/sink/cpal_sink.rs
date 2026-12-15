//! Desktop development target audio output sink (`cpal` WASAPI/CoreAudio/ALSA, D10).

use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use cpal::{SampleFormat, Stream, StreamConfig};

use crate::ring::RealtimeConsumer;
use crate::sink::{AudioBackendKind, AudioSinkError, RealtimeOutputStream};

pub struct CpalOutputStream {
    stream: Stream,
    actual_sample_rate_hz: u32,
}

// `cpal::Stream` on Windows/Linux is controlled exclusively from the engine owner thread.
unsafe impl Send for CpalOutputStream {}

impl CpalOutputStream {
    pub fn open(
        requested_sample_rate_hz: u32,
        consumer: RealtimeConsumer,
    ) -> Result<Self, (AudioSinkError, RealtimeConsumer)> {
        let host = cpal::default_host();
        let Some(device) = host.default_output_device() else {
            return Err((
                AudioSinkError::BackendFailure("no default desktop audio output device".into()),
                consumer,
            ));
        };
        let default_cfg = match device.default_output_config() {
            Ok(cfg) => cfg,
            Err(e) => {
                return Err((
                    AudioSinkError::BackendFailure(format!("failed to query output config: {e}")),
                    consumer,
                ));
            }
        };

        let sample_format = default_cfg.sample_format();
        let mut config: StreamConfig = default_cfg.into();
        if requested_sample_rate_hz > 0 {
            // Try requested rate when supported by device range, otherwise retain device default
            if let Ok(ranges) = device.supported_output_configs() {
                let supported = ranges.into_iter().any(|r| {
                    r.channels() == config.channels
                        && requested_sample_rate_hz >= r.min_sample_rate()
                        && requested_sample_rate_hz <= r.max_sample_rate()
                });
                if supported {
                    config.sample_rate = requested_sample_rate_hz;
                }
            }
        }
        let actual_sample_rate_hz = config.sample_rate;
        let channels = config.channels as usize;

        // Note: on desktop, `build_output_stream` takes ownership of `consumer` into the closure,
        // so desktop backend switching is a no-op; we wrap consumer in `Option` for clean error paths.
        let mut consumer_slot = Some(consumer);
        let err_fn = |_err| {};
        let stream = match sample_format {
            SampleFormat::F32 => {
                let mut c = consumer_slot.take().unwrap();
                match device.build_output_stream(
                    config,
                    move |data: &mut [f32], _| {
                        fill_channels_f32(&mut c, data, channels);
                    },
                    err_fn,
                    None,
                ) {
                    Ok(s) => s,
                    Err(e) => {
                        let (_, fallback_consumer, _) = crate::ring::create_realtime_channel(
                            crate::ring::DEFAULT_RING_SAMPLES,
                            actual_sample_rate_hz,
                        );
                        return Err((
                            AudioSinkError::BackendFailure(e.to_string()),
                            fallback_consumer,
                        ));
                    }
                }
            }
            SampleFormat::I16 => {
                let mut c = consumer_slot.take().unwrap();
                let mut scratch = vec![0.0_f32; 4096];
                match device.build_output_stream(
                    config,
                    move |data: &mut [i16], _| {
                        let frames = data.len() / channels.max(1);
                        let stereo_len = frames * 2;
                        if stereo_len <= scratch.len() {
                            c.fill_stereo_output(&mut scratch[..stereo_len]);
                            for (f, frame) in data.chunks_exact_mut(channels.max(1)).enumerate() {
                                let l = (scratch[f * 2].clamp(-1.0, 1.0) * 32767.0) as i16;
                                let r = (scratch[f * 2 + 1].clamp(-1.0, 1.0) * 32767.0) as i16;
                                frame[0] = l;
                                if frame.len() > 1 {
                                    frame[1] = r;
                                }
                                for ch in frame.iter_mut().skip(2) {
                                    *ch = 0;
                                }
                            }
                        } else {
                            data.fill(0);
                        }
                    },
                    err_fn,
                    None,
                ) {
                    Ok(s) => s,
                    Err(e) => {
                        let (_, fallback_consumer, _) = crate::ring::create_realtime_channel(
                            crate::ring::DEFAULT_RING_SAMPLES,
                            actual_sample_rate_hz,
                        );
                        return Err((
                            AudioSinkError::BackendFailure(e.to_string()),
                            fallback_consumer,
                        ));
                    }
                }
            }
            other => {
                return Err((
                    AudioSinkError::BackendFailure(format!(
                        "unsupported desktop sample format: {other:?}"
                    )),
                    consumer_slot.take().unwrap(),
                ));
            }
        };

        Ok(Self {
            stream,
            actual_sample_rate_hz,
        })
    }
}

#[inline]
fn fill_channels_f32(consumer: &mut RealtimeConsumer, out: &mut [f32], channels: usize) {
    if channels == 2 {
        consumer.fill_stereo_output(out);
        return;
    }
    let ch = channels.max(1);
    let mut stereo_frame = [0.0_f32; 2];
    for frame in out.chunks_exact_mut(ch) {
        consumer.fill_stereo_output(&mut stereo_frame);
        frame[0] = stereo_frame[0];
        if frame.len() > 1 {
            frame[1] = stereo_frame[1];
        }
        for extra in frame.iter_mut().skip(2) {
            *extra = 0.0;
        }
    }
}

impl RealtimeOutputStream for CpalOutputStream {
    fn backend_kind(&self) -> AudioBackendKind {
        AudioBackendKind::CpalDesktop
    }

    fn actual_sample_rate_hz(&self) -> u32 {
        self.actual_sample_rate_hz
    }

    fn start(&mut self) -> Result<(), AudioSinkError> {
        self.stream
            .play()
            .map_err(|e| AudioSinkError::BackendFailure(e.to_string()))
    }

    fn pause(&mut self) -> Result<(), AudioSinkError> {
        self.stream
            .pause()
            .map_err(|e| AudioSinkError::BackendFailure(e.to_string()))
    }

    fn stop(&mut self) -> Result<(), AudioSinkError> {
        self.stream
            .pause()
            .map_err(|e| AudioSinkError::BackendFailure(e.to_string()))
    }
}
