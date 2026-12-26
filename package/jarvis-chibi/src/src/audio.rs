// SPDX-License-Identifier: Apache-2.0 (br2-jarvis; see NOTICE)
//! WAV and PCM in and out (mono, -1..1 inside).

pub fn pcm16(x: &[f32]) -> Vec<u8> {
    x.iter().flat_map(|v| ((v.clamp(-1.0, 1.0) * 32767.0).round() as i16).to_le_bytes()).collect()
}

pub fn wav(x: &[f32], rate: u32) -> Vec<u8> {
    let pcm = pcm16(x);
    let mut b = Vec::with_capacity(44 + pcm.len());
    b.extend(b"RIFF");
    b.extend((36 + pcm.len() as u32).to_le_bytes());
    b.extend(b"WAVEfmt ");
    b.extend(16u32.to_le_bytes());
    b.extend(1u16.to_le_bytes());
    b.extend(1u16.to_le_bytes());
    b.extend(rate.to_le_bytes());
    b.extend((rate * 2).to_le_bytes());
    b.extend(2u16.to_le_bytes());
    b.extend(16u16.to_le_bytes());
    b.extend(b"data");
    b.extend((pcm.len() as u32).to_le_bytes());
    b.extend(pcm);
    b
}

/// A WAV file (PCM 8/16/24/32 bit or 32-bit float, any channels and rate), or raw 16-bit 16 kHz mono -> 16 kHz mono.
pub fn decode(d: &[u8]) -> Result<Vec<f32>, String> {
    let i16s = |b: &[u8]| b.chunks_exact(2).map(|c| i16::from_le_bytes([c[0], c[1]]) as f32 / 32768.0).collect::<Vec<f32>>();
    if d.len() < 12 || &d[..4] != b"RIFF" || &d[8..12] != b"WAVE" {
        for (magic, name) in [(&b"OggS"[..], "Ogg"), (b"fLaC", "FLAC"), (b"ID3", "MP3"), (b"\x1aE\xdf\xa3", "WebM")] {
            if d.starts_with(magic) {
                return Err(format!("{name} is not supported; send WAV"));
            }
        }
        return Ok(i16s(d));
    }
    let u16at = |b: &[u8], i: usize| u16::from_le_bytes([b[i], b[i + 1]]);
    let (mut tag, mut channels, mut rate, mut bits) = (0u16, 0usize, 0u32, 0u16);
    let mut data = None;
    let mut at = 12;
    while at + 8 <= d.len() {
        let size = u32::from_le_bytes(d[at + 4..at + 8].try_into().unwrap()) as usize;
        // A size past the end (a stream's 0xFFFFFFFF) means up to the end.
        let end = (at + 8).saturating_add(size).min(d.len());
        let b = &d[at + 8..end];
        match &d[at..at + 4] {
            b"fmt " if b.len() >= 16 => {
                tag = u16at(b, 0);
                channels = u16at(b, 2) as usize;
                rate = u32::from_le_bytes(b[4..8].try_into().unwrap());
                bits = u16at(b, 14);
                if tag == 0xFFFE && b.len() >= 26 {
                    tag = u16at(b, 24);
                }
            }
            b"data" => {
                data = Some(b);
                break;
            }
            _ => {}
        }
        at = end + (size & 1);
    }
    let data = data.ok_or("WAV without data")?;
    if channels == 0 || !(4000..=384_000).contains(&rate) {
        return Err(format!("unsupported WAV: {channels} channels, {rate} Hz"));
    }
    let x: Vec<f32> = match (tag, bits) {
        (1, 8) => data.iter().map(|&v| (v as f32 - 128.0) / 128.0).collect(),
        (1, 16) => i16s(data),
        (1, 24) => data.chunks_exact(3).map(|c| (i32::from_le_bytes([0, c[0], c[1], c[2]]) >> 8) as f32 / 8_388_608.0).collect(),
        (1, 32) => data.chunks_exact(4).map(|c| i32::from_le_bytes(c.try_into().unwrap()) as f32 / 2_147_483_648.0).collect(),
        (3, 32) => data.chunks_exact(4).map(|c| f32::from_le_bytes(c.try_into().unwrap())).map(|v| if v.is_finite() { v } else { 0.0 }).collect(),
        _ => return Err(format!("unsupported WAV: format {tag}, {bits} bit")),
    };
    let mono: Vec<f32> = if channels == 1 { x } else { x.chunks_exact(channels).map(|c| c.iter().sum::<f32>() / channels as f32).collect() };
    Ok(resample(mono, rate, 16000))
}

/// To a lower rate: the mean over each output sample's span (so that what is above the new band is damped);
/// to a higher one: linear interpolation.
fn resample(x: Vec<f32>, from: u32, to: u32) -> Vec<f32> {
    if from == to || x.is_empty() {
        return x;
    }
    let ratio = from as f64 / to as f64;
    let n = (x.len() as f64 / ratio) as usize;
    let last = x.len() - 1;
    (0..n)
        .map(|i| {
            let p = i as f64 * ratio;
            if ratio > 1.0 {
                let (a, b) = (p, p + ratio);
                let (mut sum, mut j) = (0.0, a as usize);
                while (j as f64) < b {
                    let w = (b.min(j as f64 + 1.0) - a.max(j as f64)).max(0.0);
                    sum += x[j.min(last)] as f64 * w;
                    j += 1;
                }
                (sum / ratio) as f32
            } else {
                let j = p as usize;
                let f = (p - j as f64) as f32;
                x[j.min(last)] + (x[(j + 1).min(last)] - x[j.min(last)]) * f
            }
        })
        .collect()
}

/// Pieces of at most `max` samples, cut in the quietest 100 ms of the last 40 % of each.
pub fn pieces(x: &[f32], max: usize) -> Vec<&[f32]> {
    let mut out = Vec::new();
    let mut rest = x;
    while rest.len() > max {
        let win = (max / 20).clamp(1, 1600);
        let from = max * 6 / 10;
        let cut = (from..=max - win)
            .step_by((win / 2).max(1))
            .min_by(|&a, &b| {
                let e = |i: usize| rest[i..i + win].iter().map(|v| v * v).sum::<f32>();
                e(a).total_cmp(&e(b))
            })
            .map_or(max, |i| i + win / 2);
        out.push(&rest[..cut]);
        rest = &rest[cut..];
    }
    out.push(rest);
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wav_round_trip() {
        let x: Vec<f32> = (0..1600).map(|i| (i as f32 * 0.05).sin() * 0.5).collect();
        let y = decode(&wav(&x, 16000)).unwrap();
        assert_eq!(x.len(), y.len());
        assert!(x.iter().zip(&y).all(|(a, b)| (a - b).abs() < 1e-4));
        assert_eq!(decode(&wav(&x, 48000)).unwrap().len(), 533);
        assert_eq!(decode(&wav(&x, 8000)).unwrap().len(), 3200);
    }

    #[test]
    fn odd_files() {
        assert!(decode(b"OggS....").is_err());
        assert_eq!(decode(b"").unwrap().len(), 0);
        assert!(decode(b"RIFF\0\0\0\0WAVE").is_err());
        let mut w = wav(&[0.5; 100], 16000);
        w[40..44].copy_from_slice(&u32::MAX.to_le_bytes());
        assert_eq!(decode(&w).unwrap().len(), 100);
        w.truncate(20);
        assert!(decode(&w).is_err());
    }

    #[test]
    fn cuts_at_silence() {
        let mut x = vec![0.5f32; 25000];
        x[8000..8400].fill(0.0);
        let p = pieces(&x, 10000);
        assert_eq!(p.iter().map(|p| p.len()).sum::<usize>(), 25000);
        assert!((8000..8400).contains(&p[0].len()));
        assert!(p.iter().all(|p| p.len() <= 10000));
        assert_eq!(pieces(&x, 25000).len(), 1);
    }
}
