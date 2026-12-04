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

# Taps the first node whose text contains the given string, using the dump that
# was just saved. ui.py re-dumps on every selector, and on this image a dump takes
# up to a minute, so that is only used as a fallback.
tap_from_dump() { # <slug> <text> [occurrence]
    local slug="$1" needle="$2" which="${3:-0}" coords path
    # shot() prefixes every file with a step number, so match the newest one.
    path=$(ls -t "$OUT"/*_"$slug".xml 2>/dev/null | head -1)
    [ -n "$path" ] || { echo "no dump for $slug"; return 1; }
    coords=$(python3 - "$path" "$needle" "$which" <<'PYEOF'
import sys
import xml.etree.ElementTree as ET
path, needle, which = sys.argv[1], sys.argv[2], int(sys.argv[3])
data = open(path, encoding="utf-8", errors="replace").read()
end = data.find("</hierarchy>")
if end < 0:
    sys.exit(1)
root = ET.fromstring(data[:end + len("</hierarchy>")])
hits = [n for n in root.iter("node")
        if needle in (n.get("text") or "") or needle in (n.get("content-desc") or "")]
if which >= len(hits):
    which = 0
if not hits:
    sys.exit(1)
x1, y1, x2, y2 = (int(v) for v in hits[which].get("bounds").replace("][", ",").strip("[]").split(","))
print((x1 + x2) // 2, (y1 + y2) // 2)
PYEOF
    ) || return 1
    echo "tapping \"$needle\" (from $slug) at $coords"
    tap_xy $coords
}
scroll_to_bottom() {
    for _ in $(seq 1 "${2:-8}"); do
        adb shell input swipe 540 "${1:-1800}" 540 420 200
        sleep 1
    done
}

# Digital Wellbeing shows a one-time onboarding ("Sleep better with Bedtime mode").
# It is walked with Next until the settings screen appears.
walk_onboarding() { # <slug> [max-steps]
    local slug="$1" steps="${2:-5}" i
    for i in $(seq 1 "$steps"); do
        if ! grep -qiE "next|get started|continue|turn on" "$OUT/$slug.txt" 2>/dev/null; then
            return 0
        fi
        tap_from_dump "$slug" "Next" 0 \
            || tap_from_dump "$slug" "Get started" 0 \
            || tap_from_dump "$slug" "Continue" 0 \
            || return 0
        sleep 6
        shot "onboarding_$i"
        dump_texts "onboarding_$i"
        slug="onboarding_$i"
    done
}

tap_text() { python3 "$UI" tap --contains "$1" --timeout 6 --no-scroll; }

# Coordinate taps, used when uiautomator cannot produce a dump at all.
tap_xy() { adb shell input tap "$1" "$2" >/dev/null 2>&1; }

# Taps the first node whose text contains the given string, using the dump that
# was just saved. ui.py re-dumps on every selector, and on this image a dump takes
# up to a minute, so that is only used as a fallback.
tap_from_dump() { # <slug> <text> [occurrence]
    local slug="$1" needle="$2" which="${3:-0}" coords path
    # shot() prefixes every file with a step number, so match the newest one.
    path=$(ls -t "$OUT"/*_"$slug".xml 2>/dev/null | head -1)
    [ -n "$path" ] || { echo "no dump for $slug"; return 1; }
    coords=$(python3 - "$path" "$needle" "$which" <<'PYEOF'
import sys
import xml.etree.ElementTree as ET
path, needle, which = sys.argv[1], sys.argv[2], int(sys.argv[3])
data = open(path, encoding="utf-8", errors="replace").read()
end = data.find("</hierarchy>")
if end < 0:
    sys.exit(1)
root = ET.fromstring(data[:end + len("</hierarchy>")])
hits = [n for n in root.iter("node")
        if needle in (n.get("text") or "") or needle in (n.get("content-desc") or "")]
if which >= len(hits):
    which = 0
if not hits:
    sys.exit(1)
x1, y1, x2, y2 = (int(v) for v in hits[which].get("bounds").replace("][", ",").strip("[]").split(","))
print((x1 + x2) // 2, (y1 + y2) // 2)
PYEOF
    ) || return 1
    echo "tapping \"$needle\" (from $slug) at $coords"
    tap_xy $coords
}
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

# Digital Wellbeing publishes a launcher activity; starting it directly avoids the
# whole Settings list. Its dashboard then lists "Bedtime mode".
note "launching the Digital Wellbeing dashboard"
for activity in .settings.LauncherActivity .settings.TopLevelSettingsActivity \
        .dashboard.DashboardSettingsActivity; do
    if adb shell am start -n "com.google.android.apps.wellbeing/$activity" 2>&1 \
            | grep -qi "Error"; then
        continue
    fi
    sleep 10
    shot "wellbeing"
    dump_texts "wellbeing"
    if grep -qi "bedtime\|sleep" "$OUT/wellbeing.txt" 2>/dev/null; then
        note "dashboard open via $activity"
        break
    fi
done

# Open the bedtime mode screen from the dashboard.
if grep -qi "bedtime" "$OUT/wellbeing.txt" 2>/dev/null; then
    tap_from_dump "wellbeing" "Bedtime" 0 || true
    sleep 8
    shot "bedtime_mode"
    dump_texts "bedtime_mode"
    walk_onboarding "bedtime_mode" 4
    shot "bedtime_mode_settings"
    dump_texts "bedtime_mode_settings"
fi

if grep -qi "bedtime" "$OUT/bedtime_mode.txt" 2>/dev/null; then
    note "bedtime mode already open; skipping the settings search"
    SEARCH_DONE=1
fi
note "opening Settings and searching for bedtime"
[ "${SEARCH_DONE:-0}" = "1" ] || adb shell am start -a android.settings.SETTINGS >/dev/null 2>&1 || true
sleep 5
shot "system_settings"
dump_texts "system_settings"

# The search entry is a content-desc node, so the dump is taken first and the tap
# is computed from it.
if [ "${SEARCH_DONE:-0}" = "1" ]; then
    :
elif tap_text "Search settings" || tap_text "search_bar" || tap_xy 540 600; then
    sleep 3
    adb shell input text "bedtime" >/dev/null 2>&1 || true
    sleep 4
    shot "settings_search"
    dump_texts "settings_search"
    # Results are titled "Bedtime mode" with the path as the summary line.
    tap_from_dump "settings_search" "Bedtime mode" 0 || true
    sleep 8
    shot "bedtime_mode"
    dump_texts "bedtime_mode"
    walk_onboarding "bedtime_mode" 4
    shot "bedtime_mode_settings"
    dump_texts "bedtime_mode_settings"
    # Some builds open a "Screen options at bedtime" page instead.
    if grep -qi "screen options" "$OUT/bedtime_mode.txt" 2>/dev/null; then
        tap_from_dump "bedtime_mode" "Bedtime mode" 0 || true
        sleep 6
        shot "bedtime_mode_options"
        dump_texts "bedtime_mode_options"
    fi
fi

# Fallback: the Digital Wellbeing dashboard reached from the settings list.
if ! grep -qiE "bedtime|sleep|wind down" "$OUT/bedtime_mode.txt" 2>/dev/null; then
    note "search did not land on bedtime mode; navigating the settings list"
    # Back out of the search results only - do not leave Settings entirely.
    adb shell am start -a android.settings.SETTINGS >/dev/null 2>&1 || true
    sleep 4
    scroll_to_bottom 2000 12
    shot "settings_bottom"
    dump_texts "settings_bottom"
    tap_from_dump "settings_bottom" "Digital Wellbeing" 0 || tap_text "Digital Wellbeing" || true
    sleep 6
    shot "digital_wellbeing"
    dump_texts "digital_wellbeing"
    tap_from_dump "digital_wellbeing" "Bedtime" 0 || true
    sleep 6
    shot "bedtime_mode_fallback"
    dump_texts "bedtime_mode_fallback"
fi

# 3. The schedule editor: the start/end times and weekday selector are the part
#    that is a reference for workday alarm settings.
for label in "Based on schedule" "Schedule" "Bedtime routine" "Custom"; do
    if tap_from_dump "bedtime_mode_settings" "$label" 0 || tap_text "$label"; then
        note "opened schedule via \"$label\""
        sleep 5
        shot "bedtime_schedule"
        dump_texts "bedtime_schedule"
        break
    fi
done

echo "=== captured $(ls "$OUT"/*.png 2>/dev/null | wc -l) screenshots in $OUT ==="
ls -l "$OUT" || true
