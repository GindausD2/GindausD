#!/bin/bash
# Only disposable simulators are used here. No screenshots of a user's simulator.
set -euo pipefail
cd "$(dirname "$0")/.."
profile="$1"
case "$profile" in iphone|duo) ;; *) exit 2 ;; esac
out="$PWD/build/IslandEvidence"
mkdir -p "$out"
choice=$(xcrun simctl list -j | python3 -c '
import json,sys
inventory = json.load(sys.stdin)
names = ["iPhone Duo"] if sys.argv[1] == "duo" else ["iPhone 16", "iPhone 17", "iPhone 16 Pro", "iPhone 17 Pro"]
options = []
for runtime in inventory["runtimes"]:
    rid = runtime["identifier"]
    if not runtime.get("isAvailable") or ".iOS-" not in rid: continue
    devices = runtime.get("supportedDeviceTypes", []) + inventory["devices"].get(rid, [])
    for device in devices:
        name = device.get("name")
        kind = device.get("deviceTypeIdentifier") or device.get("identifier")
        if name in names and kind:
            duo_preference = 0 if sys.argv[1] != "duo" or rid.endswith("-27-1") else 1
            options.append((duo_preference, names.index(name), tuple(-int(n) for n in runtime["version"].split(".")), rid, kind))
if options:
    print(*min(options)[-2:])
' "$profile")
if [[ -z "$choice" ]]; then
  if [[ "$profile" == duo ]]; then
    echo "::warning::Skipped Duo system capture. The runner has no compatible Duo runtime." | tee "$out/skipped.txt"
    exit 0
  fi
  echo "::error::No supported standard iPhone simulator runtime."
  exit 1
fi
read -r runtime device <<<"$choice"
[[ "$runtime" == com.apple.CoreSimulator.SimRuntime.iOS-* &&
   "$device" == com.apple.CoreSimulator.SimDeviceType.iPhone* &&
   "$device" != *" "* ]] || { echo "::error::Invalid simulator selection."; exit 1; }
echo "$profile $runtime $device" | tee "$out/runtime.txt"
udid=$(xcrun simctl create "MaxIslandTest-$profile-$$" "$device" "$runtime")
cleanup() {
  xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
  xcrun simctl delete "$udid" || true
}
trap cleanup EXIT
xcrun simctl bootstatus "$udid" -b
build=(xcodebuild -quiet -project Max.xcodeproj -configuration Debug -destination "platform=iOS Simulator,id=$udid"
       -derivedDataPath build -parallel-testing-enabled NO -test-timeouts-enabled YES
       -default-test-execution-time-allowance 150 CODE_SIGNING_ALLOWED=NO)
fail=0
# Run the system interaction on a clean install before starting the test host.
# Its notification dialog can obscure SpringBoard on an unattended device.
app="$PWD/build/Build/Products/Debug-iphonesimulator/Max.app"
if [[ ! -d "$app" ]]; then "${build[@]}" -scheme MaxIslandScreenshots build-for-testing; fi
xcrun simctl install "$udid" "$app"
container=$(xcrun simctl get_app_container "$udid" com.gindausd.max data)
# Verify ActivityKit independently from visibility. The system decides whether
# the app appears. Save both initial and settled frames for manual inspection.
marker="$container/Library/Caches/max-duo-activity-state"
xcrun simctl launch "$udid" com.apple.Preferences
sleep 3
xcrun simctl launch --terminate-running-process "$udid" com.gindausd.max --duo-island-screenshot
for attempt in {1..45}; do
  if [[ -s "$marker" ]]; then break; fi
  sleep 1
done
state=$(cat "$marker" 2>/dev/null || echo unavailable)
echo "ActivityKit state: $state" | tee "$out/state.txt"
if [[ "$state" != active:listening ]]; then
  echo "::error::No confirmed active listening state."
  fail=1
fi
xcrun simctl launch "$udid" com.apple.Preferences
capture() {
  if [[ "$profile" == duo ]]; then
    xcrun simctl io "$udid" screenshot --display=1 "$out/$1.png" && return
  fi
  xcrun simctl io "$udid" screenshot "$out/$1.png"
}
sleep 3
capture System-Initial
sleep 7
capture System-Compact
sleep 10
capture System-Settled
if ! TEST_RUNNER_MAX_ISLAND_CAPTURE_STATE="$state" "${build[@]}" -scheme MaxIslandScreenshots -only-testing:MaxIslandSurfaceTests \
    -resultBundlePath build/Surfaces.xcresult test; then
  echo "::warning::System gesture capture unavailable. Check the component renders and ActivityKit state separately."
fi
xcrun xcresulttool export attachments --path build/Surfaces.xcresult --output-path "$out/Gestures" || \
  echo "::warning::No gesture screenshots exported."
xcrun xcresulttool get test-results summary --path build/Surfaces.xcresult >"$out/Surfaces.json" || true
xcrun xcresulttool get test-results tests --path build/Surfaces.xcresult >"$out/SurfaceTests.json" || true
xcrun simctl uninstall "$udid" com.gindausd.max
"${build[@]}" -scheme MaxIslandScreenshots -only-testing:MaxIslandSnapshotTests \
  -resultBundlePath build/Regions.xcresult test || fail=1
container=$(xcrun simctl get_app_container "$udid" com.gindausd.max data)
renders="$container/Library/Caches/MaxIslandTestRenders"
if [[ -d "$renders" ]]; then cp -R "$renders" "$out/Components"; fi
if [[ ! -s "$renders/Test-Listening.png" || ! -s "$renders/Test-Directions-Test-Map.png" ]]; then
  echo "::error::Missing component renders. Exporting test attachments for diagnosis."
  xcrun xcresulttool export attachments --path build/Regions.xcresult --output-path "$out/Attachments" || true
  fail=1
fi
xcrun xcresulttool get test-results summary --path build/Regions.xcresult | tee "$out/Regions.json" || fail=1
exit "$fail"
