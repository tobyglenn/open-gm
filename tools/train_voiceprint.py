#!/usr/bin/env python3
"""Builds and measures the Voice Guard speaker model (contracts/voiceprint-model.json).

Voice Guard compares speakers with classical features so it runs offline in both phone
apps with no ML runtime: MFCC mean/spread plus pitch, projected by an LDA matrix that is
learned here. Training and testing use macOS `say` voices with no voice in both sets.
Synthetic voices are cleaner than real gyms, so treat the printed error rates as a
best case. The feature code below must stay in step with VoiceGuard.swift / VoiceGuard.kt.

    /opt/homebrew/bin/python3.12 tools/train_voiceprint.py --cache /tmp/voices
"""
from __future__ import annotations

import argparse
import json
import re
import subprocess
import wave
from concurrent.futures import ProcessPoolExecutor, ThreadPoolExecutor
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parent.parent
SR, FRAME, HOP, NFFT, NMEL, NCEP = 16000, 400, 160, 512, 26, 19
NOVELTY = {"Bad News", "Bahh", "Bells", "Boing", "Bubbles", "Cellos", "Wobble", "Good News", "Jester", "Organ",
           "Superstar", "Trinoids", "Whisper", "Zarvox"}
ENROLL = ["My voice controls this machine. Add ten pounds, then turn on the weight and start the next set.",
          "Change forty to forty five pounds. Set barbell, set eccentric mode, and turn off when I finish the last rep.",
          "I am training chest and back today, so remove five pounds and pause the workout before the next exercise."]
COMMANDS = ["turn on", "add five pounds", "change ten to fifteen pounds", "set weight to one hundred pounds",
            "add yellow band", "add two levels", "set extra weight to ten pounds", "Fred turn on"]


def mel_filters() -> np.ndarray:
    mel = lambda f: 2595.0 * np.log10(1.0 + f / 700.0)
    inv = lambda m: 700.0 * (10.0 ** (m / 2595.0) - 1.0)
    hz = inv(np.linspace(mel(100.0), mel(7000.0), NMEL + 2))
    freqs = np.arange(NFFT // 2 + 1) * SR / NFFT
    fb = np.zeros((NMEL, freqs.size))
    for i in range(NMEL):
        lo, mid, hi = hz[i:i + 3]
        fb[i] = np.maximum(0, np.minimum((freqs - lo) / (mid - lo), (hi - freqs) / (hi - mid)))
    return fb


FB = mel_filters()
DCT = np.array([[np.cos(np.pi * k * (n + 0.5) / NMEL) for n in range(NMEL)] for k in range(1, NCEP + 1)])
WIN = 0.54 - 0.46 * np.cos(2 * np.pi * np.arange(FRAME) / (FRAME - 1))


def features(x: np.ndarray) -> np.ndarray | None:
    """40 numbers: 19 MFCC means, 19 MFCC standard deviations, log-pitch mean and spread."""
    if x.size < FRAME + HOP * 10:
        return None
    n = 1 + (x.size - FRAME) // HOP
    frames = np.stack([x[i * HOP:i * HOP + FRAME] for i in range(n)])
    energy = np.log((frames ** 2).mean(1) + 1e-10)
    frames = frames[energy > energy.max() - 6.0]  # speech frames: within ~26 dB of the loudest
    if len(frames) < 10:
        return None
    emph = np.concatenate([frames[:, :1] * 0.03, frames[:, 1:] - 0.97 * frames[:, :-1]], 1)
    power = np.abs(np.fft.rfft(emph * WIN, NFFT)) ** 2
    cep = np.log(power @ FB.T + 1e-10) @ DCT.T
    centred = frames - frames.mean(1, keepdims=True)
    acf = np.fft.irfft(np.abs(np.fft.rfft(centred, 1024)) ** 2)[:, 40:229]  # zero-padded: true autocorrelation, 70-400 Hz
    acf /= (centred ** 2).sum(1, keepdims=True) + 1e-9
    pitches = np.log(SR / (40 + acf.argmax(1)))[acf.max(1) > 0.35]
    p = pitches if len(pitches) >= 5 else np.array([np.log(150.0)])
    return np.concatenate([cep.mean(0), cep.std(0), [p.mean(), p.std()]])


def voices() -> dict[str, tuple[str, bool]]:
    out: dict[str, tuple[str, bool]] = {}
    for line in subprocess.run(["say", "-v", "?"], capture_output=True, text=True).stdout.splitlines():
        m = re.match(r"(.+?)\s+([a-z]{2}_\w+)\s+#", line)
        if not m or m[1] in NOVELTY:
            continue
        base = m[1].split(" (")[0]
        if base not in out:
            out[base] = (m[1], m[2].startswith("en"))
    return out


def render(cache: Path, voice: str, idx: int, text: str, rate: int) -> np.ndarray:
    path = cache / f"{re.sub(r'[^A-Za-z0-9]', '_', voice)}-{idx}.wav"
    if not path.exists():
        subprocess.run(["say", "-v", voice, "-r", str(rate), "-o", str(path), f"--data-format=LEI16@{SR}", text], check=True)
    with wave.open(str(path)) as w:
        return np.frombuffer(w.readframes(w.getnframes()), np.int16) / 32768.0


def noisy(x: np.ndarray, snr_db: float, rng: np.random.Generator) -> np.ndarray:
    return x + rng.normal(0, np.sqrt((x ** 2).mean() / 10 ** (snr_db / 10)), x.size)


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--cache", required=True, type=Path)
    args = ap.parse_args()
    args.cache.mkdir(parents=True, exist_ok=True)
    rng = np.random.default_rng(7)
    vs = voices()
    jobs = [(b, i, t, 165 + 12 * (i % 3)) for b in vs for i, t in enumerate(ENROLL + COMMANDS)]
    with ThreadPoolExecutor(8) as ex:
        waves = list(ex.map(lambda j: render(args.cache, vs[j[0]][0], j[1], j[2], j[3]), jobs))
    data: dict[str, dict[str, list[np.ndarray]]] = {b: {"enroll": [], "cmd": []} for b in vs}
    noisy_jobs = [(b, i, noisy(x, snr, rng)) for (b, i, _, _), x in zip(jobs, waves) if x.size >= 4000 for snr in (30.0, 15.0)]
    with ProcessPoolExecutor(8) as ex:
        feats = list(ex.map(features, [j[2] for j in noisy_jobs], chunksize=16))
    for (b, i, _), f in zip(noisy_jobs, feats):
        if f is not None:
            data[b]["enroll" if i < len(ENROLL) else "cmd"].append(f)
    data = {b: d for b, d in data.items() if len(d["enroll"]) >= 4 and len(d["cmd"]) >= 8}
    names = sorted(data)
    test = [n for i, n in enumerate(names) if i % 3 == 0]
    train = [n for n in names if n not in test]

    def fit(group: list[str]) -> tuple[np.ndarray, np.ndarray]:
        X = np.concatenate([np.array(data[n]["enroll"] + data[n]["cmd"]) for n in group])
        mu = X.mean(0)
        means = np.array([np.mean(data[n]["enroll"] + data[n]["cmd"], axis=0) for n in group])
        Sw = sum(np.cov(np.array(data[n]["enroll"] + data[n]["cmd"]).T, bias=True) for n in group) / len(group)
        Sw += np.diag(np.diag(np.cov(X.T))) * 0.15
        Sb = np.cov(means.T)
        L = np.linalg.inv(np.linalg.cholesky(Sw))
        w, V = np.linalg.eigh(L @ Sb @ L.T)
        order = np.argsort(w)[::-1][:16]
        return mu, V[:, order].T @ L

    mu, W = fit(train)

    def emb(f: np.ndarray) -> np.ndarray:
        e = W @ (f - mu)
        return e / (np.linalg.norm(e) + 1e-9)

    same, diff = [], []
    for a in test:
        model = np.mean([emb(f) for f in data[a]["enroll"]], 0)
        model /= np.linalg.norm(model)
        for b in test:
            (same if a == b else diff).extend(float(model @ emb(f)) for f in data[b]["cmd"])
    same_a, diff_a = np.array(same), np.array(diff)
    grid = np.linspace(-1, 1, 401)
    frr = np.array([(same_a < t).mean() for t in grid])
    far = np.array([(diff_a >= t).mean() for t in grid])
    eer_i = int(np.argmin(np.abs(frr - far)))
    strict = float(grid[np.argmax(far <= 0.05)])
    report = {"train_voices": len(train), "test_voices": len(test), "equal_error_rate": round(float((frr[eer_i] + far[eer_i]) / 2), 4),
              "equal_error_threshold": round(float(grid[eer_i]), 3), "threshold": round(strict, 3),
              "false_accept_at_threshold": round(float((diff_a >= strict).mean()), 4),
              "false_reject_at_threshold": round(float((same_a < strict).mean()), 4),
              "data": "macOS synthetic voices with added noise; real voices will do worse"}
    print(json.dumps(report, indent=2))
    fixture = np.array([0.3 * np.sin(2 * np.pi * 140 * i / SR) + 0.1 * np.sin(2 * np.pi * 1200 * i / SR) * np.sin(2 * np.pi * 3 * i / SR)
                        for i in range(SR)])
    (ROOT / "contracts" / "voiceprint-model.json").write_text(json.dumps({
        "version": 1, "sample_rate": SR, "features": 40, "dims": W.shape[0], "threshold": report["threshold"], "report": report,
        "mean": [round(float(v), 6) for v in mu], "projection": [[round(float(v), 6) for v in row] for row in W],
        "fixture_features": [round(float(v), 5) for v in features(fixture)],
        "fixture_embedding": [round(float(v), 5) for v in emb(features(fixture))]}, indent=None) + "\n")


if __name__ == "__main__":
    main()
