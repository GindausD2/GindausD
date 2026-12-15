"""Generate the reference once, then benchmark entirely new utterances against it."""

import argparse
import hashlib
import json
import resource
import time
from pathlib import Path

import mlx.core as mx
import numpy as np
import soundfile as sf
from mlx_audio.tts.utils import load_model
from mlx_audio.utils import load_audio

from engine import DESCRIPTION, REFERENCE, SAMPLE_RATE, TRANSCRIPT, SignatureVoice


SAMPLES = {
    "welcome": "Good morning. What would you like to work on first?",
    "celebration": "You did it! That took real effort. How does it feel?",
    "concern": "That sounds hard. We can slow down. I'm here with you.",
}


def summary(audio, path, elapsed, first, gaps):
    peak = float(np.max(np.abs(audio)))
    duration = len(audio) / SAMPLE_RATE
    return dict(file=path.name, seconds=round(duration, 3), first_audio_s=round(first, 3),
                total_s=round(elapsed, 3), real_time_factor=round(elapsed / duration, 3),
                longest_chunk_gap_s=round(max(gaps, default=0), 3),
                rms_dbfs=round(10 * np.log10(max(float(np.mean(audio**2)), 1e-12)), 2),
                peak_dbfs=round(20 * np.log10(max(peak, 1e-12)), 2),
                clipped_samples=int((np.abs(audio) >= 0.9999).sum()),
                mlx_peak_gb=round(mx.get_peak_memory() / 1e9, 3),
                process_peak_gb=round(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1e9, 3))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["design", "samples", "similarity"])
    parser.add_argument("model", type=Path)
    parser.add_argument("--output", type=Path, default=Path(__file__).parent / "review")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    mx.random.seed(1477)
    start = time.perf_counter()
    if args.action == "design":
        if REFERENCE.exists():
            raise SystemExit("Reference already exists. Keep it to preserve Max's identity.")
        model = load_model(args.model)
        if model.config.tts_model_type != "voice_design":
            raise ValueError("Expected a VoiceDesign checkpoint")
        loaded = time.perf_counter()
        parts = model.generate(text=TRANSCRIPT, instruct=DESCRIPTION, lang_code="English",
                               stream=False, max_tokens=350, verbose=False)
        audio = np.concatenate([np.asarray(p.audio, dtype=np.float32).reshape(-1) for p in parts])
        if not np.isfinite(audio).all() or audio.size < SAMPLE_RATE:
            raise ValueError("VoiceDesign returned invalid audio")
        REFERENCE.parent.mkdir(exist_ok=True)
        sf.write(REFERENCE, audio, SAMPLE_RATE, subtype="PCM_16")
        elapsed = time.perf_counter() - loaded
        report = dict(transcript=TRANSCRIPT, description=DESCRIPTION, seed=1477,
                      sha256=hashlib.sha256(REFERENCE.read_bytes()).hexdigest(),
                      model_load_s=round(loaded-start, 3), **summary(audio, REFERENCE, elapsed, elapsed, []))
    elif args.action == "similarity":
        engine = SignatureVoice(args.model)
        def embedding(wave):
            vector = np.asarray(engine.model.extract_speaker_embedding(wave), dtype=np.float32).ravel()
            return vector / np.linalg.norm(vector)
        anchor = embedding(engine.reference)
        scores = {}
        for name in SAMPLES:
            audio = load_audio(str(args.output / (name + ".wav")), sample_rate=SAMPLE_RATE)
            scores[name] = round(float(np.dot(anchor, embedding(audio))), 4)
        report = dict(method="Qwen Base speaker-encoder cosine to fixed reference", scores=scores)
    else:
        engine = SignatureVoice(args.model)
        report = dict(model_load_s=round(time.perf_counter()-start, 3), samples=[])
        for name, text in SAMPLES.items():
            began = time.perf_counter()
            times, pieces = [], []
            for chunk in engine.chunks(text):
                times.append(time.perf_counter())
                pieces.append(chunk)
            audio = np.frombuffer(b"".join(pieces), dtype="<i2").astype(np.float32) / 32768
            path = args.output / (name + ".wav")
            sf.write(path, audio, SAMPLE_RATE, subtype="PCM_16")
            report["samples"].append(dict(text=text, chunks=len(times), **summary(
                audio, path, times[-1]-began, times[0]-began, np.diff(times))))
    result = json.dumps(report, indent=2, ensure_ascii=False)
    (args.output / (args.action + ".json")).write_text(result + "\n")
    print(result)


if __name__ == "__main__":
    main()
