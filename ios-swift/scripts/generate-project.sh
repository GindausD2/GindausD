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

printf 'Generating Max.xcodeproj from %s\n' "$selected_spec"
xcodegen generate --spec "$selected_spec"
