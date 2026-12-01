//! Optional Opus playback for the released host's 20 ms audio datagrams.

use std::{
    sync::{Arc, atomic::{AtomicBool, Ordering}, mpsc},
    time::{Duration, Instant},
};

use bytes::Bytes;
use rc_stream::wire::{T_AUDIO, T_AUDIO_RED};
use rusty_opus::OpusDecoder;
use tokio::sync::watch;

use crate::session::Callback;

const RATE: u32 = 48_000;
const FRAME_SAMPLES: usize = 960;

/// All slices borrow the datagram. RED stores the primary first, then up to two older copies.
fn frames(d: &[u8]) -> Option<(u8, u16, Vec<&[u8]>)> {
    let (&tag, rest) = d.split_first()?;
    let (&[hi, lo, channels], body) = rest.split_first_chunk::<3>()?;
    if !(1..=2).contains(&channels) {
        return None;
    }
    let seq = u16::from_be_bytes([hi, lo]);
    match tag {
        T_AUDIO if !body.is_empty() => Some((channels, seq, vec![body])),
        T_AUDIO_RED => {
            let (&count, mut rest) = body.split_first()?;
            if !(1..=3).contains(&count) {
                return None;
            }
            let mut copies = Vec::with_capacity(count.into());
            for _ in 0..count {
                let (len, data) = rest.split_first_chunk::<2>()?;
                let (packet, tail) = data.split_at_checked(u16::from_be_bytes(*len).into())?;
                if packet.is_empty() {
                    return None;
                }
                copies.push(packet);
                rest = tail;
            }
            rest.is_empty().then_some((channels, seq, copies))
        }
        _ => None,
    }
}

struct Worker {
    tx: mpsc::SyncSender<(Instant, Bytes)>,
    running: Arc<AtomicBool>,
}

impl Drop for Worker {
    fn drop(&mut self) {
        self.running.store(false, Ordering::Release);
    }
}

pub(crate) struct AudioReceiver {
    enabled: watch::Receiver<bool>,
    cb: Arc<dyn Callback>,
    worker: Option<Worker>,
}

impl AudioReceiver {
    pub(crate) fn new(enabled: watch::Receiver<bool>, cb: Arc<dyn Callback>) -> Self {
        Self { enabled, cb, worker: None }
    }

    pub(crate) fn push(&mut self, datagram: Bytes) {
        let enabled = self.enabled.borrow_and_update();
        if enabled.has_changed() {
            self.worker = None;
        }
        if !*enabled {
            return;
        }
        drop(enabled);
        if self.worker.is_none() {
            // Four packets bound the backlog to about 80 ms. A stalled platform callback
            // must never stall video, input, or QUIC acknowledgements.
            let (tx, rx) = mpsc::sync_channel(4);
            let running = Arc::new(AtomicBool::new(true));
            let active = running.clone();
            let enabled = self.enabled.clone();
            let cb = self.cb.clone();
            let result = std::thread::Builder::new().name("rc-audio-cb".into()).spawn(move || {
                play(
                    rx,
                    || active.load(Ordering::Acquire) && matches!(enabled.has_changed(), Ok(false)),
                    |ch, pcm| cb.on_audio_pcm(RATE, ch, pcm),
                );
            });
            if let Err(err) = result {
                tracing::warn!("Cannot start audio delivery: {err}");
                return;
            }
            self.worker = Some(Worker { tx, running });
        }
        if let Some(worker) = &self.worker
            && let Err(mpsc::TrySendError::Disconnected(_)) = worker.tx.try_send((Instant::now(), datagram))
        {
            self.worker = None;
        }
    }
}

fn play(
    incoming: impl IntoIterator<Item = (Instant, Bytes)>,
    active: impl Fn() -> bool,
    mut deliver: impl FnMut(u8, &[i16]),
) {
    let mut decoder: Option<OpusDecoder> = None;
    let mut channels = 0;
    let mut last_seq: Option<u16> = None;
    let mut last_packet = Instant::now();
    let mut samples = [0.0f32; FRAME_SAMPLES * 2];
    let mut pcm = [0i16; FRAME_SAMPLES * 2];
    for (at, d) in incoming {
        if !active() {
            break;
        }
        if at.elapsed() > Duration::from_millis(100) {
            continue;
        }
        let Some((ch, seq, packets)) = frames(&d) else { continue };
        if channels != ch || at.duration_since(last_packet) > Duration::from_secs(1) {
            decoder = None;
            last_seq = None;
        }
        last_packet = at;
        channels = ch;
        if decoder.is_none() {
            decoder = OpusDecoder::new(RATE as i32, ch.into()).ok();
        }
        let Some(dec) = decoder.as_mut() else { continue };
        for (i, packet) in packets.into_iter().enumerate().rev() {
            let current = seq.wrapping_sub(i as u16);
            if last_seq.is_some_and(|prev| current.wrapping_sub(prev) as i16 <= 0) {
                continue;
            }
            let capacity = FRAME_SAMPLES * usize::from(ch);
            if let Ok(n) = dec.decode(packet, FRAME_SAMPLES, &mut samples[..capacity]) {
                let count = n * usize::from(ch);
                for (dst, src) in pcm[..count].iter_mut().zip(&samples) {
                    *dst = (src.clamp(-1.0, 1.0) * 32768.0).round() as i16;
                }
                if !active() {
                    return;
                }
                deliver(ch, &pcm[..count]);
                last_seq = Some(current);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn release_datagrams_include_whole_red_frames_or_are_rejected() {
        assert_eq!(frames(&[T_AUDIO, 1, 2, 1, 3]), Some((1, 258, vec![&[3][..]])));
        let red = [T_AUDIO_RED, 0, 0, 2, 2, 0, 2, 1, 2, 0, 1, 3];
        assert_eq!(frames(&red), Some((2, 0, vec![&[1, 2][..], &[3][..]])));
        assert!(frames(&red[..red.len() - 1]).is_none());
        assert!(frames(&[T_AUDIO, 0, 0, 2]).is_none());
    }

    #[test]
    fn opus_delivery_recovers_missing_copy_and_skips_duplicate_across_wrap() {
        for ch in [1u8, 2] {
            // Standard 20 ms Opus silence packet.
            let plain = [T_AUDIO, 0xff, 0xfe, ch, 0xf8, 0xff, 0xfe];
            let red = [T_AUDIO_RED, 0, 0, ch, 3, 0, 3, 0xf8, 0xff, 0xfe,
                0, 3, 0xf8, 0xff, 0xfe, 0, 3, 0xf8, 0xff, 0xfe];
            let incoming = [plain.as_slice(), red.as_slice()].into_iter()
                .map(|d| (Instant::now(), Bytes::copy_from_slice(d)));
            let mut delivered = Vec::new();
            play(incoming, || true, |channels, pcm| delivered.push((channels, pcm.len())));
            assert_eq!(delivered, vec![(ch, FRAME_SAMPLES * usize::from(ch)); 3]);
        }
    }
}
