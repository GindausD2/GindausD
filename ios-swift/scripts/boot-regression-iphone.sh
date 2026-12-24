#!/bin/bash
# Run only on the disposable CI host. Starting CoreSimulator first avoids
# the cold destination lookup returning just the generic platform.
set -euo pipefail
for attempt in 1 2 3; do
  if phone=$(xcrun simctl list -j devices available | python3 -c '
import json, re, sys, uuid
inventory = json.load(sys.stdin)["devices"]
options = []
for runtime, devices in inventory.items():
    match = re.fullmatch(r"com\.apple\.CoreSimulator\.SimRuntime\.iOS-(\d+(?:-\d+)*)", runtime)
    if not match:
        continue
    version = tuple(map(int, match[1].split("-")))
    if version < (18,):
        continue
    for device in devices:
        if device.get("isAvailable") and device.get("deviceTypeIdentifier") == "com.apple.CoreSimulator.SimDeviceType.iPhone-16":
            # xcodebuild matches the identifier as a case-sensitive string.
            # Validate it without lowercasing the value returned by simctl.
            identifier = device["udid"]
            if str(uuid.UUID(identifier)) == identifier.lower():
                options.append((version, identifier))
if not options:
    sys.exit("No available iPhone 16 simulator")
print(max(options)[1])
'); then
    xcrun simctl bootstatus "$phone" -b >&2
    printf '%s\n' "$phone"
    exit 0
  fi
  if [[ $attempt != 3 ]]; then sleep 5; fi
done
xcrun simctl list devices available >&2
exit 1
