#!/bin/bash
# Run explicitly on the Max signing Mac. Uploads to Apple, never submits for review.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# != 1 || ! "$1" =~ ^[1-9][0-9]*$ ]]; then
  echo "Usage: bash ios-swift/scripts/upload-app-store.sh BUILD_NUMBER" >&2
  exit 2
fi
for tool in xcodebuild xcodegen python3 codesign; do
  command -v "$tool" >/dev/null || { echo "Missing $tool on this Mac." >&2; exit 1; }
done
export MAX_BUILD_NUMBER="$1"
export MAX_APPLE_TEAM_ID=56ZT72AZ82
out="$PWD/build/app-store/Max-$MAX_BUILD_NUMBER"
if [[ ! -e Configuration/Public.xcconfig ]]; then
  cp -n Configuration/Public.supabase.example.xcconfig Configuration/Public.xcconfig
fi
bash scripts/archive-beta.sh ios-app-store
python3 - "$out/Upload.plist" <<'PY'
import os, plistlib, sys
with open(sys.argv[1], "wb") as target:
    plistlib.dump({
        "method": "app-store-connect",
        "destination": "upload",
        "teamID": os.environ["MAX_APPLE_TEAM_ID"],
        "signingStyle": "automatic",
        "manageAppVersionAndBuildNumber": False,
        "testFlightInternalTestingOnly": False,
        "uploadSymbols": True,
    }, target)
PY
xcodebuild -exportArchive -archivePath "$out/Max.xcarchive" \
  -exportPath "$out/Export" -exportOptionsPlist "$out/Upload.plist" -allowProvisioningUpdates
echo "Check processing of Max build $MAX_BUILD_NUMBER in TestFlight before assigning it or submitting it for review."
