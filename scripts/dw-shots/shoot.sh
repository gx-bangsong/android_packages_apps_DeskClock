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
# Google services keep the UI busy, so uiautomator needs a longer idle timeout on
# this image than the alarm matrix uses.
export UI_DUMP_TIMEOUT=90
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

# 2. Bedtime mode, reached through the Settings search box: more reliable than
#    scrolling the settings list, and it works with any label the build uses.
dump_texts() { # <slug>
    adb exec-out uiautomator dump /dev/tty 2>/dev/null | sed -n '/<?xml/,$p' \
        | grep -oE 'text="[^"]+"' | sed 's/text="//;s/"$//' | grep -v '^$' | head -40 \
        > "$OUT/$1.txt" 2>/dev/null || true
    echo "texts($1): $(tr '\n' '|' < "$OUT/$1.txt" 2>/dev/null)"
}

tap_text() { python3 "$UI" tap --contains "$1" --timeout 6 --no-scroll; }

# Coordinate taps, used when uiautomator cannot produce a dump at all.
tap_xy() { adb shell input tap "$1" "$2" >/dev/null 2>&1; }
scroll_to_bottom() {
    for _ in $(seq 1 "${2:-8}"); do
        adb shell input swipe 540 "${1:-1800}" 540 420 200
        sleep 1
    done
}

# Digital Wellbeing may show a one-time consent/onboarding page.
dismiss_onboarding() {
    local label
    for label in "Get started" "Next" "Continue" "I agree" "Allow" "Got it" "Turn on"; do
        if tap_text "$label"; then
            note "dismissed onboarding step \"$label\""
            sleep 3
        fi
    done
}

note "opening Settings and searching for bedtime"
adb shell am start -a android.settings.SETTINGS >/dev/null 2>&1 || true
sleep 5
shot "system_settings"
dump_texts "system_settings"

if tap_text "Search settings" || tap_text "search_bar" || tap_xy 540 600; then
    sleep 3
    adb shell input text "bedtime" >/dev/null 2>&1 || true
    sleep 4
    shot "settings_search"
    dump_texts "settings_search"
    # The top result is the bedtime settings entry.
    tap_text "Bedtime" || true
    sleep 8
    dismiss_onboarding
    shot "bedtime_mode"
    dump_texts "bedtime_mode"
fi

# Fallback: the Digital Wellbeing dashboard reached from the settings list.
if ! grep -qiE "bedtime|sleep|wind down" "$OUT/bedtime_mode.txt" 2>/dev/null; then
    note "search did not land on bedtime mode; scrolling the settings list"
    scroll_to_bottom 2000 12
    tap_text "Digital Wellbeing" || true
    sleep 6
    dismiss_onboarding
    shot "digital_wellbeing"
    dump_texts "digital_wellbeing"
    tap_text "Bedtime" || true
    sleep 6
    shot "bedtime_mode_fallback"
    dump_texts "bedtime_mode_fallback"
fi

# 3. The schedule editor: the start/end times and weekday selector are the part
#    that is a reference for workday alarm settings.
for label in "Based on schedule" "Schedule" "Bedtime routine" "Custom"; do
    if tap_text "$label"; then
        note "opened schedule via \"$label\""
        sleep 5
        shot "bedtime_schedule"
        dump_texts "bedtime_schedule"
        break
    fi
done

echo "=== captured $(ls "$OUT"/*.png 2>/dev/null | wc -l) screenshots in $OUT ==="
ls -l "$OUT" || true
