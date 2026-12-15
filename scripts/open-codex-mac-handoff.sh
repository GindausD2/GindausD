#!/usr/bin/env bash
set -euo pipefail

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "$(uname -s)" != Darwin ]]; then
    echo "Run this launcher on the Mac you will use to build and test Max." >&2
    exit 1
fi
if ! git -C "$repo_dir" rev-parse --show-toplevel >/dev/null 2>&1; then
    echo "Run from a Git checkout of the Max repository so Codex can inspect history and verify changes." >&2
    exit 1
fi
if ! command -v codex >/dev/null 2>&1; then
    echo "Install the official Codex CLI and sign in on this Mac, then run this launcher again." >&2
    exit 1
fi

handoff="$(cat "$repo_dir/docs/MAX_MAC_CODEX_HANDOFF.md")"
exec codex --cd "$repo_dir" --sandbox workspace-write --ask-for-approval on-request "$handoff"
