"""The private worker synthesizes one original, versioned voice."""

from pathlib import Path

import mlx.core as mx
import numpy as np
from mlx_audio.tts.utils import load_model
from mlx_audio.utils import load_audio


REFERENCE = Path(__file__).parent / "reference" / "max-v1.wav"
TRANSCRIPT = "Hey, I'm Max. Take a breath. We have a little time, and I think we can figure this out together."
DESCRIPTION = (
    "An original young adult masculine voice, conversational American English. "
    "A warm mid-low register with a little brightness in the vowels, gentle consonants, "
    "clear diction and an easy smile. Sound attentive, curious and quietly confident. "
    "Use a small natural breath between thoughts. Vary the pace and let the final words settle."
)
SAMPLE_RATE = 24_000
MAX_SAMPLES = SAMPLE_RATE * 90


class SignatureVoice:
    def __init__(self, model_path, reference=REFERENCE):
        self.model = load_model(Path(model_path))
        if self.model.config.tts_model_type != "base" or self.model.sample_rate != SAMPLE_RATE:
            raise ValueError("Expected the 24 kHz Qwen3-TTS Base checkpoint")
        self.reference = load_audio(str(reference), sample_rate=SAMPLE_RATE)
        mx.eval(self.reference)

    def chunks(self, text):
        results = self.model.generate(
            text=" ".join(text.split()), ref_audio=self.reference, ref_text=TRANSCRIPT,
            lang_code="English", stream=True, streaming_interval=0.32,
            max_tokens=1125, verbose=False,
        )
        samples = 0
        try:
            for part in results:
                audio = np.asarray(part.audio, dtype=np.float32).reshape(-1)
                if not audio.size:
                    continue
                samples += audio.size
                if samples > MAX_SAMPLES or not np.isfinite(audio).all():
                    raise ValueError("Invalid audio from voice engine")
                yield np.rint(np.clip(audio, -1, 1) * 32767).astype("<i2").tobytes()
            if not samples:
                raise ValueError("No audio from voice engine")
        finally:
            results.close()
            # MLX Audio keeps decoder state between chunks. A cancelled utterance
            # exits before its normal end-of-stream cleanup.
            self.model.speech_tokenizer.decoder.reset_streaming_state()
