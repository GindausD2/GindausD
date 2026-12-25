#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
selected_spec=project.yml
ios_sdk=$(xcrun --sdk iphoneos --show-sdk-version 2>/dev/null || true)
mac_sdk=$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || true)

if [[ "$ios_sdk" =~ ^([0-9]+)\. ]] && (( BASH_REMATCH[1] >= 27 )); then
  selected_spec=project-ios-27.yml
fi
if [[ "$mac_sdk" =~ ^([0-9]+)\.([0-9]+) ]] &&
   (( BASH_REMATCH[1] > 27 || (BASH_REMATCH[1] == 27 && BASH_REMATCH[2] >= 3) )); then
  selected_spec=project-mac-live.yml
fi

if [[ "${1:-}" == ios-app-store ]]; then
  if [[ ! "$ios_sdk" =~ ^([0-9]+)\.([0-9]+) ]] ||
     (( BASH_REMATCH[1] < 27 || (BASH_REMATCH[1] == 27 && BASH_REMATCH[2] < 1) )); then
    echo "The App Store target needs Xcode with the iOS 27.1 SDK or later." >&2
    exit 1
  fi
  selected_spec=project-app-store.yml
fi

printf 'Generating Max.xcodeproj from %s\n' "$selected_spec"
xcodegen generate --spec "$selected_spec"

# Keep the optional local Codex WebSocket exception out of release builds.
# Derive this file from the selected spec to preserve SDK-specific entries.
python3 - <<'PY'
import pathlib, plistlib
folder = pathlib.Path("Configuration")
info = plistlib.loads((folder / "MaxMac-Info.plist").read_bytes())
ats = info.setdefault("NSAppTransportSecurity", {})
ats.setdefault("NSExceptionDomains", {})["127.0.0.1"] = {
    "NSExceptionAllowsInsecureHTTPLoads": True
}
(folder / "MaxMac-Debug-Info.plist").write_bytes(plistlib.dumps(info))
PY
