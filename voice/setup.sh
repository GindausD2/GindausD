#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
if [[ "$(uname -s)/$(uname -m)" != "Darwin/arm64" ]]; then
  echo "The bundled inference worker requires Apple Silicon and Metal." >&2
  exit 1
fi
voice_runtime="${MAX_VOICE_RUNTIME_DIR:-$PWD/.runtime}"
mkdir -p "$voice_runtime"
if command -v uv >/dev/null; then
  uv venv --allow-existing --python 3.11 "$voice_runtime/venv"
  uv pip install --python "$voice_runtime/venv/bin/python" -r requirements.txt
else
  python3.11 -m venv "$voice_runtime/venv"
  "$voice_runtime/venv/bin/python" -m pip install -r requirements.txt
fi
"$voice_runtime/venv/bin/python" - "$voice_runtime" <<'PY'
from pathlib import Path
import sys
import mlx.core as mx
from huggingface_hub import snapshot_download

root = Path(sys.argv[1]).resolve()
print("MLX device", mx.default_device())
for name, repo, revision in [
    ("VoiceDesign", "Qwen/Qwen3-TTS-12Hz-1.7B-VoiceDesign", "5ecdb67327fd37bb2e042aab12ff7391903235d3"),
    ("Base-4bit", "mlx-community/Qwen3-TTS-12Hz-1.7B-Base-4bit", "37e955a1deb861c088ae5f3a67043185f3d1a60c"),
]:
    snapshot_download(repo, revision=revision, local_dir=root / "models" / name)
PY
