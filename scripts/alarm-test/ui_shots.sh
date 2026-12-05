#!/usr/bin/env bash
# Captures real Pixel 7 UI screenshots of DeskClock's Alarms tab and WorkdayTypeActivity
# (single-card non-shift state, holiday-only dimmed state, and two-card Shift rotation state)
# on a google_apis_playstore image (aosp_atd leaves screencap blank in headless mode).
set -uo pipefail

trap 'rc=$?; if [ "$rc" -ne 0 ]; then echo "::error::ui_shots aborted (rc=$rc, last command: $BASH_COMMAND)"; fi' EXIT

PKG="com.android.deskclock.dev"
APK="${APK:-build/outputs/apk/debug/DeskClock-debug.apk}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOGS="$HERE/logs"
mkdir -p "$LOGS"

export UI_DUMP_TIMEOUT="${UI_DUMP_TIMEOUT:-90}"

note() { echo "[ui-shots] $*"; }
ui() { python3 "$HERE/ui.py" "$@"; }

snap() { # <name>
    adb exec-out screencap -p >"$LOGS/$1.png" 2>/dev/null || true
    note "captured $1.png ($(wc -c < "$LOGS/$1.png" 2>/dev/null || echo 0) bytes)"
}

wait_activity() { # <pattern> <timeout-seconds>
    local deadline=$(( $(date +%s) + $2 ))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        if adb shell dumpsys activity activities 2>/dev/null | tr -d '\r' | grep -iqE "ResumedActivity.*$1|topResumedActivity.*$1"; then
            return 0
        fi
        sleep 1
    done
    return 1
}

main() {
    note "installing $APK"
    adb install -r "$APK" || { echo "::error::ui-shots adb install failed"; exit 1; }
    adb shell pm clear "$PKG" >/dev/null 2>&1 || true
    adb shell pm grant "$PKG" android.permission.POST_NOTIFICATIONS >/dev/null 2>&1 || true
    adb shell cmd appops set "$PKG" SCHEDULE_EXACT_ALARM allow >/dev/null 2>&1 || true

    adb shell settings put global window_animation_scale 0.0 >/dev/null 2>&1 || true
    adb shell settings put global transition_animation_scale 0.0 >/dev/null 2>&1 || true
    adb shell settings put global animator_duration_scale 0.0 >/dev/null 2>&1 || true

    adb shell input keyevent KEYCODE_WAKEUP >/dev/null 2>&1 || true
    adb shell wm dismiss-keyguard >/dev/null 2>&1 || true
    sleep 2

    # Cold-launch directly into Tab.ALARMS so default alarms appear without ticking AnalogClock.
    adb shell am start -a android.intent.action.SHOW_ALARMS -n "$PKG/com.android.deskclock.HandleApiCalls" >/dev/null 2>&1
    sleep 5

    if ! ui exists --rid digital_clock --timeout 90 --no-scroll; then
        snap ui-debug-alarms-fail
        echo "::error::ui-shots: Alarms tab did not render; focus=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -iE 'mCurrentFocus|mFocusedWindow' | tr '\n' '|')"
        exit 1
    fi

    ui tap --rid arrow --timeout 30 --no-scroll || { snap ui-debug-expand-fail; echo "::error::ui-shots: could not expand alarm"; exit 1; }
    sleep 1
    ui exists --rid workday_type_row --timeout 30 || { snap ui-debug-workday-row-fail; echo "::error::ui-shots: workday_type_row missing"; exit 1; }
    snap ui-alarm-expanded

    ui tap --rid workday_type_row --timeout 30 || { echo "::error::ui-shots: could not tap workday_type_row"; exit 1; }
    ui exists --rid workday_type_save --timeout 45 --no-scroll || { snap ui-debug-workday-act-fail; echo "::error::ui-shots: WorkdayTypeActivity did not resume (focus=$(adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -iE 'mCurrentFocus|mFocusedWindow' | tr '\n' '|'))"; exit 1; }
    sleep 1

    # Select Statutory workdays so a non-shift single card with a checked radio is captured.
    ui tap --contains "Statutory workdays" --timeout 30 --no-scroll || true
    sleep 1
    snap ui-workday-type

    audit_out="$(ui audit-workday --expect-holiday false --expect-shift false 2>&1 || true)"
    echo "::notice::ui-shots WorkdayType single-card: $audit_out"

    ui tap --rid workday_ring_on_holiday_row --timeout 30 || { echo "::error::ui-shots: could not tap holiday toggle"; exit 1; }
    sleep 1
    snap ui-workday-holiday

    audit_hol="$(ui audit-workday --expect-holiday true --expect-shift false 2>&1 || true)"
    echo "::notice::ui-shots WorkdayType holiday-on: $audit_hol"

    # Turn off holiday-only, then tap Shift rotation to reveal Card 2 inline on the same page.
    ui tap --rid workday_ring_on_holiday_row --timeout 30 || { echo "::error::ui-shots: could not turn off holiday toggle"; exit 1; }
    ui tap --contains "Shift rotation" --timeout 30 --no-scroll || { echo "::error::ui-shots: could not tap Shift rotation"; exit 1; }
    sleep 1
    snap ui-workday-shift-two-cards

    audit_shift="$(ui audit-workday --expect-holiday false --expect-shift true 2>&1 || true)"
    echo "::notice::ui-shots WorkdayType shift two-card: $audit_shift"

    # Scroll slightly down to verify Daily shift entries inside Card 2 + bottom Save.
    adb shell input swipe 540 1600 540 700 300 >/dev/null 2>&1 || true
    sleep 1
    snap ui-workday-shift-days

    ui tap --rid workday_type_save --timeout 30 --no-scroll || { echo "::error::ui-shots: could not tap Save"; exit 1; }
    ui exists --rid workday_type_row --timeout 30 || wait_activity "\.DeskClock\b" 15 || true
    sleep 1
    snap ui-alarm-shift

    # Switch to Timers tab (no timers yet -> TimerSetupView) to capture borderless quick timers.
    adb shell am start -a android.intent.action.SHOW_TIMERS -n "$PKG/com.android.deskclock.HandleApiCalls" >/dev/null 2>&1
    sleep 3
    if ui exists --rid quick_timer_carousel --timeout 30 --no-scroll; then
        snap ui-timer-quick
    else
        snap ui-debug-timer-fail
        echo "::error::ui-shots: quick_timer_carousel did not render"
        exit 1
    fi

    note "ui-shots completed"
}

main "$@"
