#!/usr/bin/env bash
# Only run from CI on a clean, disposable Android emulator.
set -euo pipefail
cd "$(dirname "$0")/.."
test "$(adb shell getprop ro.kernel.qemu | tr -d '\r')" = 1
app=com.gindausd.max.brainpreview
if adb shell pm path "$app" | grep -q '^package:'; then
    echo "Use an empty emulator. An installed preview was detected."
    exit 1
fi
adb install app/build/outputs/apk/debug/app-debug.apk
adb install app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk
run_stage() {
    local name="$1" phase="$2"
    adb shell am force-stop "$app"
    adb shell am instrument -w -e class "com.gindausd.max.brain.$name" -e maxStage "$phase" \
        "$app.test/androidx.test.runner.AndroidJUnitRunner" | tee "$phase.txt"
    grep -Eq 'OK \(1 test\)' "$phase.txt"
    if grep -Eq 'INSTRUMENTATION_FAILED|FAILURES|[[:space:]]I$|AssumptionViolated' "$phase.txt"; then exit 1; fi
}
run_stage PersistenceTest isolated
adb shell pm grant "$app" android.permission.POST_NOTIFICATIONS
run_stage ScheduledRunTest scheduled
for phase in teach recall correct verify fact factRecall task taskRecall importCode verifyCode; do run_stage ColdStartTest "$phase"; done
