"""Local, reference-free transcription of the saved clips, compared to their scripts."""

import argparse
import json
import re
from pathlib import Path

from faster_whisper import WhisperModel


def words(text):
    return re.findall(r"[a-z]+(?:'[a-z]+)?", text.lower().replace("’", "'"))


def errors(expected, actual):
    costs = list(range(len(actual) + 1))
    for index, word in enumerate(expected, 1):
        next_costs = [index]
        for column, heard in enumerate(actual, 1):
            next_costs.append(min(costs[column] + 1, next_costs[-1] + 1,
                                  costs[column - 1] + (word != heard)))
        costs = next_costs
    return costs[-1]


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("whisper_model", type=Path)
    args = parser.parse_args()
    voice = Path(__file__).parent
    review = voice / "review"
    model = WhisperModel(str(args.whisper_model), device="cpu", compute_type="int8",
                         cpu_threads=4, local_files_only=True)
    reference = json.loads((review / "design.json").read_text())
    samples = json.loads((review / "samples.json").read_text())["samples"]
    inputs = [(voice/"reference"/reference["file"], reference["transcript"])]
    inputs.extend((review/sample["file"], sample["text"]) for sample in samples)
    report = []
    for path, expected in inputs:
        segments, _ = model.transcribe(str(path), language="en", temperature=0, beam_size=5,
                                       condition_on_previous_text=False, vad_filter=False)
        heard = " ".join(segment.text.strip() for segment in segments)
        count = errors(words(expected), words(heard))
        report.append(dict(file=path.name, transcript=heard, word_errors=count,
                           expected_words=len(words(expected))))
    (review / "intelligibility.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report, indent=2))
