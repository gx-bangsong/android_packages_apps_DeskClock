#!/usr/bin/env bash
# Captures the Digital Wellbeing "Bedtime mode" settings screens from an emulator.
#
# Digital Wellbeing is a Google app, so this runs on a google_apis_playstore image
# rather than the aosp_atd image used by the alarm matrix. The screenshots are the
# UI reference for the workday/holiday alarm option design.
#
# Usage: bash scripts/dw-shots/shoot.sh <output-dir>
#
# Every step is best effort and always leaves a numbered screenshot behind, so a
# partial run still documents what the emulator actually shows.
set -u

OUT="${1:-/tmp/dw-shots}"
UI="$(dirname "$0")/../alarm-test/ui.py"
mkdir -p "$OUT"
# Everything the capture does is also written next to the screenshots, so a run
# that cannot reach the app still explains why.
exec > >(tee "$OUT/capture.log") 2>&1

step=0
shot() { # <slug>
    step=$((step + 1))
    local name
    name="$(printf '%02d_%s' "$step" "$1")"
    adb exec-out screencap -p > "$OUT/$name.png" 2>/dev/null || true
    adb exec-out uiautomator dump /dev/tty 2>/dev/null \
        | sed -n '/<?xml/,$p' > "$OUT/$name.xml" 2>/dev/null || true
    echo "shot: $name"
}

note() { echo "::notice::dw-shots: $*"; }

# Waits for the emulator to finish booting before touching the UI.
adb wait-for-device
for _ in $(seq 1 60); do
    [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && break
    sleep 2
done
adb shell settings put global window_animation_scale 0
adb shell settings put global transition_animation_scale 0
adb shell settings put global animator_duration_scale 0
sleep 2

echo "=== packages ==="
adb shell pm list packages 2>/dev/null | tr -d '\r' | grep -iE "wellbeing|settings" || true

DW_DUMP="$OUT/dw_activities.txt"
adb shell dumpsys package com.google.android.apps.wellbeing 2>/dev/null | tr -d '\r' \
    > "$DW_DUMP" 2>/dev/null || true
grep -iE "Activity|bedtime" "$DW_DUMP" | head -40 || true

# 1. Home screen, for orientation.
shot "home"

# 2. Digital Wellbeing, straight from its launcher entry.
note "launching Digital Wellbeing"
adb shell monkey -p com.google.android.apps.wellbeing \
    -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1 || true
sleep 6
shot "wellbeing_launch"

# 3. Bedtime mode entry. The label differs by version ("Bedtime mode",
#    "Bedtime routine"), so try both plus a scroll before giving up.
if ! python3 "$UI" tap --contains "Bedtime" --timeout 15; then
    adb shell input swipe 360 1200 360 700 300
    sleep 1
    python3 "$UI" tap --contains "Bedtime" --timeout 15 || true
fi
sleep 4
shot "bedtime_mode"

# 4. "Based on schedule" opens the start/end time and weekday selector - the part
#    that matters as a reference for workday alarm settings.
if python3 "$UI" tap --contains "Based on schedule" --timeout 10; then
    sleep 3
    shot "bedtime_schedule"
    # The weekday row is below the times; scroll a little so it is fully visible.
    adb shell input swipe 360 1100 360 900 300
    sleep 2
    shot "bedtime_schedule_weekdays"
fi

# 5. The same screen reached through Settings, which is how most users get there.
note "opening Settings > Digital Wellbeing"
adb shell am start -a android.settings.SETTINGS >/dev/null 2>&1 || true
sleep 4
shot "system_settings"
if python3 "$UI" tap --contains "Digital Wellbeing" --timeout 10; then
    sleep 4
    shot "settings_digital_wellbeing"
    if python3 "$UI" tap --contains "Bedtime" --timeout 10; then
        sleep 4
        shot "settings_bedtime_mode"
    fi
fi

echo "=== captured $(ls "$OUT"/*.png 2>/dev/null | wc -l) screenshots in $OUT ==="
ls -l "$OUT" || true
