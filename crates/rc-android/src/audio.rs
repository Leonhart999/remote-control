//! Audio reception, Opus + lossless PCM24 decoding, RED/jitter/PLC, volume scaling,
//! and dedicated PCM16 output worker for Android.

use std::{
    collections::BTreeMap,
    sync::{
        Arc,
        atomic::{AtomicBool, AtomicU8, AtomicU32, Ordering},
        mpsc::{Receiver, RecvTimeoutError, Sender, TryRecvError},
    },
    time::{Duration, Instant},
};

use anyhow::{Result, bail};
use bytes::Bytes;
use iroh::endpoint::RecvStream;
use rc_stream::wire::{T_AUDIO, T_AUDIO_RED};
use rusty_opus::OpusDecoder;

use crate::session::Callback;

pub const SAMPLE_RATE: u32 = 48_000;
/// 20 ms at 48 kHz.
pub const FRAME_SAMPLES: usize = 960;
pub const CODEC_OPUS: u8 = 0;
pub const CODEC_PCM24: u8 = 1;

/// Maximum lossless audio frame payload size accepted over the uni-stream (64 KB).
const MAX_LOSSLESS_FRAME: usize = 65_536;

/// Snaps a device sample rate to a clean standard PCM rate for lossless transport.
/// Preserves `0` ("unknown / no cap").
pub fn normalize_lossless_rate(rate_hz: u32) -> u32 {
    match rate_hz {
        0 => 0,
        44_100 | 48_000 | 88_200 | 96_000 | 176_400 | 192_000 => rate_hz,
        _ => SAMPLE_RATE,
    }
}

/// A single decoded Opus frame extracted from a `T_AUDIO` or `T_AUDIO_RED` datagram.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RedFrame {
    pub seq: u16,
    pub ch: u8,
    pub payload: Bytes,
    /// `false` for the primary (newest) frame in the datagram, `true` for historical copies.
    pub is_redundant: bool,
}

/// Decodes a `T_AUDIO` or `T_AUDIO_RED` datagram into frames ordered oldest-to-newest.
pub fn decode_audio_datagram(d: &Bytes) -> Option<Vec<RedFrame>> {
    let tag = *d.first()?;
    match tag {
        T_AUDIO => {
            if d.len() < 4 {
                return None;
            }
            let seq = u16::from_be_bytes([d[1], d[2]]);
            let ch = d[3].clamp(1, 2);
            Some(vec![RedFrame {
                seq,
                ch,
                payload: d.slice(4..),
                is_redundant: false,
            }])
        }
        T_AUDIO_RED => {
            if d.len() < 5 {
                return None;
            }
            let seq = u16::from_be_bytes([d[1], d[2]]);
            let ch = d[3].clamp(1, 2);
            let count = d[4];
            if count == 0 || count > 3 {
                return None;
            }

            let mut frames = Vec::with_capacity(count as usize);
            let mut cursor = 5usize;
            for i in 0..count as usize {
                if d.len() - cursor < 2 {
                    return None;
                }
                let len = u16::from_be_bytes([d[cursor], d[cursor + 1]]) as usize;
                cursor += 2;
                if len == 0 || d.len() - cursor < len {
                    return None;
                }
                frames.push(RedFrame {
                    seq: seq.wrapping_sub(i as u16),
                    ch,
                    payload: d.slice(cursor..cursor + len),
                    is_redundant: i > 0,
                });
                cursor += len;
            }

            if cursor != d.len() {
                return None;
            }

            frames.reverse();
            Some(frames)
        }
        _ => None,
    }
}

/// Decodes packed 24-bit signed little-endian PCM into interleaved `f32` samples.
pub fn decode_pcm24(bytes: &[u8], out: &mut Vec<f32>) {
    out.clear();
    out.reserve(bytes.len() / 3);
    for tri in bytes.chunks_exact(3) {
        let sign = if tri[2] & 0x80 != 0 { 0xFF } else { 0x00 };
        let q = i32::from_le_bytes([tri[0], tri[1], tri[2], sign]);
        out.push(q as f32 / 8_388_608.0);
    }
}

/// Maps UI volume percentage `0..=100` to linear amplitude using a quadratic
/// perceptual curve (`(v/100)^2`), giving fine control at low background levels.
pub fn volume_gain(pct: u8) -> f32 {
    if pct == 0 {
        0.0
    } else if pct >= 100 {
        1.0
    } else {
        let x = pct as f32 / 100.0;
        x * x
    }
}

/// Converts interleaved `f32` samples clamped to `[-1.0, 1.0]` into little-endian `i16` bytes.
pub fn pcm_f32_to_i16_le(samples: &[f32], out: &mut Vec<u8>) {
    out.clear();
    out.reserve(samples.len() * 2);
    for &s in samples {
        let q = (s.clamp(-1.0, 1.0) * 32767.0).round() as i16;
        out.extend_from_slice(&q.to_le_bytes());
    }
}

/// Incoming audio packet queued for the dedicated audio worker thread.
#[derive(Clone, Debug)]
pub enum AudioPacket {
    Opus {
        seq: u16,
        ch: u8,
        payload: Bytes,
        is_redundant: bool,
    },
    Pcm24 {
        seq: u16,
        ch: u8,
        rate: u32,
        payload: Bytes,
    },
}

/// Shared lock-free runtime audio controls observed by the worker thread.
pub struct AudioRuntime {
    pub enabled: AtomicBool,
    pub volume: AtomicU8,
    pub active_rate_hz: AtomicU32,
    pub away: AtomicBool,
    pub reset: AtomicBool,
}

impl AudioRuntime {
    pub fn new(enabled: bool, volume: u8) -> Self {
        Self {
            enabled: AtomicBool::new(enabled),
            volume: AtomicU8::new(volume.min(100)),
            active_rate_hz: AtomicU32::new(SAMPLE_RATE),
            away: AtomicBool::new(false),
            reset: AtomicBool::new(false),
        }
    }

    pub fn set_enabled(&self, enabled: bool) {
        self.enabled.store(enabled, Ordering::Relaxed);
    }

    pub fn is_enabled(&self) -> bool {
        self.enabled.load(Ordering::Relaxed)
    }

    pub fn set_volume(&self, volume: u8) {
        self.volume.store(volume.min(100), Ordering::Relaxed);
    }

    pub fn volume(&self) -> u8 {
        self.volume.load(Ordering::Relaxed)
    }

    pub fn set_active_rate_hz(&self, rate_hz: u32) -> bool {
        let rate = rate_hz.clamp(44_100, 192_000);
        self.active_rate_hz.swap(rate, Ordering::Relaxed) != rate
    }

    pub fn set_away(&self, away: bool) {
        self.away.store(away, Ordering::Relaxed);
    }

    pub fn is_away(&self) -> bool {
        self.away.load(Ordering::Relaxed)
    }

    pub fn request_reset(&self) {
        self.reset.store(true, Ordering::Release);
    }

    pub fn take_reset(&self) -> bool {
        self.reset.swap(false, Ordering::AcqRel)
    }
}

pub struct Decoder {
    dec: OpusDecoder,
    channels: u8,
}

impl Decoder {
    pub fn new(channels: u8) -> Result<Self> {
        let channels = channels.clamp(1, 2);
        let dec = OpusDecoder::new(SAMPLE_RATE as i32, channels as usize)?;
        Ok(Self { dec, channels })
    }

    pub fn channels(&self) -> u8 {
        self.channels
    }

    pub fn decode(&mut self, channels: u8, packet: &[u8], out: &mut [f32]) -> Result<usize> {
        let channels = channels.clamp(1, 2);
        if self.channels != channels {
            *self = Self::new(channels)?;
        }
        let need = FRAME_SAMPLES * channels as usize;
        if out.len() < need {
            bail!("pcm output buffer too small");
        }
        Ok(self.dec.decode(packet, FRAME_SAMPLES, &mut out[..need])?)
    }

    pub fn decode_plc(&mut self, out: &mut [f32]) -> Result<usize> {
        let need = FRAME_SAMPLES * self.channels as usize;
        if out.len() < need {
            bail!("pcm output buffer too small");
        }
        Ok(self.dec.decode(&[], FRAME_SAMPLES, &mut out[..need])?)
    }
}

/// Reads the lossless PCM24 frames of one `STREAM_AUDIO` uni stream (its kind
/// byte already read) and forwards them to `tx`.
pub async fn recv_lossless_stream(mut r: RecvStream, tx: Sender<AudioPacket>) {
    let mut len_buf = [0u8; 4];
    loop {
        if r.read_exact(&mut len_buf).await.is_err() {
            break;
        }
        let len = u32::from_be_bytes(len_buf) as usize;
        if !(8..=MAX_LOSSLESS_FRAME).contains(&len) {
            let _ = r.stop(0u32.into());
            break;
        }
        let mut body = vec![0u8; len];
        if r.read_exact(&mut body).await.is_err() {
            break;
        }
        if body[0] != CODEC_PCM24 {
            continue;
        }
        let seq = u16::from_be_bytes([body[1], body[2]]);
        let ch = body[3].clamp(1, 2);
        let raw_rate = u32::from_be_bytes([body[4], body[5], body[6], body[7]]);
        let rate = match normalize_lossless_rate(raw_rate) {
            0 => SAMPLE_RATE,
            r => r,
        };
        let payload = Bytes::from(body).slice(8..);
        if tx
            .send(AudioPacket::Pcm24 {
                seq,
                ch,
                rate,
                payload,
            })
            .is_err()
        {
            let _ = r.stop(0u32.into());
            break;
        }
    }
}

/// Lightweight adaptive jitter buffer controller for viewer audio playback.
struct JitterCtrl {
    target_ms: u32,
    last_bump: Option<Instant>,
    last_decay: Option<Instant>,
    gap_since: Option<Instant>,
}

impl JitterCtrl {
    const BASE_MS: u32 = 10;
    const MAX_MS: u32 = 45;
    const STEP_UP_MS: u32 = 10;
    const DECAY_STEP_MS: u32 = 5;
    const LOW_BUFFER_MS: u32 = 12;
    const PLAYOUT_HEADROOM_MS: u32 = 35;
    const STABLE_HOLD: Duration = Duration::from_secs(15);
    const DECAY_INTERVAL: Duration = Duration::from_secs(5);

    fn new() -> Self {
        Self {
            target_ms: Self::BASE_MS,
            last_bump: None,
            last_decay: None,
            gap_since: None,
        }
    }

    fn target_ms(&self) -> u32 {
        self.target_ms
    }

    fn playout_ceiling_ms(&self) -> u32 {
        self.target_ms() + Self::PLAYOUT_HEADROOM_MS
    }

    /// Playback starts with `target_ms` of margin: `target_ms` after the first
    /// packet, or as soon as enough packets are queued to cover it beyond the
    /// one playing (a burst).
    fn prime_params(&self, frame_ms: u32) -> (usize, Duration) {
        let frame_ms = frame_ms.max(1);
        let packets = self.target_ms.div_ceil(frame_ms) as usize + 1;
        let timeout = Duration::from_millis(self.target_ms as u64);
        (packets, timeout)
    }

    fn max_pending(&self, codec: u8) -> usize {
        let (base_max, frame_ms) = if codec == CODEC_PCM24 {
            (10usize, 10u32)
        } else {
            (5usize, 20u32)
        };
        let extra = self.target_ms.saturating_sub(Self::BASE_MS).div_ceil(frame_ms) as usize;
        base_max + extra
    }

    fn on_jitter_event(&mut self, now: Instant) {
        self.target_ms = (self.target_ms + Self::STEP_UP_MS).min(Self::MAX_MS);
        self.last_bump = Some(now);
        self.last_decay = None;
    }

    fn tick(&mut self, now: Instant) {
        let Some(bumped) = self.last_bump else {
            return;
        };
        // By the clock (a step when the hold ends, then one per interval), so a
        // worker that slept through a silence catches up when it wakes.
        let mut due = self
            .last_decay
            .map_or(bumped + Self::STABLE_HOLD, |prev| prev + Self::DECAY_INTERVAL);
        while self.target_ms > Self::BASE_MS && now >= due {
            self.target_ms = self
                .target_ms
                .saturating_sub(Self::DECAY_STEP_MS)
                .max(Self::BASE_MS);
            self.last_decay = Some(due);
            due += Self::DECAY_INTERVAL;
        }
    }

    fn should_wait_gap(&mut self, now: Instant, buffered_ms: u32) -> bool {
        if buffered_ms <= Self::LOW_BUFFER_MS {
            self.gap_since = None;
            return false;
        }
        let since = *self.gap_since.get_or_insert(now);
        if now.saturating_duration_since(since) < Duration::from_millis(self.target_ms as u64) {
            true
        } else {
            self.gap_since = None;
            false
        }
    }

    fn clear_gap(&mut self) {
        self.gap_since = None;
    }

    fn reset_stream(&mut self) {
        self.gap_since = None;
    }
}

struct PendingPkt {
    codec: u8,
    ch: u8,
    payload: Bytes,
}

fn drain_rx(rx: &Receiver<AudioPacket>) -> bool {
    loop {
        match rx.try_recv() {
            Ok(_) => {}
            Err(TryRecvError::Empty) => return true,
            Err(TryRecvError::Disconnected) => return false,
        }
    }
}

/// Applies smoothly ramped volume gain in-place (15 ms full-scale ramp) so volume
/// changes, resume, and format transitions never click or pop.
fn apply_gain_ramp(samples: &mut [f32], ch: usize, rate: u32, cur_gain: &mut f32, target_gain: f32) {
    if ch == 0 {
        return;
    }
    let gain_step = 1.0 / (rate as f32 * 0.015).max(1.0);
    for frame in samples.chunks_exact_mut(ch) {
        if (*cur_gain - target_gain).abs() <= gain_step {
            *cur_gain = target_gain;
        } else if *cur_gain < target_gain {
            *cur_gain += gain_step;
        } else {
            *cur_gain -= gain_step;
        }
        let g = *cur_gain;
        for s in frame {
            *s *= g;
        }
    }
}

/// Spawns the dedicated OS thread that consumes queued audio packets, decodes Opus / PCM24,
/// applies adaptive jitter buffering / PLC / volume scaling, and delivers PCM16 LE chunks
/// via `cb.on_audio_pcm`. It ends with `stop` or once every sender of `rx` is gone.
pub fn spawn_audio_worker(
    rx: Receiver<AudioPacket>,
    runtime: Arc<AudioRuntime>,
    stop: Arc<AtomicBool>,
    cb: Arc<dyn Callback>,
    on_rate_changed: Arc<dyn Fn(u32) + Send + Sync>,
) {
    let _ = std::thread::Builder::new()
        .name("rc-audio-worker".into())
        .spawn(move || {
            run_audio_worker(rx, runtime, stop, cb, on_rate_changed);
        });
}

fn run_audio_worker(
    rx: Receiver<AudioPacket>,
    runtime: Arc<AudioRuntime>,
    stop: Arc<AtomicBool>,
    cb: Arc<dyn Callback>,
    on_rate_changed: Arc<dyn Fn(u32) + Send + Sync>,
) {
    let Ok(mut decoder) = Decoder::new(2) else {
        tracing::warn!("failed to initialize Opus decoder");
        return;
    };

    let mut pending: BTreeMap<i64, PendingPkt> = BTreeMap::new();
    let mut decode_buf = vec![0.0f32; FRAME_SAMPLES * 2];
    let mut pcm24_f32: Vec<f32> = Vec::new();
    let mut pcm16_out: Vec<u8> = Vec::new();

    let mut last_rx: Option<(u16, i64)> = None;
    let mut expected_seq: Option<i64> = None;
    let mut last_rx_at: Option<Instant> = None;
    let mut active_rate: u32 = SAMPLE_RATE;
    let mut active_ch: u8 = 2;
    let mut cur_codec: u8 = CODEC_OPUS;
    let mut jitter = JitterCtrl::new();
    let mut primed = false;
    let mut first_pending_at: Option<Instant> = None;
    let mut underrun_armed = false;
    let mut playout_end: Option<Instant> = None;
    let mut cur_gain: f32 = 0.0;
    // A packet the wait at the end of the loop already took off the channel.
    let mut next_pkt: Option<AudioPacket> = None;

    let reset_state = |pending: &mut BTreeMap<i64, PendingPkt>,
                       last_rx: &mut Option<(u16, i64)>,
                       expected_seq: &mut Option<i64>,
                       last_rx_at: &mut Option<Instant>,
                       primed: &mut bool,
                       first_pending_at: &mut Option<Instant>,
                       underrun_armed: &mut bool,
                       playout_end: &mut Option<Instant>,
                       cur_gain: &mut f32,
                       jitter: &mut JitterCtrl| {
        pending.clear();
        *last_rx = None;
        *expected_seq = None;
        *last_rx_at = None;
        *primed = false;
        *first_pending_at = None;
        *underrun_armed = false;
        *playout_end = None;
        *cur_gain = 0.0;
        jitter.reset_stream();
    };

    while !stop.load(Ordering::Relaxed) {
        if runtime.take_reset() {
            reset_state(
                &mut pending,
                &mut last_rx,
                &mut expected_seq,
                &mut last_rx_at,
                &mut primed,
                &mut first_pending_at,
                &mut underrun_armed,
                &mut playout_end,
                &mut cur_gain,
                &mut jitter,
            );
        }

        let active = runtime.is_enabled() && !runtime.is_away();
        if !active {
            if !drain_rx(&rx) {
                break;
            }
            reset_state(
                &mut pending,
                &mut last_rx,
                &mut expected_seq,
                &mut last_rx_at,
                &mut primed,
                &mut first_pending_at,
                &mut underrun_armed,
                &mut playout_end,
                &mut cur_gain,
                &mut jitter,
            );
            // Nothing plays: sleep until the next packet (or the session's end);
            // a packet carried over from before is dropped with the rest.
            match rx.recv() {
                Ok(pkt) => next_pkt = Some(pkt),
                Err(_) => break,
            }
            continue;
        }

        // Drain all incoming packets into the sequence-ordered reorder map.
        loop {
            let got = match next_pkt.take() {
                Some(pkt) => Ok(pkt),
                None => rx.try_recv(),
            };
            match got {
                Ok(pkt) => {
                    let (pkt_codec, pkt_seq, pkt_ch, pkt_rate, pkt_payload, is_redundant) =
                        match pkt {
                            AudioPacket::Opus {
                                seq,
                                ch,
                                payload,
                                is_redundant,
                            } => (CODEC_OPUS, seq, ch.clamp(1, 2), SAMPLE_RATE, payload, is_redundant),
                            AudioPacket::Pcm24 {
                                seq,
                                ch,
                                rate,
                                payload,
                            } => (
                                CODEC_PCM24,
                                seq,
                                ch.clamp(1, 2),
                                match normalize_lossless_rate(rate) {
                                    0 => SAMPLE_RATE,
                                    r => r,
                                },
                                payload,
                                false,
                            ),
                        };

                    let now = Instant::now();
                    if pending.is_empty()
                        && last_rx_at.is_some_and(|t| t.elapsed() >= Duration::from_millis(250))
                    {
                        expected_seq = None;
                        last_rx = None;
                        primed = false;
                        first_pending_at = None;
                        underrun_armed = false;
                        playout_end = None;
                        cur_gain = 0.0;
                        jitter.reset_stream();
                    }
                    last_rx_at = Some(now);

                    // Drop stale in-flight packets from the previous codec so Opus <-> PCM24
                    // transitions never ping-pong and flush the playback queue.
                    if pkt_codec != cur_codec
                        && let Some((prev_u16, _)) = last_rx
                        && (pkt_seq.wrapping_sub(prev_u16) as i16) <= 0
                    {
                        continue;
                    }

                    // Format/codec change: reset stream state and ramp in smoothly.
                    if pkt_codec != cur_codec || pkt_rate != active_rate || pkt_ch != active_ch {
                        cur_codec = pkt_codec;
                        active_ch = pkt_ch;
                        if pkt_rate != active_rate {
                            active_rate = pkt_rate;
                            if runtime.set_active_rate_hz(active_rate) {
                                on_rate_changed(active_rate);
                            }
                        }
                        pending.clear();
                        last_rx = None;
                        expected_seq = None;
                        primed = false;
                        first_pending_at = Some(now);
                        underrun_armed = false;
                        playout_end = None;
                        cur_gain = 0.0;
                        jitter.reset_stream();
                    }

                    let u_seq = match last_rx {
                        None => {
                            last_rx = Some((pkt_seq, pkt_seq as i64));
                            pkt_seq as i64
                        }
                        Some((prev_u16, prev_u)) => {
                            let diff = pkt_seq.wrapping_sub(prev_u16) as i16 as i64;
                            let val = prev_u + diff;
                            if diff > 0 {
                                last_rx = Some((pkt_seq, val));
                            }
                            val
                        }
                    };

                    match expected_seq {
                        None => {
                            expected_seq = Some(u_seq);
                            primed = false;
                            first_pending_at = Some(now);
                            jitter.reset_stream();
                        }
                        Some(e) if (u_seq - e).abs() > 100 => {
                            pending.clear();
                            expected_seq = Some(u_seq);
                            primed = false;
                            first_pending_at = Some(now);
                            underrun_armed = false;
                            playout_end = None;
                            cur_gain = 0.0;
                            jitter.reset_stream();
                        }
                        _ => {}
                    }

                    if underrun_armed && !is_redundant {
                        jitter.on_jitter_event(now);
                        underrun_armed = false;
                    }

                    if let Some(e) = expected_seq {
                        if u_seq >= e {
                            pending.entry(u_seq).or_insert(PendingPkt {
                                codec: pkt_codec,
                                ch: pkt_ch,
                                payload: pkt_payload,
                            });
                            if !primed && first_pending_at.is_none() {
                                first_pending_at = Some(now);
                            }
                        } else if !is_redundant {
                            // Historical RED copies for already-played frames must NOT inflate JitterCtrl.
                            jitter.on_jitter_event(now);
                        }
                    }
                }
                Err(TryRecvError::Empty) => break,
                Err(TryRecvError::Disconnected) => return,
            }
        }

        let now = Instant::now();
        jitter.tick(now);

        let frame_ms = if cur_codec == CODEC_PCM24 { 10 } else { 20 };
        let (prime_packets, prime_timeout) = jitter.prime_params(frame_ms);
        let max_pending = jitter.max_pending(cur_codec);
        let playout_ceiling_ms = jitter.playout_ceiling_ms();

        if !primed
            && !pending.is_empty()
            && (pending.len() >= prime_packets
                || first_pending_at.is_some_and(|t| t.elapsed() >= prime_timeout))
        {
            primed = true;
        }

        if primed {
            while pending.len() > max_pending {
                if let Some((&k, _)) = pending.first_key_value() {
                    pending.remove(&k);
                    expected_seq = Some(k + 1);
                    jitter.clear_gap();
                }
            }

            let mut emitted_any = false;
            loop {
                if stop.load(Ordering::Relaxed) || !runtime.is_enabled() || runtime.is_away() {
                    break;
                }
                let now = Instant::now();
                let buffered_ms = playout_end
                    .map_or(0, |t| t.saturating_duration_since(now).as_millis() as u32);
                if buffered_ms >= playout_ceiling_ms {
                    break;
                }

                let Some(exp) = expected_seq else { break };
                let target_gain = volume_gain(runtime.volume());

                if let Some(pkt) = pending.remove(&exp) {
                    jitter.clear_gap();
                    let ch = pkt.ch as usize;
                    if pkt.codec == CODEC_PCM24 {
                        decode_pcm24(&pkt.payload, &mut pcm24_f32);
                        let n_frames = pcm24_f32.len() / ch;
                        if n_frames > 0 {
                            pcm24_f32.truncate(n_frames * ch);
                            apply_gain_ramp(&mut pcm24_f32, ch, active_rate, &mut cur_gain, target_gain);
                            pcm_f32_to_i16_le(&pcm24_f32, &mut pcm16_out);
                            cb.on_audio_pcm(active_rate as i32, pkt.ch as i32, &pcm16_out);
                            let dur = Duration::from_secs_f64(n_frames as f64 / active_rate as f64);
                            let base = playout_end.filter(|&t| t > now).unwrap_or(now);
                            playout_end = Some(base + dur);
                            emitted_any = true;
                        }
                    } else if let Ok(n_frames) = decoder.decode(pkt.ch, &pkt.payload, &mut decode_buf) {
                        let samples = &mut decode_buf[..n_frames * ch];
                        apply_gain_ramp(samples, ch, SAMPLE_RATE, &mut cur_gain, target_gain);
                        pcm_f32_to_i16_le(samples, &mut pcm16_out);
                        cb.on_audio_pcm(SAMPLE_RATE as i32, pkt.ch as i32, &pcm16_out);
                        let dur = Duration::from_secs_f64(n_frames as f64 / SAMPLE_RATE as f64);
                        let base = playout_end.filter(|&t| t > now).unwrap_or(now);
                        playout_end = Some(base + dur);
                        emitted_any = true;
                    }
                    expected_seq = Some(exp + 1);
                } else if let Some(&next_k) = pending.keys().next() {
                    let gap = next_k - exp;
                    if gap <= 0 {
                        pending.remove(&next_k);
                        continue;
                    }
                    if jitter.should_wait_gap(now, buffered_ms) {
                        break;
                    }
                    jitter.on_jitter_event(now);
                    if cur_codec == CODEC_OPUS && (1..=3).contains(&gap) {
                        if decoder.decode_plc(&mut decode_buf).is_ok() {
                            let dec_ch = decoder.channels();
                            let ch = dec_ch as usize;
                            let samples = &mut decode_buf[..FRAME_SAMPLES * ch];
                            apply_gain_ramp(samples, ch, SAMPLE_RATE, &mut cur_gain, target_gain);
                            pcm_f32_to_i16_le(samples, &mut pcm16_out);
                            cb.on_audio_pcm(SAMPLE_RATE as i32, dec_ch as i32, &pcm16_out);
                            let dur = Duration::from_secs_f64(FRAME_SAMPLES as f64 / SAMPLE_RATE as f64);
                            let base = playout_end.filter(|&t| t > now).unwrap_or(now);
                            playout_end = Some(base + dur);
                            emitted_any = true;
                        }
                        expected_seq = Some(exp + 1);
                    } else {
                        expected_seq = Some(next_k);
                    }
                } else {
                    break;
                }
            }

            let now_after = Instant::now();
            let playout_empty = playout_end.is_none_or(|t| t <= now_after);
            if pending.is_empty() {
                if last_rx_at.is_some_and(|t| t.elapsed() >= Duration::from_millis(250)) {
                    expected_seq = None;
                    last_rx = None;
                    primed = false;
                    first_pending_at = None;
                    underrun_armed = false;
                    playout_end = None;
                    cur_gain = 0.0;
                    jitter.reset_stream();
                } else if playout_empty
                    && last_rx_at.is_none_or(|t| t.elapsed() >= Duration::from_millis(120))
                {
                    primed = false;
                    first_pending_at = None;
                    underrun_armed = false;
                    playout_end = None;
                    jitter.reset_stream();
                } else if !emitted_any && playout_empty {
                    underrun_armed = true;
                }
            }
        }

        // Sleep until the next packet or the next thing to do: room under the
        // playout ceiling, the stream-pause checks above, or a 4 ms re-check while
        // priming or waiting out a gap. Once the stream went quiet only a packet wakes it.
        let now = Instant::now();
        let ceiling = Duration::from_millis(playout_ceiling_ms as u64);
        let wake_at = if !pending.is_empty() {
            match playout_end {
                Some(end) if primed && end > now + ceiling => Some(end - ceiling),
                _ => Some(now + Duration::from_millis(4)),
            }
        } else if primed {
            [
                playout_end,
                last_rx_at.map(|t| t + Duration::from_millis(120)),
                last_rx_at.map(|t| t + Duration::from_millis(250)),
            ]
            .into_iter()
            .flatten()
            .filter(|&t| t > now)
            .min()
        } else {
            None
        };
        let got = match wake_at {
            Some(t) => rx.recv_timeout(t - now),
            None => rx.recv().map_err(|_| RecvTimeoutError::Disconnected),
        };
        match got {
            Ok(pkt) => next_pkt = Some(pkt),
            Err(RecvTimeoutError::Timeout) => {}
            Err(RecvTimeoutError::Disconnected) => return,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rusty_opus::{Application, Bandwidth, OpusEncoder, SignalType};

    fn encode_pcm24_test(pcm: &[f32]) -> Vec<u8> {
        let mut out = Vec::with_capacity(pcm.len() * 3);
        for &s in pcm {
            let q = (s.clamp(-1.0, 1.0) * 8_388_607.0).round() as i32;
            let b = q.to_le_bytes();
            out.extend_from_slice(&b[..3]);
        }
        out
    }

    #[test]
    fn normalize_lossless_rate_accepts_standard_and_zero() {
        assert_eq!(normalize_lossless_rate(0), 0);
        for r in [44_100, 48_000, 88_200, 96_000, 176_400, 192_000] {
            assert_eq!(normalize_lossless_rate(r), r);
        }
        assert_eq!(normalize_lossless_rate(32_000), SAMPLE_RATE);
        assert_eq!(normalize_lossless_rate(64_000), SAMPLE_RATE);
        assert_eq!(normalize_lossless_rate(384_000), SAMPLE_RATE);
    }

    #[test]
    fn decode_audio_datagram_plain_red_wraparound_and_malformed() {
        // Plain T_AUDIO
        let plain = Bytes::from_static(&[T_AUDIO, 0x00, 0x0B, 2, b'd', b'e', b'f']);
        assert_eq!(
            decode_audio_datagram(&plain),
            Some(vec![RedFrame {
                seq: 11,
                ch: 2,
                payload: Bytes::from_static(b"def"),
                is_redundant: false,
            }])
        );

        // T_AUDIO_RED with seq=0, count=3 -> oldest-to-newest [u16::MAX - 1, u16::MAX, 0]
        let mut red = Vec::new();
        red.push(T_AUDIO_RED);
        red.extend_from_slice(&0u16.to_be_bytes());
        red.push(2);
        red.push(3);
        // Primary (seq 0)
        red.extend_from_slice(&2u16.to_be_bytes());
        red.extend_from_slice(b"f2");
        // History 1 (seq MAX)
        red.extend_from_slice(&2u16.to_be_bytes());
        red.extend_from_slice(b"f1");
        // History 2 (seq MAX - 1)
        red.extend_from_slice(&2u16.to_be_bytes());
        red.extend_from_slice(b"f0");

        let frames = decode_audio_datagram(&Bytes::from(red)).unwrap();
        assert_eq!(
            frames,
            vec![
                RedFrame {
                    seq: u16::MAX - 1,
                    ch: 2,
                    payload: Bytes::from_static(b"f0"),
                    is_redundant: true,
                },
                RedFrame {
                    seq: u16::MAX,
                    ch: 2,
                    payload: Bytes::from_static(b"f1"),
                    is_redundant: true,
                },
                RedFrame {
                    seq: 0,
                    ch: 2,
                    payload: Bytes::from_static(b"f2"),
                    is_redundant: false,
                },
            ]
        );

        // Malformed cases
        assert!(decode_audio_datagram(&Bytes::new()).is_none());
        assert!(decode_audio_datagram(&Bytes::from_static(&[0x00, 0, 1, 2])).is_none());
        assert!(decode_audio_datagram(&Bytes::from_static(&[T_AUDIO, 0, 1])).is_none());
        assert!(decode_audio_datagram(&Bytes::from_static(&[T_AUDIO_RED, 0, 1, 2, 0])).is_none());
        assert!(
            decode_audio_datagram(&Bytes::from_static(&[T_AUDIO_RED, 0, 1, 2, 1, 0, 0])).is_none()
        );
        assert!(
            decode_audio_datagram(&Bytes::from_static(&[T_AUDIO_RED, 0, 1, 2, 1, 0, 1, 9, 99]))
                .is_none()
        );
    }

    #[test]
    fn decode_pcm24_round_trip_precision() {
        let src = [-1.0f32, -0.5, -0.0001, 0.0, 0.0001, 0.25, 0.75, 1.0];
        let encoded = encode_pcm24_test(&src);
        let mut decoded = Vec::new();
        decode_pcm24(&encoded, &mut decoded);
        assert_eq!(decoded.len(), src.len());
        for (&a, &b) in src.iter().zip(decoded.iter()) {
            assert!((a - b).abs() < 3e-7, "pcm24 mismatch: {a} vs {b}");
        }
    }

    #[test]
    fn volume_gain_is_quadratic_and_clamped() {
        assert_eq!(volume_gain(0), 0.0);
        assert_eq!(volume_gain(100), 1.0);
        assert_eq!(volume_gain(255), 1.0);
        assert!((volume_gain(50) - 0.25).abs() < 1e-6);
        assert!(volume_gain(20) > 0.0 && volume_gain(20) < volume_gain(50));
    }

    #[test]
    fn pcm_f32_to_i16_le_clamps_and_packs_le() {
        let mut out = Vec::new();
        pcm_f32_to_i16_le(&[-1.5, -1.0, 0.0, 0.5, 1.0, 2.0], &mut out);
        assert_eq!(out.len(), 12);
        let vals: Vec<i16> = out
            .chunks_exact(2)
            .map(|c| i16::from_le_bytes([c[0], c[1]]))
            .collect();
        assert_eq!(vals[0], -32767);
        assert_eq!(vals[1], -32767);
        assert_eq!(vals[2], 0);
        assert!((vals[3] - 16384).abs() <= 1);
        assert_eq!(vals[4], 32767);
        assert_eq!(vals[5], 32767);
    }

    #[test]
    fn opus_decoder_round_trip_and_plc() {
        for ch in [1u8, 2u8] {
            let mut enc = OpusEncoder::new(SAMPLE_RATE as i32, ch as usize, Application::Audio).unwrap();
            enc.bitrate_bps = if ch == 1 { 128_000 } else { 256_000 };
            enc.max_bandwidth = Bandwidth::Fullband;
            enc.signal_type = Some(SignalType::Music);

            let mut dec = Decoder::new(ch).unwrap();
            let mut pkt = [0u8; 1500];
            let mut out = vec![0.0f32; FRAME_SAMPLES * ch as usize];

            let mut pcm = Vec::with_capacity(FRAME_SAMPLES * ch as usize);
            for i in 0..FRAME_SAMPLES {
                let s = 0.5 * (2.0 * std::f32::consts::PI * 440.0 * i as f32 / SAMPLE_RATE as f32).sin();
                for c in 0..ch {
                    pcm.push(if c == 0 { s } else { -s });
                }
            }

            for _ in 0..3 {
                let n = enc.encode(&pcm, FRAME_SAMPLES, &mut pkt).unwrap();
                assert!(n > 2);
                let decoded = dec.decode(ch, &pkt[..n], &mut out).unwrap();
                assert_eq!(decoded, FRAME_SAMPLES);
            }
            let rms = (out.iter().map(|s| s * s).sum::<f32>() / out.len() as f32).sqrt();
            assert!(rms > 0.1, "ch={ch} decoded rms too low: {rms}");

            let plc = dec.decode_plc(&mut out).unwrap();
            assert_eq!(plc, FRAME_SAMPLES);

            let mut pcm16 = Vec::new();
            pcm_f32_to_i16_le(&out, &mut pcm16);
            assert_eq!(pcm16.len(), FRAME_SAMPLES * ch as usize * 2);
        }
    }

    #[test]
    fn jitter_ctrl_adapts_decays_and_waits_gaps() {
        let t0 = Instant::now();
        let mut jc = JitterCtrl::new();
        assert_eq!(jc.target_ms(), JitterCtrl::BASE_MS);
        assert_eq!(jc.prime_params(20), (2, Duration::from_millis(10)));
        assert_eq!(jc.max_pending(CODEC_OPUS), 5);
        assert_eq!(jc.max_pending(CODEC_PCM24), 10);

        jc.on_jitter_event(t0);
        assert_eq!(jc.target_ms(), 20);
        for _ in 0..5 {
            jc.on_jitter_event(t0);
        }
        assert_eq!(jc.target_ms(), JitterCtrl::MAX_MS);
        // Rounds up: 45 ms of 20 ms frames is 3 packets, not 2.
        assert_eq!(jc.prime_params(20), (4, Duration::from_millis(45)));

        // Decays after STABLE_HOLD (15s) by 5ms every 5s.
        jc.tick(t0 + Duration::from_secs(14));
        assert_eq!(jc.target_ms(), JitterCtrl::MAX_MS);
        jc.tick(t0 + Duration::from_secs(15));
        assert_eq!(jc.target_ms(), JitterCtrl::MAX_MS - 5);

        // Gap wait releases immediately on low buffer.
        assert!(jc.should_wait_gap(t0 + Duration::from_secs(16), 30));
        assert!(!jc.should_wait_gap(t0 + Duration::from_secs(16) + Duration::from_millis(2), 12));

        // A late tick catches up on every step it slept through (20, 25 and 30 s).
        jc.tick(t0 + Duration::from_secs(30));
        assert_eq!(jc.target_ms(), JitterCtrl::MAX_MS - 20);
    }

    #[test]
    fn audio_pref_serde_defaults_and_normalization() {
        use crate::store::AudioPref;
        use rc_proto::proto::HOST_VOL_UNCHANGED;

        let empty: AudioPref = serde_json::from_str("{}").unwrap();
        assert_eq!(
            empty,
            AudioPref {
                enabled: true,
                volume: 100,
                channels: 2,
                mute_host: false,
                lossless: false,
                host_volume: HOST_VOL_UNCHANGED,
            }
        );
        let empty_cfg = empty.normalized().to_cfg(48_000);
        assert_eq!(empty_cfg.host_volume, HOST_VOL_UNCHANGED);
        assert!(!empty_cfg.mute_host);

        let zero_vol: AudioPref =
            serde_json::from_str(r#"{"enabled":false,"volume":0,"channels":9,"mute_host":true,"lossless":true}"#)
                .unwrap();
        let norm = zero_vol.normalized();
        assert!(!norm.enabled);
        assert_eq!(norm.volume, 100);
        assert_eq!(norm.channels, 2);
        assert!(norm.mute_host);
        assert_eq!(norm.host_volume, 0);
        assert!(norm.lossless);

        let cfg = norm.to_cfg(96_000);
        assert!(!cfg.enabled);
        assert_eq!(cfg.channels, 2);
        assert!(cfg.mute_host);
        assert_eq!(cfg.host_volume, 0);
        assert!(cfg.lossless);
        assert_eq!(cfg.max_rate_hz, 96_000);

        let explicit: AudioPref =
            serde_json::from_str(r#"{"host_volume":40,"mute_host":true}"#).unwrap();
        let norm_explicit = explicit.normalized();
        assert_eq!(norm_explicit.host_volume, 40);
        assert!(!norm_explicit.mute_host);
        let cfg_explicit = norm_explicit.to_cfg(48_000);
        assert_eq!(cfg_explicit.host_volume, 40);
        assert!(!cfg_explicit.mute_host);
    }
}
