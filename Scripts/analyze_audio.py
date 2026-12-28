#!/usr/bin/env python3
"""analyze_audio.py — reproducible offline audio QA for 手风琴 (Lid Accordion).

Dependencies: Python 3.8+ and numpy. matplotlib is only needed for --figure.
The WAV reader uses the standard library `wave` for PCM files and falls back to
ffmpeg/ffprobe for anything else (float WAV, extensible headers, ...).

Quick start
-----------
    python3 Scripts/analyze_audio.py                       # analyze preview/valse-du-lid.wav
    python3 Scripts/analyze_audio.py --figure              # + docs/audio-spectrum.png
    python3 Scripts/analyze_audio.py some.wav --no-demo    # any other WAV
    python3 Scripts/analyze_audio.py some_single_note.wav --f0 261.63 --no-demo
    python3 Scripts/analyze_audio.py --json /tmp/report.json

What it prints
--------------
  1. format / hash / peak / true-peak / RMS / crest / DC / non-finite samples
  2. clipping & near-clipping counts (0.999 / 0.98 / 0.95 / 0.90 / 0.85)
  3. per-bar RMS / peak / crest / R-L / spectral centroid (and score notes for the demo)
  4. short-term loudness dynamics (100 ms / 400 ms / 1 s RMS windows)
  5. attack, release/tail, leading/trailing silence, click & pop scan
  6. 9-band energy (<80 ... >10240 Hz), centroid, roll-offs, long-term spectrum
  7. stereo: L/R correlation, side/mid, per-band and per-half-bar R-L balance
  8. demo timeline checks (bellows open/close direction, melody vs chord tones)
  9. optional f0 / harmonics / beating (--f0)
 10. anomaly checks with PASS / WARN / FAIL and a short summary

The demo-aware checks (bar grid, score notes, direction halves, non-chord melody
tone checks) mirror Sources/AccordionCore/DemoScore.swift:
    126 BPM, 3/4, 12 bars, music = 17.142857 s, tail = 0.38 s;
    preview = music + 0.38 s + 1.1 s render margin = 18.622857 s.
They auto-enable for a file whose duration matches that preview length (or whose
name contains "valse-du-lid"); use --no-demo / --demo to override.
All thresholds are heuristics for this project's preview, not broadcast standards.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import subprocess
import sys
import wave
from pathlib import Path

import numpy as np

# --------------------------------------------------------------------------- #
# Project / demo constants (mirrors DemoScore.swift)
# --------------------------------------------------------------------------- #

REPO_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_WAV = REPO_ROOT / "preview" / "valse-du-lid.wav"
DEFAULT_FIGURE = REPO_ROOT / "docs" / "audio-spectrum.png"

DEMO_BPM = 126.0
DEMO_BEATS_PER_BAR = 3.0
DEMO_BARS = 12
DEMO_BEAT = 60.0 / DEMO_BPM
DEMO_BAR = DEMO_BEATS_PER_BAR * DEMO_BEAT
DEMO_MUSIC_END = DEMO_BARS * DEMO_BAR  # 17.142857 s
DEMO_TAIL = 0.38
DEMO_RENDER_MARGIN = 1.1  # accordion-probe --render-demo adds 1.1 s
DEMO_FILE_DURATION = DEMO_MUSIC_END + DEMO_TAIL + DEMO_RENDER_MARGIN  # 18.622857 s

# Chords are semitones relative to C4 (MIDI 60), one per bar (DemoScore.chords).
DEMO_CHORDS = [
    [0, 4, 7],    # C
    [0, 4, 7],    # C
    [0, 5, 9],    # F/C
    [0, 4, 7],    # C
    [2, 7, 11],   # G/D
    [2, 7, 11],   # G/D
    [0, 4, 7],    # C
    [0, 4, 7],    # C
    [0, 4, 9],    # Am/C
    [0, 5, 9],    # F/C
    [2, 7, 11],   # G/D
    [0, 4, 7],    # C
]

# Melody: (semitone relative to C4, start beat, duration in beats) per bar.
DEMO_MELODY = [
    [(16, 0.0, 1.0), (16, 1.0, 1.0), (14, 2.0, 1.0)],
    [(12, 0.0, 1.5), (16, 1.5, 0.5), (14, 2.0, 1.0)],
    [(12, 0.0, 1.0), (9, 1.0, 1.0), (12, 2.0, 1.0)],
    [(16, 0.0, 2.0), (12, 2.0, 1.0)],
    [(14, 0.0, 1.0), (14, 1.0, 1.0), (11, 2.0, 1.0)],
    [(14, 0.0, 1.5), (16, 1.5, 0.5), (14, 2.0, 1.0)],
    [(12, 0.0, 1.0), (16, 1.0, 1.0), (14, 2.0, 0.5), (12, 2.5, 0.5)],
    [(12, 0.0, 2.0)],
    [(9, 0.0, 1.0), (12, 1.0, 1.0), (16, 2.0, 1.0)],
    [(17, 0.0, 1.0), (16, 1.0, 1.0), (14, 2.0, 1.0)],
    [(12, 0.0, 1.0), (14, 1.0, 1.0), (11, 2.0, 1.0)],
    [(12, 0.0, 3.0)],
]

NOTE_NAMES = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
NOTE_FREQ = {
    "C5": 523.2511, "D5": 587.3295, "E5": 659.2551, "F5": 698.4565,
    "A4": 440.0, "B4": 493.8833,
}

# Non-chord melody tones that can be checked in the spectrum without interference
# from the sustained chord. (bar 1-based, tone, windows[(label, beat0, beat1, expected)])
SCORE_CHECKS = [
    (1, "D5", [("beat 1", 0.0, 1.0, False), ("beat 2", 1.0, 2.0, False), ("beat 3", 2.0, 3.0, True)]),
    (6, "E5", [("beat 1", 0.0, 1.0, False), ("beat 1.5-2", 1.5, 2.0, True), ("beat 3", 2.0, 3.0, False)]),
    (7, "D5", [("beat 1", 0.0, 1.0, False), ("beat 2", 1.0, 2.0, False), ("beat 3-3.5", 2.0, 2.5, True)]),
    (10, "E5", [("beat 1", 0.0, 1.0, False), ("beat 2", 1.0, 2.0, True), ("beat 3", 2.0, 3.0, False)]),
    (10, "D5", [("beat 1", 0.0, 1.0, False), ("beat 2", 1.0, 2.0, False), ("beat 3", 2.0, 3.0, True)]),
    (11, "C5", [("beat 1", 0.0, 1.0, True), ("beat 2", 1.0, 2.0, False), ("beat 3", 2.0, 3.0, False)]),
]

BAND_EDGES = [0.0, 80.0, 160.0, 320.0, 640.0, 1280.0, 2560.0, 5120.0, 10240.0]
BAND_LABELS = [
    "<80", "80-160", "160-320", "320-640", "640-1280",
    "1280-2560", "2560-5120", "5120-10240", ">10240",
]

# --------------------------------------------------------------------------- #
# Small helpers
# --------------------------------------------------------------------------- #


def db(value: float, floor: float = 1e-12) -> float:
    return 20.0 * math.log10(max(float(value), floor))


def pct(value: float, total: float) -> float:
    return 100.0 * value / total if total > 0 else 0.0


def fmt_bytes(n: int) -> str:
    return f"{n:,} B"


def note_name(semitone_rel_c4: int) -> str:
    midi = 60 + semitone_rel_c4
    return f"{NOTE_NAMES[midi % 12]}{midi // 12 - 1}"


def md5_file(path: Path) -> str:
    h = hashlib.md5()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


# --------------------------------------------------------------------------- #
# WAV loading: PCM via wave; anything else via ffmpeg (float WAV, extensible...)
# --------------------------------------------------------------------------- #


def _load_with_wave(path: Path):
    with wave.open(str(path), "rb") as w:
        channels = w.getnchannels()
        sampwidth = w.getsampwidth()
        sr = w.getframerate()
        frames = w.getnframes()
        comptype = w.getcomptype()
        raw = w.readframes(frames)
    if comptype != "NONE":
        raise ValueError(f"compressed WAV ({comptype}) not supported by wave")
    if sampwidth == 1:
        data = (np.frombuffer(raw, dtype=np.uint8).astype(np.float64) - 128.0) / 128.0
        bits = 8
    elif sampwidth == 2:
        data = np.frombuffer(raw, dtype="<i2").astype(np.float64) / 32768.0
        bits = 16
    elif sampwidth == 3:
        b = np.frombuffer(raw, dtype=np.uint8).reshape(-1, 3).astype(np.int32)
        v = b[:, 0] | (b[:, 1] << 8) | (b[:, 2] << 16)
        v = np.where(v >= 0x800000, v - 0x1000000, v)
        data = v.astype(np.float64) / 8388608.0
        bits = 24
    elif sampwidth == 4:
        data = np.frombuffer(raw, dtype="<i4").astype(np.float64) / 2147483648.0
        bits = 32
    else:
        raise ValueError(f"unsupported sample width {sampwidth}")
    x = data.reshape(-1, channels)
    fmt = {
        "codec": "PCM",
        "bits": bits,
        "sample_rate": sr,
        "channels": channels,
        "frames": int(x.shape[0]),
        "loader": "wave",
    }
    return x, sr, fmt


def _load_with_ffmpeg(path: Path):
    probe = subprocess.run(
        [
            "ffprobe", "-v", "error", "-select_streams", "a:0",
            "-show_entries", "stream=codec_name,sample_rate,channels,bits_per_sample",
            "-of", "json", str(path),
        ],
        capture_output=True, text=True, check=True,
    )
    info = json.loads(probe.stdout)["streams"][0]
    sr = int(info["sample_rate"])
    channels = int(info["channels"])
    raw = subprocess.run(
        ["ffmpeg", "-v", "error", "-i", str(path), "-f", "f32le", "-acodec", "pcm_f32le", "-"],
        capture_output=True, check=True,
    ).stdout
    data = np.frombuffer(raw, dtype="<f4").astype(np.float64)
    if channels > 1:
        data = data[: len(data) - (len(data) % channels)]
    x = data.reshape(-1, channels)
    fmt = {
        "codec": str(info.get("codec_name", "unknown")),
        "bits": int(info.get("bits_per_sample") or 32),
        "sample_rate": sr,
        "channels": channels,
        "frames": int(x.shape[0]),
        "loader": "ffmpeg",
    }
    return x, sr, fmt


def load_wav(path: Path):
    try:
        return _load_with_wave(path)
    except Exception as first_error:  # noqa: BLE001 - try ffmpeg fallback
        try:
            return _load_with_ffmpeg(path)
        except Exception as second_error:  # noqa: BLE001
            raise RuntimeError(
                f"无法读取 {path}: wave 失败 ({first_error}); ffmpeg 失败 ({second_error})"
            ) from second_error


# --------------------------------------------------------------------------- #
# Signal analysis primitives (numpy only)
# --------------------------------------------------------------------------- #


def rms(x: np.ndarray) -> float:
    return float(np.sqrt(np.mean(np.square(x)))) if x.size else 0.0


def rms_windows(x: np.ndarray, sr: int, win_s: float, hop_s: float, start_s: float = 0.0, end_s: float | None = None):
    """Return (window-center seconds, RMS dBFS) for a mono or stereo signal."""
    n = len(x)
    if end_s is None:
        end_s = n / sr
    i0 = max(0, int(round(start_s * sr)))
    i1 = min(n, int(round(end_s * sr)))
    win = max(1, int(round(win_s * sr)))
    hop = max(1, int(round(hop_s * sr)))
    if i1 - i0 < win:
        return np.array([]), np.array([])
    starts = np.arange(i0, i1 - win + 1, hop)
    centers = (starts + win / 2.0) / sr
    vals = np.array([rms(x[s:s + win]) for s in starts])
    return centers, 20.0 * np.log10(np.maximum(vals, 1e-12))


def welch_psd(mono: np.ndarray, sr: int, nperseg: int = 16384):
    """One-sided Welch PSD (Hann, 50 % overlap) using only numpy."""
    n = len(mono)
    nperseg = int(min(nperseg, n))
    if nperseg < 32:
        return np.array([0.0]), np.array([float(np.mean(mono ** 2)) if n else 0.0])
    step = max(1, nperseg // 2)
    win = np.hanning(nperseg)
    wsum = float(np.sum(win ** 2))
    acc = np.zeros(nperseg // 2 + 1)
    count = 0
    for s in range(0, n - nperseg + 1, step):
        seg = mono[s:s + nperseg]
        seg = seg - seg.mean()
        spec = np.fft.rfft(seg * win)
        acc += spec.real ** 2 + spec.imag ** 2
        count += 1
    if count == 0:
        return np.array([0.0]), np.array([0.0])
    psd = acc / (count * sr * wsum)
    freq = np.fft.rfftfreq(nperseg, 1.0 / sr)
    return freq, psd


def band_table(freq: np.ndarray, psd: np.ndarray, sr: int):
    """Integrate PSD into the 9 project bands. Returns list of dicts."""
    df = float(freq[1] - freq[0]) if len(freq) > 1 else 1.0
    total = float(np.sum(psd) * df)
    nyq = sr / 2.0
    out = []
    for i, label in enumerate(BAND_LABELS):
        lo = BAND_EDGES[i]
        hi = (BAND_EDGES[i + 1] if i + 1 < len(BAND_EDGES) else nyq)
        hi_eff = min(hi, nyq)
        if lo >= nyq:
            out.append({"label": label, "lo": lo, "hi": hi, "power": 0.0, "share": 0.0, "rel_db": float("-inf"), "abs_db": float("-inf")})
            continue
        m = (freq >= lo) & (freq < hi_eff)
        p = float(np.sum(psd[m]) * df)
        out.append({
            "label": label,
            "lo": lo,
            "hi": hi,
            "hi_eff": hi_eff,
            "power": p,
            "share": pct(p, total),
            "rel_db": 10.0 * math.log10(max(p / total, 1e-18)),
            "abs_db": 10.0 * math.log10(max(p, 1e-18)),
        })
    return out, total


def spectral_stats(freq: np.ndarray, psd: np.ndarray):
    total = float(np.sum(psd))
    if total <= 0:
        return {"centroid_hz": 0.0, "rolloff85_hz": 0.0, "rolloff95_hz": 0.0, "rolloff99_hz": 0.0}
    m = freq >= 20.0
    centroid = float(np.sum(freq[m] * psd[m]) / max(np.sum(psd[m]), 1e-30))
    cdf = np.cumsum(psd) / total

    def roll(q):
        idx = int(np.searchsorted(cdf, q))
        return float(freq[min(idx, len(freq) - 1)])

    return {
        "centroid_hz": centroid,
        "rolloff85_hz": roll(0.85),
        "rolloff95_hz": roll(0.95),
        "rolloff99_hz": roll(0.99),
    }


def true_peak(x: np.ndarray, oversample: int = 4):
    """Band-limited inter-sample peak estimate via FFT zero padding (per channel)."""
    n = len(x)
    if n == 0 or n * oversample * 16 > 400_000_000:
        return float(np.max(np.abs(x))) if n else 0.0
    best = 0.0
    for c in range(x.shape[1]):
        ch = x[:, c]
        spec = np.fft.rfft(ch)
        up = np.fft.irfft(spec, n=n * oversample) * oversample
        best = max(best, float(np.max(np.abs(up))))
    return best


def tone_band_energy(seg: np.ndarray, sr: int, f0: float, width_cents: float = 35.0, band=(80.0, 3000.0)) -> float:
    """Tone energy in a narrow band around f0 relative to a wide band, in dB."""
    seg = seg - np.mean(seg)
    win = np.hanning(len(seg))
    spec = np.abs(np.fft.rfft(seg * win)) ** 2
    freq = np.fft.rfftfreq(len(seg), 1.0 / sr)
    m = (freq >= f0 * 2 ** (-width_cents / 1200.0)) & (freq <= f0 * 2 ** (width_cents / 1200.0))
    mb = (freq >= band[0]) & (freq <= band[1])
    return 10.0 * math.log10(max(float(spec[m].sum()), 1e-30) / max(float(spec[mb].sum()), 1e-30))


def parabolic_peak(freq: np.ndarray, mag: np.ndarray, f_center: float, cents_window: float = 60.0):
    """Strongest interpolated spectral peak within +-cents_window of f_center."""
    lo = f_center * 2 ** (-cents_window / 1200.0)
    hi = f_center * 2 ** (cents_window / 1200.0)
    idx = np.where((freq >= lo) & (freq <= hi))[0]
    if len(idx) < 3:
        return None, None
    k = int(idx[np.argmax(mag[idx])])
    if k <= 0 or k >= len(mag) - 1:
        return float(freq[k]), float(mag[k])
    a, b, c = math.log(mag[k - 1] + 1e-30), math.log(mag[k] + 1e-30), math.log(mag[k + 1] + 1e-30)
    denom = a - 2 * b + c
    delta = 0.5 * (a - c) / denom if abs(denom) > 1e-15 else 0.0
    df = float(freq[1] - freq[0])
    return float((k + delta) * df), float(mag[k])


# --------------------------------------------------------------------------- #
# Main analysis
# --------------------------------------------------------------------------- #


def analyze(path: Path, args) -> dict:
    x, sr, fmt = load_wav(path)
    n_frames = x.shape[0]
    channels = x.shape[1]
    duration = n_frames / sr
    if channels == 1:
        x2 = np.repeat(x, 2, axis=1)
    else:
        x2 = x[:, :2]
    L, R = x2[:, 0], x2[:, 1]
    mono = 0.5 * (L + R)
    mid = mono
    side = 0.5 * (L - R)

    demo = False
    if args.demo:
        demo = True
    elif args.no_demo:
        demo = False
    else:
        demo = abs(duration - DEMO_FILE_DURATION) < 0.06 or "valse-du-lid" in path.name.lower()

    # ---- time grid -------------------------------------------------------- #
    bar_s = args.bar_seconds if args.bar_seconds else (DEMO_BAR if demo else DEMO_BAR)
    n_bars = args.bars if args.bars else (DEMO_BARS if demo else max(1, int(math.ceil(duration / bar_s - 1e-9))))
    music_end = args.music_end if args.music_end is not None else min(duration, n_bars * bar_s)

    # ---- global level ----------------------------------------------------- #
    finite = np.isfinite(x)
    n_nonfinite = int(np.size(x) - np.sum(finite))
    peak = float(np.max(np.abs(x2))) if n_frames else 0.0
    peak_ch = [float(np.max(np.abs(L))), float(np.max(np.abs(R)))]
    tp = true_peak(x2)
    rms_total = rms(x2)
    rms_L, rms_R = rms(L), rms(R)
    rms_mono = rms(mono)
    crest_db = db(peak) - db(rms_total)
    dc_L, dc_R = float(np.mean(L)), float(np.mean(R))
    clip_thresholds = [("0.999", 0.999), ("0.99", 0.99), ("0.98", 0.98), ("0.95", 0.95), ("0.90", 0.90), ("0.85", 0.85)]
    clip_counts = {key: int(np.sum(np.abs(x2) >= t)) for key, t in clip_thresholds}
    # exclude well-known exact 0.985 clamp from the project's DSP from "near" buckets only via exact count:
    clamp_985 = int(np.sum(np.abs(x2) >= 0.9849))

    # ---- per-bar table ---------------------------------------------------- #
    per_bar = []
    for b in range(n_bars):
        s = b * bar_s
        e = min((b + 1) * bar_s, music_end, duration)
        if e <= s + 1e-6:
            continue
        seg = x2[int(round(s * sr)):int(round(e * sr))]
        seg_mono = seg.mean(axis=1)
        f, P = welch_psd(seg_mono, sr, 8192)
        st = spectral_stats(f, P)
        row = {
            "bar": b + 1,
            "t0": s,
            "t1": e,
            "rms_db": db(rms(seg)),
            "peak": float(np.max(np.abs(seg))),
            "crest_db": db(float(np.max(np.abs(seg)))) - db(rms(seg)),
            "lr_db": db(rms(seg[:, 1])) - db(rms(seg[:, 0])),
            "centroid_hz": st["centroid_hz"],
        }
        if demo and b < DEMO_BARS:
            row["chord"] = "/".join(note_name(s) for s in DEMO_CHORDS[b])
            row["melody"] = " ".join(note_name(n[0]) for n in DEMO_MELODY[b])
        per_bar.append(row)

    # ---- half-bar direction table (demo) ---------------------------------- #
    half_bars = []
    dir_summary = None
    if demo:
        half = bar_s / 2.0
        for h in range(n_bars * 2):
            s = h * half
            e = min((h + 1) * half, music_end, duration)
            if e <= s + 1e-6:
                continue
            seg = x2[int(round(s * sr)):int(round(e * sr))]
            seg_mono = seg.mean(axis=1)
            f, P = welch_psd(seg_mono, sr, 8192)
            total_p = float(np.sum(P))
            low_share = pct(float(np.sum(P[(f >= 60) & (f < 160)])), total_p)
            st = spectral_stats(f, P)
            half_bars.append({
                "index": h,
                "t0": s,
                "t1": e,
                "motion": "open/pull" if h % 2 == 0 else "close/push",
                "rms_db": db(rms(seg)),
                "lr_db": db(rms(seg[:, 1])) - db(rms(seg[:, 0])),
                "centroid_hz": st["centroid_hz"],
                "low_60_160_share_pct": low_share,
            })
        if len(half_bars) >= 4:
            # skip the first half-bar for direction statistics (initial 0 -> +1 ramp + cold start)
            open_rows = [r for r in half_bars[2:] if r["motion"] == "open/pull"]
            close_rows = [r for r in half_bars[2:] if r["motion"] == "close/push"]
            dir_summary = {
                "open_lr_db": float(np.mean([r["lr_db"] for r in open_rows])),
                "close_lr_db": float(np.mean([r["lr_db"] for r in close_rows])),
                "contrast_db": float(np.mean([r["lr_db"] for r in open_rows]) - np.mean([r["lr_db"] for r in close_rows])),
                "open_low_pct": float(np.mean([r["low_60_160_share_pct"] for r in open_rows])),
                "close_low_pct": float(np.mean([r["low_60_160_share_pct"] for r in close_rows])),
                "open_centroid_hz": float(np.mean([r["centroid_hz"] for r in open_rows])),
                "close_centroid_hz": float(np.mean([r["centroid_hz"] for r in close_rows])),
            }

    # ---- short-term dynamics ---------------------------------------------- #
    dynamics = {}
    for win_s, hop_s, key in ((0.1, 0.05, "100ms"), (0.4, 0.1, "400ms"), (1.0, 0.25, "1s")):
        centers, vals = rms_windows(x2, sr, win_s, hop_s, 0.0, music_end)
        if len(vals) == 0:
            continue
        sel = centers >= 0.2
        v = vals[sel] if np.any(sel) else vals
        c = centers[sel] if np.any(sel) else centers
        dynamics[key] = {
            "centers": centers,
            "values": vals,
            "min": float(np.min(vals)),
            "p5": float(np.percentile(vals, 5)),
            "median": float(np.median(vals)),
            "p95": float(np.percentile(vals, 95)),
            "max": float(np.max(vals)),
            "min_excl_start": float(np.min(v)),
            "min_excl_start_t": float(c[int(np.argmin(v))]),
            "max_excl_start": float(np.max(v)),
            "max_excl_start_t": float(c[int(np.argmax(v))]),
            "p5_excl_start": float(np.percentile(v, 5)),
            "p95_excl_start": float(np.percentile(v, 95)),
        }

    # bar-half phase profile (shows the 1.4 Hz bellows swell) + 10 ms modulation spectrum
    envelope = {}
    if demo:
        half = bar_s / 2.0
        c25, v25 = rms_windows(x2, sr, 0.025, 0.025, 0.2, DEMO_MUSIC_END)
        if len(v25):
            phase = (c25 - 0.12) % half
            nb = 14
            edges = np.linspace(0.0, half, nb + 1)
            mean_prof, p10_prof = [], []
            for i in range(nb):
                m = (phase >= edges[i]) & (phase < edges[i + 1])
                mean_prof.append(float(np.mean(v25[m])) if np.any(m) else float("nan"))
                p10_prof.append(float(np.percentile(v25[m], 10)) if np.any(m) else float("nan"))
            envelope["phase_mean_db"] = mean_prof
            envelope["phase_p10_db"] = p10_prof
        c10, v10 = rms_windows(x2, sr, 0.01, 0.01, 0.5, DEMO_MUSIC_END - 0.2)
        if len(v10) > 100:
            v = v10 - np.mean(v10)
            k = 25
            if len(v) > k:
                trend = np.convolve(v, np.ones(k) / k, mode="same")
                det = (v - trend)[k:-k]
                spec = np.abs(np.fft.rfft(det * np.hanning(len(det)), n=8192)) ** 2
                ff = np.fft.rfftfreq(8192, 0.01)
                m = (ff > 0.3) & (ff < 15.0)
                order = np.argsort(spec[m])[-5:][::-1]
                envelope["mod_peaks"] = [
                    {"hz": round(float(ff[m][i]), 2), "rel_db": round(float(10 * math.log10(spec[m][i] / spec[m].max())), 1)}
                    for i in order
                ]
                envelope["mod_std_db"] = float(np.std(det))
                envelope["mod_p95_p5_db"] = float(np.percentile(det, 95) - np.percentile(det, 5))
                bands = [(0.5, 2.0), (2.0, 4.0), (4.0, 8.0), (8.0, 15.0)]
                total_mod = float(np.sum(spec[m]))
                envelope["mod_band_share_pct"] = {
                    f"{lo:g}-{hi:g}": round(pct(float(np.sum(spec[(ff >= lo) & (ff < hi)])), total_mod), 1)
                    for lo, hi in bands
                }

    # ---- attack / release / silence / clicks ------------------------------ #
    ax = np.max(np.abs(x2), axis=1)
    first_cross = {}
    for th_db in (-60, -40, -20, -10):
        idx = np.where(ax > 10 ** (th_db / 20.0))[0]
        first_cross[str(th_db)] = float(idx[0] / sr) if len(idx) else None
    first_sound = first_cross.get("-60")
    # 100 ms RMS from zero
    early_rms = []
    for a in (0.0, 0.05, 0.1, 0.15, 0.2, 0.25, 0.3, 0.35, 0.4, 0.5, 0.6):
        s = int(a * sr)
        e = min(n_frames, s + int(0.05 * sr))
        if e > s:
            early_rms.append((a, db(rms(x2[s:e]))))

    # 5 ms RMS steps: pop / click scan
    step_s = 0.005
    st = max(1, int(round(step_s * sr)))
    n5 = n_frames // st
    r5 = np.array([rms(x2[i * st:(i + 1) * st]) for i in range(n5)]) if n5 else np.array([])
    r5_db = 20.0 * np.log10(np.maximum(r5, 1e-12)) if n5 else np.array([])
    d5 = np.diff(r5_db) if len(r5_db) > 1 else np.array([])
    t5 = (np.arange(len(d5)) + 1) * step_s
    mask = t5 > 0.25
    rise_info = {"max_rise_db": None, "max_rise_t": None, "max_drop_db": None, "max_drop_t": None}
    if np.any(mask):
        j = int(np.argmax(d5[mask]))
        k = int(np.argmin(d5[mask]))
        rise_info = {
            "max_rise_db": float(d5[mask][j]),
            "max_rise_t": float(t5[mask][j]),
            "max_drop_db": float(d5[mask][k]),
            "max_drop_t": float(t5[mask][k]),
        }
    diff = np.abs(np.diff(x2, axis=0)) if n_frames > 1 else np.zeros((1, 2))
    flat = int(np.argmax(diff))
    max_step = float(diff.ravel()[flat])
    max_step_t = float((flat // 2) / sr)
    max_step_ch = int(flat % 2)

    # high-band burst check at the largest 5 ms rise: a real digital click is broadband
    hf_burst = None
    if demo and rise_info["max_rise_t"] is not None:
        t_hit = rise_info["max_rise_t"]
        # zero-phase FFT high-pass > 6 kHz on the mono signal
        spec = np.fft.rfft(mono)
        ff = np.fft.rfftfreq(n_frames, 1.0 / sr)
        spec[ff < 6000.0] = 0.0
        hf = np.fft.irfft(spec, n=n_frames)
        a = max(0, int((t_hit - 0.02) * sr))
        b = min(n_frames, int((t_hit + 0.02) * sr))
        c = max(0, int((t_hit - 0.025) * sr))
        d = max(c + 1, int((t_hit - 0.005) * sr))
        hf_burst = {
            "hf_rms_before_db": db(rms(hf[c:d])),
            "hf_rms_at_db": db(rms(hf[a:b])),
            "delta_db": db(rms(hf[a:b])) - db(rms(hf[c:d])),
        }
        del hf

    # tail / release
    tail = {"segments": []}
    for a, b in [(music_end, music_end + 0.1), (music_end + 0.1, music_end + 0.3), (music_end + 0.3, music_end + 0.5),
                 (music_end + 0.5, music_end + 0.8), (music_end + 0.8, music_end + 1.1), (music_end + 1.1, music_end + 1.3),
                 (music_end + 1.3, music_end + 1.48)]:
        if a >= duration:
            continue
        seg = x2[int(a * sr):int(min(b, duration) * sr)]
        if len(seg):
            tail["segments"].append({"t0": a, "t1": min(b, duration), "rms_db": db(rms(seg)), "peak": float(np.max(np.abs(seg)))})
    # decay times relative to music end (20 ms RMS)
    c20, v20 = rms_windows(x2, sr, 0.02, 0.01, music_end, duration)
    release_times = {}
    for lvl in (-30, -40, -50, -60):
        above = np.where(v20 > lvl)[0]
        release_times[str(lvl)] = float(c20[above[-1]] - music_end) if len(above) else None
    tail["release_after_music_end_s"] = release_times
    last100 = x2[max(0, n_frames - int(0.1 * sr)):]
    tail["last_100ms_rms_db"] = db(rms(last100))
    tail["last_100ms_peak"] = float(np.max(np.abs(last100)))
    tail["last_sample"] = [float(x2[-1, 0]), float(x2[-1, 1])]
    tail["last_50ms_max_step"] = float(np.max(np.abs(np.diff(x2[max(0, n_frames - int(0.05 * sr)):], axis=0)))) if n_frames > 1 else 0.0
    # trailing "silence" below -60 dBFS at 20 ms resolution
    below = np.where(v20 < -60.0)[0]
    trailing_silence = float(duration - (c20[below[0]] - 0.01)) if len(below) and c20[below[0]] > music_end else 0.0

    # leading / internal silence (below -60 dBFS on 20 ms RMS)
    c20_all, v20_all = rms_windows(x2, sr, 0.02, 0.02, 0.0, duration)
    silent = v20_all < -60.0
    internal_silent = []
    if len(silent):
        # runs inside [first_sound + 0.05, music_end - 0.02]
        inside = (c20_all > (first_sound or 0.0) + 0.05) & (c20_all < music_end - 0.02)
        run_start = None
        for i in range(len(c20_all)):
            if inside[i] and silent[i] and run_start is None:
                run_start = c20_all[i]
            if run_start is not None and (not inside[i] or not silent[i]):
                internal_silent.append((float(run_start), float(c20_all[max(0, i - 1)])))
                run_start = None
        if run_start is not None:
            internal_silent.append((float(run_start), float(c20_all[-1])))
    longest_internal_silence = max((b - a for a, b in internal_silent), default=0.0)

    # ---- spectral (music region) ------------------------------------------ #
    m0 = int(min(0.2, duration * 0.1) * sr)
    m1 = int(min(music_end, duration) * sr)
    region = x2[m0:m1]
    reg_mono = region.mean(axis=1)
    freq, psd = welch_psd(reg_mono, sr, 16384)
    bands, total_power = band_table(freq, psd, sr)
    sstats = spectral_stats(freq, psd)
    # side / mid spectra for the figure
    freq_s, psd_side = welch_psd(side[m0:m1], sr, 8192)
    # L/R per band
    fL, pL = welch_psd(L[m0:m1], sr, 16384)
    fR, pR = welch_psd(R[m0:m1], sr, 16384)
    lr_bands = []
    for i, label in enumerate(BAND_LABELS):
        lo = BAND_EDGES[i]
        hi = (BAND_EDGES[i + 1] if i + 1 < len(BAND_EDGES) else sr / 2.0)
        hi_eff = min(hi, sr / 2.0)
        if lo >= sr / 2.0:
            lr_bands.append({"label": label, "lr_db": None})
            continue
        ml = (fL >= lo) & (fL < hi_eff)
        mr = (fR >= lo) & (fR < hi_eff)
        pl = float(np.sum(pL[ml]))
        pr = float(np.sum(pR[mr]))
        rel = 10.0 * math.log10(max(pr, 1e-30) / max(pl, 1e-30))
        lr_bands.append({"label": label, "lr_db": float(rel), "power_db_rel": float(10 * math.log10(max((pl + pr) / max(2 * total_power, 1e-30), 1e-30)))})

    # high-band noise floor (<80 and >10k) from PSD
    def band_power(lo, hi):
        m = (freq >= lo) & (freq < hi)
        return float(np.sum(psd[m]) * (freq[1] - freq[0]))

    total_df = float(freq[1] - freq[0])
    p_total = float(np.sum(psd) * total_df)
    p_low = band_power(0.0, 80.0)
    p_hf = band_power(10240.0, sr / 2.0)
    p_hf5 = band_power(5120.0, sr / 2.0)

    # ---- stereo ------------------------------------------------------------ #
    corr = float(np.corrcoef(L, R)[0, 1]) if rms(L) > 0 and rms(R) > 0 else 1.0
    side_rms, mid_rms = rms(side), rms(mid)
    stereo = {
        "corr": corr,
        "side_mid_db": db(side_rms) - db(mid_rms) if mid_rms > 0 else float("-inf"),
        "side_rms_db": db(side_rms),
        "mid_rms_db": db(mid_rms),
        "lr_rms_db": db(rms_R) - db(rms_L),
    }

    # ---- demo score checks ------------------------------------------------- #
    score_checks = []
    if demo:
        for bar_no, tone, windows in SCORE_CHECKS:
            f0 = NOTE_FREQ[tone]
            entries = []
            for label, b0, b1, expected in windows:
                t0 = (bar_no - 1) * bar_s + b0 * DEMO_BEAT + 0.04
                t1 = (bar_no - 1) * bar_s + b1 * DEMO_BEAT - 0.02
                seg = x2[int(t0 * sr):int(t1 * sr)].mean(axis=1)
                entries.append({
                    "window": label, "t0": t0, "t1": t1,
                    "energy_db": tone_band_energy(seg, sr, f0),
                    "expected": expected,
                })
            score_checks.append({"bar": bar_no, "tone": tone, "windows": entries})

    # ---- optional f0 / harmonics / beating -------------------------------- #
    pitch = None
    if args.f0:
        f0 = float(args.f0)
        # use 0.5 s .. end (or middle of file) to avoid attacks
        a = int(min(0.5, duration * 0.25) * sr)
        b = int(min(duration, max(a / sr + 1.0, duration - 0.1)) * sr)
        seg = mono[a:b]
        if len(seg) > 64:
            win = np.hanning(len(seg))
            spec = np.abs(np.fft.rfft(seg * win))
            ff = np.fft.rfftfreq(len(seg), 1.0 / sr)
            f_meas, _ = parabolic_peak(ff, spec, f0, 60.0)
            cents = 1200.0 * math.log2(f_meas / f0) if f_meas else None
            df = float(ff[1] - ff[0])
            harmonics = []
            p_ref = None
            for k in range(1, 9):
                fc = f0 * k
                if fc >= sr / 2:
                    break
                m = (ff >= fc * 2 ** (-45 / 1200.0)) & (ff <= fc * 2 ** (45 / 1200.0))
                p = float(np.sum(spec[m] ** 2))
                if p_ref is None:
                    p_ref = p
                harmonics.append({"k": k, "f_hz": fc, "rel_db": 10.0 * math.log10(max(p / max(p_ref, 1e-30), 1e-30))})
            # beating: 10 ms RMS envelope over 0.6 s .. end-0.02
            c10, v10 = rms_windows(x2, sr, 0.01, 0.01, min(0.6, duration * 0.15), duration - 0.02)
            beats = []
            if len(v10) > 60:
                v = v10 - np.mean(v10)
                N = 8192
                sp = np.abs(np.fft.rfft(v * np.hanning(len(v)), n=N)) ** 2
                fbe = np.fft.rfftfreq(N, 0.01)
                mm = (fbe >= 0.5) & (fbe <= 15.0)
                order = np.argsort(sp[mm])[-3:][::-1]
                beats = [{"hz": round(float(fbe[mm][i]), 2), "rel_db": round(float(10 * math.log10(sp[mm][i] / sp[mm].max())), 1)} for i in order]
            pitch = {
                "target_hz": f0,
                "measured_hz": f_meas,
                "cents_error": cents,
                "harmonics": harmonics,
                "beating_peaks": beats,
                "note": "envelope modulation peaks include pressure swell / note rhythm if the file is a mix; use an isolated-note WAV for clean beat rates.",
            }

    # ---- anomaly checks ---------------------------------------------------- #
    anomalies = []

    def add(level, name, detail):
        anomalies.append({"level": level, "name": name, "detail": detail})

    if n_nonfinite > 0:
        add("FAIL", "NaN/Inf", f"{n_nonfinite} 个非有限样本")
    else:
        add("PASS", "NaN/Inf", "无非有限样本")

    hard_clip = clip_counts["0.999"]
    near_clip = clip_counts["0.98"]
    if hard_clip > 0:
        add("FAIL", "削波", f"|x| >= 0.999 的样本 {hard_clip} 个；峰值 {peak:.4f} ({db(peak):.2f} dBFS)")
    elif near_clip > 0 or tp >= 10 ** (-0.1 / 20):
        add("WARN", "近削波", f"|x| >= 0.98: {near_clip} 个；true peak {db(tp):.2f} dBTP")
    else:
        add("PASS", "削波/近削波", f"|x| >= 0.999: {hard_clip}，>= 0.98: {near_clip}，>= 0.95: {clip_counts['0.95']}，>= 0.90: {clip_counts['0.90']}；峰值 {peak:.4f} ({db(peak):.2f} dBFS)，true peak {db(tp):.2f} dBTP")
    if clamp_985 > 0:
        add("WARN", "硬限幅 0.985", f"检测到 {clamp_985} 个通道样本贴着 0.985 限幅（DSP 的 max(-0.985, min(0.985, ...))）")

    if abs(dc_L) > 1e-3 or abs(dc_R) > 1e-3:
        add("WARN", "DC 偏移", f"L {dc_L:+.6f} ({db(abs(dc_L)):.1f} dBFS), R {dc_R:+.6f} ({db(abs(dc_R)):.1f} dBFS)")
    else:
        add("PASS", "DC 偏移", f"L {dc_L:+.6f}, R {dc_R:+.6f}（约 {db(max(abs(dc_L), abs(dc_R))):.1f} dBFS）")

    lead = first_sound if first_sound is not None else 0.0
    if longest_internal_silence > 0.5:
        add("FAIL", "长时间静音", f"音乐段内出现 {longest_internal_silence:.2f} s 的 < -60 dBFS 静音")
    elif longest_internal_silence > 0.2 or lead > 0.25:
        add("WARN", "静音", f"开头静音 {lead * 1000:.0f} ms，内部最长静音 {longest_internal_silence * 1000:.0f} ms")
    else:
        add("PASS", "静音", f"开头静音 {lead * 1000:.0f} ms，音乐段内部无 > -60 dBFS 的静音段（内部最长 {longest_internal_silence * 1000:.0f} ms）")

    pop_warn = False
    pop_detail = ""
    if rise_info["max_rise_db"] is not None and rise_info["max_rise_db"] > 12.0:
        pop_warn = True
        pop_detail += f"5 ms RMS 最大上升 {rise_info['max_rise_db']:.1f} dB @ {rise_info['max_rise_t']:.3f}s；"
    if max_step > 0.5:
        pop_warn = True
        pop_detail += f"最大样本步进 {max_step:.3f} @ {max_step_t:.3f}s；"
    if pop_warn:
        add("WARN", "突发爆音/瞬态", pop_detail + "请检查是否为削波或硬切")
    else:
        detail = f"最大样本步进 {max_step:.3f} @ {max_step_t:.3f}s (ch {max_step_ch})"
        if rise_info["max_rise_db"] is not None:
            detail += f"，5 ms RMS 最大上升 {rise_info['max_rise_db']:.1f} dB @ {rise_info['max_rise_t']:.3f}s"
            if hf_burst is not None:
                detail += f"（同处 >6 kHz 高频 RMS 变化 {hf_burst['delta_db']:+.1f} dB，无宽带冲击）"
        add("PASS", "突发爆音/瞬态", detail)

    if p_low / max(p_total, 1e-30) > 0.02:
        add("WARN", "低频隆隆 (<80 Hz)", f"<80 Hz 能量占比 {pct(p_low, p_total):.2f}%（{10 * math.log10(max(p_low / p_total, 1e-18)):.1f} dB rel）")
    else:
        add("PASS", "低频隆隆 (<80 Hz)", f"<80 Hz 能量占比 {pct(p_low, p_total):.3f}%（{10 * math.log10(max(p_low / p_total, 1e-18)):.1f} dB rel）")

    if p_hf / max(p_total, 1e-30) > 0.01 or p_hf5 / max(p_total, 1e-30) > 0.10:
        add("WARN", "持续高频噪声", f">10 kHz 占比 {pct(p_hf, p_total):.2f}%，>5.12 kHz 占比 {pct(p_hf5, p_total):.2f}%")
    else:
        add("PASS", "持续高频噪声", f">10 kHz 占比 {pct(p_hf, p_total):.3f}%（{10 * math.log10(max(p_hf / p_total, 1e-18)):.1f} dB rel），>5.12 kHz 占比 {pct(p_hf5, p_total):.2f}%；无持续可闻高频噪声迹象")

    stereo_problems = []
    if corr < 0.3:
        stereo_problems.append(f"L/R 相关仅 {corr:.2f}")
    if abs(stereo["lr_rms_db"]) > 2.0:
        stereo_problems.append(f"L/R 总电平差 {stereo['lr_rms_db']:+.2f} dB")
    if stereo["side_mid_db"] > 3.0:
        stereo_problems.append(f"side/mid {stereo['side_mid_db']:+.2f} dB（过宽）")
    worst_band = max((b for b in lr_bands if b["lr_db"] is not None), key=lambda b: abs(b["lr_db"]))
    if abs(worst_band["lr_db"]) > 6.0:
        stereo_problems.append(f"{worst_band['label']} Hz 频段 R-L {worst_band['lr_db']:+.1f} dB")
    if stereo_problems:
        add("WARN", "立体声", "；".join(stereo_problems))
    else:
        add("PASS", "立体声", f"L/R 相关 {corr:.3f}，side/mid {stereo['side_mid_db']:+.2f} dB，L/R 总电平差 {stereo['lr_rms_db']:+.2f} dB；最大频段偏差 {worst_band['label']} Hz {worst_band['lr_db']:+.2f} dB")

    if peak > 10 ** (-1.0 / 20):
        add("WARN", "峰值余量", f"峰值 {db(peak):.2f} dBFS，余量不足 1 dB")
    elif db(rms_total) < -30.0:
        add("WARN", "整体电平", f"RMS {db(rms_total):.1f} dBFS，偏小")
    else:
        add("PASS", "整体电平", f"RMS {db(rms_total):.2f} dBFS，峰值 {db(peak):.2f} dBFS，余量 {-db(peak):.2f} dB，crest {crest_db:.1f} dB")

    if tail["last_100ms_peak"] > 0.01 or abs(tail["last_sample"][0]) > 0.005 or abs(tail["last_sample"][1]) > 0.005:
        add("WARN", "结尾截断", f"最后 100 ms 峰值 {tail['last_100ms_peak']:.4f}，末样本 {tail['last_sample']}")
    else:
        add("PASS", "结尾截断", f"最后 100 ms RMS {tail['last_100ms_rms_db']:.1f} dBFS / 峰值 {tail['last_100ms_peak']:.4f}，末样本 {tail['last_sample'][0]:+.5f}/{tail['last_sample'][1]:+.5f}，无硬切")

    if demo and dir_summary is not None:
        if dir_summary["contrast_db"] > 0.4:
            add("PASS", "推拉方向可测", f"开启半小节 R-L {dir_summary['open_lr_db']:+.2f} dB，合拢半小节 R-L {dir_summary['close_lr_db']:+.2f} dB，对比 {dir_summary['contrast_db']:.2f} dB；60-160 Hz 能量占比 开 {dir_summary['open_low_pct']:.2f}% → 合 {dir_summary['close_low_pct']:.2f}%")
        else:
            add("WARN", "推拉方向可测", f"开启/合拢 R-L 对比仅 {dir_summary['contrast_db']:+.2f} dB，方向感不明显")

    # ---- summary ----------------------------------------------------------- #
    summary = {
        "file": str(path),
        "md5": md5_file(path),
        "size_bytes": os.path.getsize(path),
        "duration_s": duration,
        "sample_rate": sr,
        "channels": channels,
        "bits": fmt["bits"],
        "codec": fmt["codec"],
        "demo_mode": demo,
        "bar_seconds": bar_s,
        "bars": n_bars,
        "music_end_s": music_end,
        "peak": peak,
        "peak_db": db(peak),
        "true_peak": tp,
        "true_peak_db": db(tp),
        "rms": rms_total,
        "rms_db": db(rms_total),
        "rms_mono_db": db(rms_mono),
        "crest_db": crest_db,
        "rms_L_db": db(rms_L),
        "rms_R_db": db(rms_R),
        "dc_L": dc_L,
        "dc_R": dc_R,
        "clip_counts": clip_counts,
        "clamp_985": clamp_985,
        "first_cross": first_cross,
    }

    return {
        "path": path,
        "x": x2,
        "sr": sr,
        "fmt": fmt,
        "demo": demo,
        "bar_s": bar_s,
        "n_bars": n_bars,
        "music_end": music_end,
        "duration": duration,
        "summary": summary,
        "per_bar": per_bar,
        "half_bars": half_bars,
        "dir_summary": dir_summary,
        "dynamics": dynamics,
        "envelope": envelope,
        "early_rms": early_rms,
        "first_cross": first_cross,
        "first_sound": first_sound,
        "release_times": release_times,
        "tail": tail,
        "trailing_silence": trailing_silence,
        "internal_silence": longest_internal_silence,
        "rise_info": rise_info,
        "hf_burst": hf_burst,
        "max_step": {"value": max_step, "t": max_step_t, "ch": max_step_ch},
        "freq": freq,
        "psd": psd,
        "freq_side": freq_s,
        "psd_side": psd_side,
        "bands": bands,
        "band_total_power": total_power,
        "spectral": sstats,
        "lr_bands": lr_bands,
        "stereo": stereo,
        "score_checks": score_checks,
        "pitch": pitch,
        "anomalies": anomalies,
    }


# --------------------------------------------------------------------------- #
# Human-readable report
# --------------------------------------------------------------------------- #


def print_report(a: dict):
    s = a["summary"]
    line = "=" * 78
    print(line)
    print("手风琴 (Lid Accordion) 音频质量分析")
    print(f"文件: {s['file']}")
    print(f"MD5: {s['md5']}  |  {fmt_bytes(s['size_bytes'])}")
    print(f"格式: {s['codec']} {s['bits']}-bit / {s['sample_rate']} Hz / {s['channels']} ch / "
          f"{int(round(s['duration_s'] * s['sample_rate'])):,} 帧 / {s['duration_s']:.6f} s ({s['duration_s']:.2f} s)")
    if a["demo"]:
        print(f"模式: demo 时间线（{DEMO_BPM:g} BPM, 3/4, {a['n_bars']} 小节；小节 {a['bar_s']:.4f} s，"
              f"音乐结束 {a['music_end']:.4f} s，文件尾 {s['duration_s'] - a['music_end']:.2f} s）")
    print(line)

    print("\n[1] 整体电平")
    print(f"  峰值 sample : {s['peak']:.4f}  ({s['peak_db']:+.2f} dBFS)   L {s['rms_L_db']:+.2f} / R {s['rms_R_db']:+.2f} dBFS")
    print(f"  True peak   : {s['true_peak']:.4f}  ({s['true_peak_db']:+.2f} dBTP, 4x FFT 过采样)")
    print(f"  RMS         : {s['rms']:.4f}  ({s['rms_db']:+.2f} dBFS stereo；mono {s['rms_mono_db']:+.2f} dBFS)")
    print(f"  Crest       : {s['crest_db']:.2f} dB   |  峰值余量 {-s['peak_db']:.2f} dB")
    print(f"  DC offset   : L {s['dc_L']:+.6f}, R {s['dc_R']:+.6f}  (|max| {db(max(abs(s['dc_L']), abs(s['dc_R']))):.1f} dBFS)")
    print(f"  非有限样本  : 0 (加载后已逐样本检查 isfinite)" if all(x["level"] != "FAIL" or x["name"] != "NaN/Inf" for x in a["anomalies"]) else "  非有限样本  : 存在！")
    cc = s["clip_counts"]
    print(f"  削波计数    : >=0.999: {cc['0.999']} | >=0.99: {cc['0.99']} | >=0.98: {cc['0.98']} | >=0.95: {cc['0.95']} | >=0.90: {cc['0.90']} | >=0.85: {cc['0.85']} | 贴着 0.985 限幅: {s['clamp_985']}")

    print("\n[2] 逐小节")
    if a["demo"]:
        print(f"  {'bar':>3} {'t0':>6} {'RMS':>7} {'peak':>6} {'crest':>6} {'R-L':>7} {'centroid':>9}  chord / melody")
        for r in a["per_bar"]:
            print(f"  {r['bar']:>3} {r['t0']:6.2f} {r['rms_db']:7.2f} {r['peak']:6.3f} {r['crest_db']:6.2f} {r['lr_db']:+7.2f} {r['centroid_hz']:8.1f} Hz  {r.get('chord', '')} / {r.get('melody', '')}")
    else:
        print(f"  {'bar':>3} {'t0':>6} {'t1':>6} {'RMS':>7} {'peak':>6} {'crest':>6} {'R-L':>7} {'centroid':>9}")
        for r in a["per_bar"]:
            print(f"  {r['bar']:>3} {r['t0']:6.2f} {r['t1']:6.2f} {r['rms_db']:7.2f} {r['peak']:6.3f} {r['crest_db']:6.2f} {r['lr_db']:+7.2f} {r['centroid_hz']:8.1f} Hz")
    vals = [r["rms_db"] for r in a["per_bar"]]
    if vals:
        print(f"  逐小节 RMS 范围: {min(vals):.2f} .. {max(vals):.2f} dBFS（跨度 {max(vals) - min(vals):.2f} dB）")

    if a["demo"] and a["half_bars"]:
        print("\n[2b] 逐半小节：方向/声像/音色（0-based half：偶数=开启/pull，奇数=合拢/push；冷启动 half 0 不计入方向统计）")
        print(f"  {'half':>4} {'t0':>6} {'motion':>11} {'RMS':>7} {'R-L':>7} {'centroid':>9} {'60-160Hz':>9}")
        for r in a["half_bars"]:
            print(f"  {r['index']:>4} {r['t0']:6.2f} {r['motion']:>11} {r['rms_db']:7.2f} {r['lr_db']:+7.2f} {r['centroid_hz']:8.1f} Hz {r['low_60_160_share_pct']:8.2f}%")
        d = a["dir_summary"]
        if d:
            print(f"  开启半小节: R-L {d['open_lr_db']:+.2f} dB, centroid {d['open_centroid_hz']:.0f} Hz, 60-160Hz {d['open_low_pct']:.2f}%  |  "
                  f"合拢半小节: R-L {d['close_lr_db']:+.2f} dB, centroid {d['close_centroid_hz']:.0f} Hz, 60-160Hz {d['close_low_pct']:.2f}%")
            print(f"  → 推拉声像对比 {d['contrast_db']:.2f} dB；60-160 Hz（低八度/低频）占比 {d['open_low_pct']:.2f}% → {d['close_low_pct']:.2f}%")

    print("\n[3] 短时响度动态（音乐段；排除开头 0.2 s 冷启动后的统计）")
    print(f"  {'window':>7} {'min':>7} {'p5':>7} {'median':>7} {'p95':>7} {'max':>7} {'P95-P5':>7} {'range':>7}   min@ / max@")
    for key, d in a["dynamics"].items():
        print(f"  {key:>7} {d['min_excl_start']:7.2f} {d['p5_excl_start']:7.2f} {d['median']:7.2f} {d['p95_excl_start']:7.2f} {d['max_excl_start']:7.2f} "
              f"{d['p95_excl_start'] - d['p5_excl_start']:7.2f} {d['max_excl_start'] - d['min_excl_start']:7.2f}   {d['min_excl_start_t']:.2f}s / {d['max_excl_start_t']:.2f}s")
    print(f"  （含开头: 100ms min {a['dynamics']['100ms']['min']:.2f} dBFS；范围 {a['dynamics']['100ms']['max'] - a['dynamics']['100ms']['min']:.2f} dB）")
    env = a["envelope"]
    if env.get("phase_mean_db"):
        prof = " ".join(f"{v:.1f}" for v in env["phase_mean_db"])
        print(f"  半小节相位平均 25ms RMS (14 相位格，起点=半小节边界+0.12 s): {prof}")
        print(f"  摆幅: 均值 {max(env['phase_mean_db']) - min(env['phase_mean_db']):.2f} dB；P10 {max(env['phase_p10_db']) - min(env['phase_p10_db']):.2f} dB")
    if env.get("mod_peaks"):
        peaks = ", ".join(f"{p['hz']:.2f} Hz ({p['rel_db']:+.1f} dB)" for p in env["mod_peaks"])
        print(f"  10ms 包络调制谱峰: {peaks}；std {env['mod_std_db']:.2f} dB, P95-P5 {env['mod_p95_p5_db']:.2f} dB")
        print(f"  调制能量分布: " + ", ".join(f"{k} Hz {v:.1f}%" for k, v in env["mod_band_share_pct"].items()))

    print("\n[4] 起音 / 释音 / 静音 / 瞬态")
    fc = a["first_cross"]
    def ms(v):
        return "n/a" if v is None else f"{v * 1000:.1f} ms"
    print(f"  首次越过阈值: -60 dBFS {ms(fc.get('-60'))} | -40 {ms(fc.get('-40'))} | -20 {ms(fc.get('-20'))} | -10 {ms(fc.get('-10'))}")
    early = " → ".join(f"{t:.2f}s:{v:.1f}" for t, v in a["early_rms"])
    print(f"  开头 50ms 窗 RMS (dBFS): {early}")
    rt = a["release_times"]
    print("  音乐结束后 20ms RMS 衰减到阈值所需时间: " + " | ".join(
        f"{k} dBFS: " + ("n/a" if v is None else f"+{v * 1000:.0f} ms") for k, v in rt.items()))
    t = a["tail"]
    print("  尾部 50ms 级 RMS: " + " | ".join(f"{x['t0']:.2f}-{x['t1']:.2f}s {x['rms_db']:.1f}" for x in t["segments"]))
    print(f"  最后 100 ms: RMS {t['last_100ms_rms_db']:.1f} dBFS, 峰值 {t['last_100ms_peak']:.4f}; 末样本 L {t['last_sample'][0]:+.5f} / R {t['last_sample'][1]:+.5f}; 末 50ms 最大步进 {t['last_50ms_max_step']:.5f}")
    print(f"  静音: 开头 {a['first_sound'] * 1000:.1f} ms (< -60 dBFS)；音乐段内部最长 {a['internal_silence'] * 1000:.1f} ms；尾部低于 -60 dBFS 的衰减段 {a['trailing_silence'] * 1000:.0f} ms")
    ri = a["rise_info"]
    print(f"  最大样本步进: {a['max_step']['value']:.4f} @ {a['max_step']['t']:.3f}s (ch {a['max_step']['ch']})")
    if ri["max_rise_db"] is not None:
        msg = f"  5ms RMS 最大上升: {ri['max_rise_db']:+.1f} dB @ {ri['max_rise_t']:.3f}s；最大下降 {ri['max_drop_db']:+.1f} dB @ {ri['max_drop_t']:.3f}s"
        if a["hf_burst"]:
            msg += f"；该处 >6kHz RMS 变化 {a['hf_burst']['delta_db']:+.1f} dB（无宽带点击）"
        print(msg)

    print("\n[5] 频段能量（音乐段 0.2s..音乐结束，Welch 16384 点 Hann / 50% overlap）")
    print(f"  频谱质心 {a['spectral']['centroid_hz']:.1f} Hz | rolloff85 {a['spectral']['rolloff85_hz']:.0f} Hz | rolloff95 {a['spectral']['rolloff95_hz']:.0f} Hz | rolloff99 {a['spectral']['rolloff99_hz']:.0f} Hz")
    print(f"  {'band (Hz)':>14} {'rel dB':>8} {'share':>8} {'abs dB':>8} {'R-L dB':>8}")
    for b, lb in zip(a["bands"], a["lr_bands"]):
        rl = "   n/a" if lb["lr_db"] is None else f"{lb['lr_db']:+8.2f}"
        print(f"  {b['label']:>14} {b['rel_db']:8.2f} {b['share']:7.2f}% {b['abs_db']:8.1f} {rl}")
    print("  （频段边界: 80/160/320/640/1280/2560/5120/10240 Hz；R-L 为全曲平均，不反映半小节交替声像）")

    st = a["stereo"]
    print("\n[6] 立体声")
    print(f"  L/R 相关: {st['corr']:.4f} | side/mid: {st['side_mid_db']:+.2f} dB | L/R RMS 差: {st['lr_rms_db']:+.2f} dB")
    print(f"  side RMS {st['side_rms_db']:.2f} dBFS | mid RMS {st['mid_rms_db']:.2f} dBFS | L {s['rms_L_db']:.2f} / R {s['rms_R_db']:.2f} dBFS")

    if a["score_checks"]:
        print("\n[7] demo 乐谱时间线核验（非和弦旋律音；窄带 ±35 音分能量 / 80–3000 Hz，dB）")
        for chk in a["score_checks"]:
            parts = []
            for w in chk["windows"]:
                mark = "✓" if w["expected"] else "·"
                parts.append(f"{w['window']} {w['energy_db']:+.1f} {mark}")
            print(f"  bar {chk['bar']:>2} {chk['tone']}: " + " | ".join(parts))
        print("  ✓ = 该时刻乐谱中该音应发声；· = 不应发声（残留主要来自混响尾音/前一小节延音）")

    if a["pitch"]:
        p = a["pitch"]
        print(f"\n[8] 基频 / 谐波 / 拍频（--f0 {p['target_hz']:g} Hz）")
        print(f"  实测基频: {p['measured_hz']:.3f} Hz（偏差 {p['cents_error']:+.1f} cents）")
        print("  谐波 H1-H8 (dB rel H1): " + " ".join(f"H{h['k']}:{h['rel_db']:+.1f}" for h in p["harmonics"]))
        if p["beating_peaks"]:
            print("  10ms 包络调制峰: " + ", ".join(f"{b['hz']:.2f} Hz ({b['rel_db']:+.1f} dB)" for b in p["beating_peaks"]))
        print("  注: " + p["note"])

    print("\n[9] 异常检测")
    for item in a["anomalies"]:
        print(f"  [{item['level']:>4}] {item['name']}: {item['detail']}")

    counts = {"PASS": 0, "WARN": 0, "FAIL": 0}
    for item in a["anomalies"]:
        counts[item["level"]] = counts.get(item["level"], 0) + 1
    print("\n" + "=" * 78)
    print("摘要: " + " | ".join(f"{k} {v}" for k, v in counts.items() if v) + f" | demo={a['demo']} | MD5 {s['md5']}")
    print("=" * 78)


# --------------------------------------------------------------------------- #
# Figure (matplotlib, optional)
# --------------------------------------------------------------------------- #


def make_figure(a: dict, out_path: Path):
    try:
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
        from matplotlib.ticker import FuncFormatter, FixedLocator
        from matplotlib.gridspec import GridSpec
        from matplotlib.patches import Patch
    except Exception as exc:  # noqa: BLE001
        print(f"[warn] 无法生成频谱图（需要 matplotlib）: {exc}", file=sys.stderr)
        return False

    x = a["x"]
    sr = a["sr"]
    dur = a["duration"]
    demo = a["demo"]
    s = a["summary"]
    L, R = x[:, 0], x[:, 1]
    mono = 0.5 * (L + R)
    bar_s = a["bar_s"]
    music_end = a["music_end"]

    plt.rcParams.update({
        "font.size": 9,
        "axes.titlesize": 10.5,
        "axes.titleweight": "bold",
        "axes.labelsize": 9,
        "figure.facecolor": "white",
        "axes.facecolor": "#fbfbfd",
        "axes.edgecolor": "#8892a0",
        "axes.grid": True,
        "grid.color": "#d9dee6",
        "grid.linewidth": 0.6,
    })

    rows = 4 if demo else 3
    fig = plt.figure(figsize=(15.0, 14.2 if demo else 11.0), dpi=130)
    gs = GridSpec(rows, 2, figure=fig, height_ratios=[1.0, 1.35, 1.15, 1.0][:rows],
                  hspace=0.42, wspace=0.20, left=0.065, right=0.965, top=0.925, bottom=0.06)

    # ---- A. waveform ------------------------------------------------------ #
    ax = fig.add_subplot(gs[0, :])
    step = max(1, int(round(0.004 * sr)))
    n_bins = len(L) // step
    if n_bins >= 1:
        Lb = L[:n_bins * step].reshape(n_bins, step)
        Rb = R[:n_bins * step].reshape(n_bins, step)
        tb = (np.arange(n_bins) + 0.5) * step / sr
        loL, hiL = Lb.min(axis=1), Lb.max(axis=1)
        loR, hiR = Rb.min(axis=1), Rb.max(axis=1)
        ax.fill_between(tb, loL, hiL, color="#2f6fb3", alpha=0.85, linewidth=0.0, label="L")
        ax.fill_between(tb, loR, hiR, color="#e07a2f", alpha=0.62, linewidth=0.0, label="R")
    if demo:
        half = bar_s / 2.0
        for h in range(int(math.ceil(music_end / half))):
            if h % 2 == 1:
                ax.axvspan(h * half, min((h + 1) * half, music_end), color="#4b5563", alpha=0.055, zorder=0)
        for b in range(1, int(math.ceil(dur / bar_s)) + 1):
            ax.axvline(b * bar_s, color="#9aa3af", linewidth=0.55, zorder=0)
        for b in range(a["n_bars"]):
            ax.text((b + 0.5) * bar_s, 0.97, str(b + 1), transform=ax.get_xaxis_transform(),
                    ha="center", va="top", fontsize=7.5, color="#5b6472")
        ax.axvline(music_end, color="#b91c1c", linestyle="--", linewidth=1.0)
        ax.text(music_end - 0.06, 0.80, "music ends 17.14 s", rotation=90, ha="right", va="top",
                transform=ax.get_xaxis_transform(), fontsize=7.5, color="#b91c1c")
    ax.set_xlim(0, dur)
    lim = max(0.72, s["peak"] * 1.12)
    ax.set_ylim(-lim, lim)
    ax.set_ylabel("amplitude (FS)")
    ax.set_xlabel("time (s)")
    ax.set_title(f"A. Stereo waveform  |  peak {s['peak']:.3f} ({s['peak_db']:+.2f} dBFS), true peak {s['true_peak_db']:+.2f} dBTP, "
                 f"RMS {s['rms_db']:+.2f} dBFS, crest {s['crest_db']:.1f} dB")
    handles, labels = ax.get_legend_handles_labels()
    if demo:
        handles.append(Patch(facecolor="#4b5563", alpha=0.12, label="bellows closing (push) half-bars"))
    ax.legend(handles=handles, loc="lower right", frameon=True, framealpha=0.92, ncol=3, fontsize=7.8)
    ax.yaxis.set_major_formatter(FuncFormatter(lambda v, _: f"{v:g}"))

    # ---- B. spectrogram (log frequency) ----------------------------------- #
    ax = fig.add_subplot(gs[1, :])
    nfft = 4096
    hop = 512
    win = np.hanning(nfft)
    n_frames = max(1, 1 + (len(mono) - nfft) // hop) if len(mono) >= nfft else 1
    if len(mono) >= nfft:
        idx = np.arange(nfft)[None, :] + hop * np.arange(n_frames)[:, None]
        frames = mono[idx] * win[None, :]
        spec = np.abs(np.fft.rfft(frames, axis=1)) ** 2
        f_spec = np.fft.rfftfreq(nfft, 1.0 / sr)
        t_spec = (hop * np.arange(n_frames) + nfft / 2.0) / sr
        t_edges = np.concatenate([[t_spec[0] - hop / (2.0 * sr)], t_spec + hop / (2.0 * sr)])
        f_lo = 55.0
        f_hi = min(12000.0, sr / 2.0 * 0.95)
        y_edges = np.geomspace(f_lo, f_hi, 80)
        S = np.zeros((len(y_edges) - 1, n_frames))
        for i in range(len(y_edges) - 1):
            m = (f_spec >= y_edges[i]) & (f_spec < y_edges[i + 1])
            if np.any(m):
                S[i, :] = np.mean(spec[:, m], axis=1)
        S_db = 10.0 * np.log10(S + 1e-18)
        vmax = float(np.percentile(S_db, 99.7))
        vmin = vmax - 62.0
        mesh = ax.pcolormesh(t_edges, y_edges, S_db, shading="flat", cmap="magma", vmin=vmin, vmax=vmax, rasterized=True)
        ax.set_yscale("log")
        ax.set_ylim(f_lo, f_hi)
        ax.set_xlim(0.0, dur)
        ax.yaxis.set_major_locator(FixedLocator([60, 100, 160, 250, 400, 640, 1000, 1600, 2560, 4000, 6400, 10000]))
        ax.yaxis.set_major_formatter(FuncFormatter(lambda v, _: f"{v:g}"))
        ax.set_ylabel("frequency (Hz, log)")
        ax.set_xlabel("time (s)")
        ax.grid(False)
        if demo:
            for b in range(1, int(math.ceil(dur / bar_s)) + 1):
                ax.axvline(b * bar_s, color="white", alpha=0.22, linewidth=0.5)
            ax.axvline(music_end, color="#7dd3fc", linestyle="--", linewidth=1.0)
        cb = fig.colorbar(mesh, ax=ax, pad=0.012, fraction=0.025)
        cb.set_label("level (dB, arbitrary ref)", fontsize=8)
        cb.ax.tick_params(labelsize=7.5)
        ax.set_title("B. Spectrogram (mono, 4096-pt Hann, 10.7 ms hop)  |  harmonic reeds, musette triplets and the 1.4 Hz bellows swell")
    else:
        ax.text(0.5, 0.5, "file too short for spectrogram", ha="center", va="center", transform=ax.transAxes)
        ax.set_title("B. Spectrogram")

    # ---- C. long-term average spectrum + bands ---------------------------- #
    ax = fig.add_subplot(gs[2, 0])
    freq, psd = a["freq"], a["psd"]
    f_s, psds = a["freq_side"], a["psd_side"]
    eps = max(float(np.max(psd)) * 1e-8, 1e-24)
    ax.plot(freq, 10.0 * np.log10(psd + eps), color="#245a8d", linewidth=1.2, label="mix (mid)")
    if len(f_s) > 2:
        ax.plot(f_s, 10.0 * np.log10(psds + eps), color="#d97706", linewidth=0.9, alpha=0.85, label="side (L-R)/2")
    for edge in BAND_EDGES[1:]:
        ax.axvline(edge, color="#9aa3af", linestyle=":", linewidth=0.7)
    ax.set_xscale("log")
    ax.set_xlim(20, 20000)
    ymax = 10.0 * np.log10(float(np.max(psd)) + eps)
    y_bottom = max(-125.0, ymax - 82.0)
    ax.set_ylim(y_bottom, ymax + 12.0)
    ax.set_xlabel("frequency (Hz, log)")
    ax.set_ylabel("PSD (dB / Hz, ref FS²/Hz)")
    ax.set_title(f"C. Long-term spectrum (music region; band shares at top, boundaries 80–10240 Hz)\n"
                 f"centroid {a['spectral']['centroid_hz']:.0f} Hz, rolloff95 {a['spectral']['rolloff95_hz']:.0f} Hz")
    ax.legend(loc="lower left", fontsize=7.3, frameon=True, framealpha=0.92)
    # band share labels
    for b in a["bands"]:
        lo = b["lo"]
        hi = b.get("hi_eff", b["hi"])
        if lo >= 20000:
            continue
        xc = math.sqrt(max(lo, 20.0) * min(hi, 20000.0))
        label = f"{b['share']:.1f}%"
        ax.text(xc, ymax + 6.0, label, ha="center", va="center", fontsize=6.8, color="#1f2937", rotation=0)
    # ---- D. short-term RMS ------------------------------------------------ #
    ax = fig.add_subplot(gs[2, 1])
    for key, color, lw, label in (("100ms", "#2563eb", 0.9, "100 ms RMS"), ("1s", "#111827", 1.8, "1 s RMS")):
        d = a["dynamics"].get(key)
        if not d:
            continue
        ax.plot(d["centers"], d["values"], color=color, linewidth=lw, alpha=0.9, label=label)
    d100 = a["dynamics"].get("100ms")
    if d100:
        for lvl, col, ls in ((d100["p95_excl_start"], "#059669", "--"), (d100["median"], "#6b7280", "-"), (d100["p5_excl_start"], "#dc2626", "--")):
            ax.axhline(lvl, color=col, linestyle=ls, linewidth=0.8, alpha=0.8)
        ax.text(0.035, d100["p95_excl_start"] + 0.22, f"P95 {d100['p95_excl_start']:.1f}", ha="left", va="bottom", fontsize=7, color="#059669")
        ax.text(0.035, d100["p5_excl_start"] - 0.30, f"P5 {d100['p5_excl_start']:.1f}", ha="left", va="top", fontsize=7, color="#dc2626")
    if demo:
        ax.axvline(music_end, color="#b91c1c", linestyle="--", linewidth=0.9)
    ax.set_xlim(0, dur)
    ylo = min(-25.0, (d100["min"] if d100 else -25.0) - 1.5)
    ax.set_ylim(ylo, -12.5)
    ax.set_xlabel("time (s)")
    ax.set_ylabel("RMS (dBFS)")
    if d100:
        ax.set_title(f"D. Short-term RMS  |  100 ms excl. start: {d100['min_excl_start']:.1f}..{d100['max_excl_start']:.1f} dBFS (P95-P5 {d100['p95_excl_start'] - d100['p5_excl_start']:.1f} dB)")
    ax.legend(loc="lower right", fontsize=7.5, frameon=True, framealpha=0.9)

    # ---- E / F. demo-only panels ------------------------------------------ #
    if demo:
        ax = fig.add_subplot(gs[3, 0])
        hb = a["half_bars"]
        if hb:
            xs = np.array([r["t0"] + (r["t1"] - r["t0"]) / 2 for r in hb])
            ys = np.array([r["lr_db"] for r in hb])
            colors = ["#d97706" if r["motion"] == "open/pull" else "#2563eb" for r in hb]
            ax.bar(xs, ys, width=bar_s / 2 * 0.78, color=colors, alpha=0.85, edgecolor="none")
            ax.axhline(0.0, color="#111827", linewidth=0.8)
            d = a["dir_summary"]
            if d:
                ax.text(0.015, 0.96, f"open/pull halves: mean R-L {d['open_lr_db']:+.2f} dB\nclose/push halves: mean R-L {d['close_lr_db']:+.2f} dB\ncontrast {d['contrast_db']:.2f} dB (R louder if > 0)",
                        transform=ax.transAxes, ha="left", va="top", fontsize=7.2, color="#374151",
                        bbox=dict(boxstyle="round,pad=0.3", facecolor="white", edgecolor="#d1d5db", alpha=0.9))
            for b in range(1, int(math.ceil(music_end / bar_s)) + 1):
                ax.axvline(b * bar_s, color="#9aa3af", linewidth=0.5)
            ax.set_xlim(0, music_end)
            lim2 = max(2.5, float(np.max(np.abs(ys))) + 0.6)
            ax.set_ylim(-lim2, lim2)
            ax.set_xlabel("time (s)")
            ax.set_ylabel("R - L (dB)")
            ax.set_title("E. Half-bar R-L balance: amber=opening/pull, blue=closing/push (shaded in A)")

        ax = fig.add_subplot(gs[3, 1])
        pb = a["per_bar"]
        if pb:
            xs = np.array([r["t0"] + (r["t1"] - r["t0"]) / 2 for r in pb])
            ys = np.array([r["rms_db"] for r in pb])
            ax.bar(xs, ys, width=bar_s * 0.72, color="#4b8bbe", alpha=0.88)
            for xx, yy in zip(xs, ys):
                ax.text(xx, yy - 0.08, f"{yy:.1f}", ha="center", va="top", fontsize=6.6, color="#1f2937")
            ax.set_xlim(0, music_end)
            lo = math.floor(min(ys) - 1.0)
            hi = math.ceil(max(ys) + 0.8)
            ax.set_ylim(lo, hi)
            ax.set_xlabel("time (s)")
            ax.set_ylabel("RMS (dBFS)")
            ax.set_title(f"F. Per-bar RMS  |  range {max(ys) - min(ys):.2f} dB, mean {float(np.mean(ys)):.2f} dBFS")

    # ---- title / footer --------------------------------------------------- #
    fig.suptitle(
        "Valse du Lid — Audio QA spectrum & dynamics  |  preview/valse-du-lid.wav  |  "
        f"{dur:.2f} s · {sr} Hz · {s['bits']}-bit stereo  |  MD5 {s['md5'][:8]}…",
        fontsize=13.5, fontweight="bold", y=0.985,
    )
    fig.text(0.065, 0.012,
             "Generated by Scripts/analyze_audio.py (numpy + matplotlib). Direction: opening/pull = right & brighter, closing/push = left, lower cutoff and an added sub-octave reed. "
             "See docs/audio-qa.md for thresholds, tables and caveats.",
             fontsize=7.3, color="#4b5563")
    out_path.parent.mkdir(parents=True, exist_ok=True)
    fig.savefig(out_path, dpi=130, facecolor="white")
    plt.close(fig)
    print(f"[figure] wrote {out_path} ({out_path.stat().st_size:,} bytes)")
    return True


# --------------------------------------------------------------------------- #
# CLI
# --------------------------------------------------------------------------- #


def json_safe(a: dict) -> dict:
    out = {
        "summary": a["summary"],
        "demo_mode": a["demo"],
        "bar_seconds": a["bar_s"],
        "music_end_s": a["music_end"],
        "per_bar": a["per_bar"],
        "half_bars": a["half_bars"],
        "direction_summary": a["dir_summary"],
        "dynamics": {
            k: {kk: vv for kk, vv in d.items() if kk not in ("centers", "values")}
            for k, d in a["dynamics"].items()
        },
        "envelope": a["envelope"],
        "first_cross_s": a["first_cross"],
        "early_rms": a["early_rms"],
        "release_after_music_end_s": a["release_times"],
        "tail": a["tail"],
        "internal_silence_s": a["internal_silence"],
        "trailing_silence_s": a["trailing_silence"],
        "rise_info": a["rise_info"],
        "hf_burst": a["hf_burst"],
        "max_step": a["max_step"],
        "bands": a["bands"],
        "spectral": a["spectral"],
        "lr_bands": a["lr_bands"],
        "stereo": a["stereo"],
        "score_checks": a["score_checks"],
        "pitch": a["pitch"],
        "anomalies": a["anomalies"],
    }
    return out


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(
        description="Hand accordion offline audio QA: levels, dynamics, spectrum, stereo, direction and anomaly checks.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="Default WAV: preview/valse-du-lid.wav. Demo timeline auto-detects a ~18.62 s preview or 'valse-du-lid' in the filename.",
    )
    parser.add_argument("wav", nargs="?", default=str(DEFAULT_WAV), help="WAV file to analyze (default: preview/valse-du-lid.wav)")
    parser.add_argument("--figure", nargs="?", const=str(DEFAULT_FIGURE), default=None,
                        help="write waveform/spectrum/dynamics PNG (default path if flag given without value: docs/audio-spectrum.png)")
    parser.add_argument("--json", dest="json_path", default=None, help="write metrics as JSON")
    parser.add_argument("--f0", type=float, default=None, help="optional fundamental in Hz: measure pitch error, harmonics H1-H8 and beating")
    parser.add_argument("--bar-seconds", type=float, default=None, help="bar length in seconds (default: 3*60/126 = 1.428571 for the demo, same fallback otherwise)")
    parser.add_argument("--bars", type=int, default=None, help="number of bars (default: 12 for demo, else ceil(duration/bar))")
    parser.add_argument("--music-end", type=float, default=None, help="seconds where the musical content ends (default: bars*bar_seconds capped at duration)")
    parser.add_argument("--demo", action="store_true", help="force demo timeline checks")
    parser.add_argument("--no-demo", action="store_true", help="disable demo timeline checks")
    args = parser.parse_args(argv)

    path = Path(args.wav).expanduser().resolve()
    if not path.is_file():
        print(f"error: WAV not found: {path}", file=sys.stderr)
        return 2
    if args.demo and args.no_demo:
        print("error: --demo and --no-demo are mutually exclusive", file=sys.stderr)
        return 2

    a = analyze(path, args)
    print_report(a)

    if args.json_path:
        out = Path(args.json_path).expanduser().resolve()
        out.parent.mkdir(parents=True, exist_ok=True)
        with open(out, "w", encoding="utf-8") as fh:
            json.dump(json_safe(a), fh, ensure_ascii=False, indent=2)
        print(f"[json] wrote {out}")

    if args.figure:
        fig_path = Path(args.figure).expanduser().resolve()
        make_figure(a, fig_path)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
