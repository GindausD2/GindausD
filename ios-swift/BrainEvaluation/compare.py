"""Run only synthetic fixtures. Never initiate network calls or upload user information."""
import argparse
import json
import pathlib
import subprocess
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
KEYS = ("recall", "learning", "correction", "continuity", "execution")
parser = argparse.ArgumentParser()
parser.add_argument("--trials", type=int, default=20)
parser.add_argument("--observations", type=pathlib.Path)
args = parser.parse_args()
if not 1 <= args.trials <= 100:
    parser.error("choose 1–100 trials")
rows = []
with tempfile.TemporaryDirectory() as work:
    binary = pathlib.Path(work, "MaxStudy")
    subprocess.run(["swiftc", "-O", *sorted((ROOT/"Sources/MaxBrain").glob("*.swift")),
                    ROOT/"BrainEvaluation/main.swift", "-o", binary], check=True)
    for seed in range(args.trials):
        with tempfile.TemporaryDirectory(dir=work) as root:
            def invoke(stage):
                return json.loads(subprocess.check_output([binary, stage, root, str(seed)]))
            invoke("teach")
            scores = {**invoke("recall"), **invoke("verify")}
            assert set(scores) == set(KEYS)
            rows.append(scores)
            if seed == 0:
                timing = invoke("time")
out = {"trials": args.trials, "max_core": {k:sum(r[k] for r in rows) for k in KEYS},
       "timing_100_runs_500_sources_local_only": timing,
       "ChatGPT": None, "Grok": None}
if args.observations:
    observed = json.loads(args.observations.read_text())
    for system in ("ChatGPT","Grok"):
        if system not in observed:
            continue
        records = observed[system]
        if len(records) != args.trials or {r["seed"] for r in records} != set(range(args.trials)):
            raise ValueError("Require one complete observed run per fixture")
        for row in records:
            if not all(row.get(k) for k in ("model","date","settings","evidence")):
                raise ValueError("Missing provenance")
            if not all(type(row.get(k)) is bool for k in KEYS):
                raise ValueError("Unmeasured scenarios cannot be scored")
        out[system] = {k:sum(r[k] for r in records) for k in KEYS}
print(json.dumps(out, indent=2, sort_keys=True))
