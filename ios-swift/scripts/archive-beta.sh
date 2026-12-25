#!/bin/bash
set -euo pipefail

# Creates local signed archives. Upload separately through Xcode Organizer.
project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_root"

distribution=internal-beta
voice_preview=NO
case "${1:-ios}" in
  ios) scheme=Max; destination='generic/platform=iOS' ;;
  ios-qwen-preview) scheme=Max; destination='generic/platform=iOS'; voice_preview=YES ;;
  ios-app-store) scheme=Max; destination='generic/platform=iOS'; distribution=app-store ;;
  watchos) scheme=MaxWatch; destination='generic/platform=watchOS' ;;
  macos) scheme=MaxMac; destination='generic/platform=macOS' ;;
  *) echo "Usage: $0 [ios|ios-qwen-preview|ios-app-store|watchos|macos]"; exit 2 ;;
esac
if [[ $# -gt 1 ]]; then echo "Usage: $0 [ios|ios-qwen-preview|ios-app-store|watchos|macos]"; exit 2; fi

for tool in xcodebuild xcodegen python3 codesign; do
  command -v "$tool" >/dev/null || { echo "Install $tool on your Mac first."; exit 1; }
done
test -f Configuration/Public.xcconfig || { echo "Configure Public.xcconfig first; see docs/APPLE_DEVICES_V1.md."; exit 1; }
: "${MAX_APPLE_TEAM_ID:?Set MAX_APPLE_TEAM_ID to your Apple Developer team ID}"
: "${MAX_BUILD_NUMBER:?Set MAX_BUILD_NUMBER to an unused TestFlight build number for this app version}"
[[ "$MAX_APPLE_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]] || { echo "The Apple team ID must contain 10 capital letters or digits."; exit 1; }
if [[ "$distribution" == app-store && "$MAX_APPLE_TEAM_ID" != 56ZT72AZ82 ]]; then
  echo "This release requires the Max App Store team." >&2
  exit 1
fi
[[ "$MAX_BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]] || { echo "The TestFlight build number must be a positive integer."; exit 1; }

output="$project_root/build/$distribution/$scheme-$MAX_BUILD_NUMBER"
archive="$output/$scheme.xcarchive"
[[ ! -e "$archive" ]] || { echo "This archive already exists: $archive"; exit 1; }
mkdir -p "$output"
bash scripts/generate-project.sh "${1:-ios}"
xcodebuild -project Max.xcodeproj -scheme "$scheme" -configuration Release \
  -destination "$destination" -archivePath "$archive" \
  DEVELOPMENT_TEAM="$MAX_APPLE_TEAM_ID" CURRENT_PROJECT_VERSION="$MAX_BUILD_NUMBER" \
  MAX_QWEN_VOICE_PREVIEW="$voice_preview" \
  -allowProvisioningUpdates archive

python3 scripts/verify_beta_archive.py "$archive" "$scheme" "$MAX_BUILD_NUMBER" --distribution "$distribution"
if [[ "$distribution" == app-store ]]; then
  python3 scripts/verify_bundle.py "$archive/Products/Applications/Max.app"
fi
codesign --verify --deep --strict "$archive/Products/Applications/$scheme.app"
echo "Signed archive passed metadata and signature checks: $archive"
if [[ "$distribution" == app-store ]]; then
  echo "Open it in Xcode Organizer and choose the TestFlight & App Store distribution option."
else
  echo "Open it in Xcode Organizer to upload as TestFlight Internal Only."
fi
