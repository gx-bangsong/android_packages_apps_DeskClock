#!/usr/bin/env bash
#
# Emulator scenario matrix for the alarm / workday / holiday integration.
# Invoked by .github/workflows/alarm-test.yml inside reactivecircus/android-emulator-runner.
#
# Firing is asserted from logcat (AlarmKlaxon / alarms.AlarmActivity) and dumpsys, never
# from audio hardware: the emulator runs headless with -noaudio.
#
# Scenarios (see the PR description for the full matrix):
#   A  plain alarm, no workday logic                 -> must FIRE
#   B  statutory workday type + EMPTY holiday data   -> must FIRE (empty data never suppresses)
#   C  third-party data URL (fixture server) + type  -> data loads, alarm must FIRE
#   D  statutory type + today is a legal holiday     -> must NOT fire (skip works)
#   E  statutory type + today is a make-up workday
#      and the weekly pattern EXCLUDES today         -> must FIRE (comp day = workday)
#   UI Alarms tab + WorkdayTypeActivity + ShiftScheduleActivity layout/save/no-crash check
#   F  ring_on_holiday=1 + plain alarm (no repeat) + today is holiday -> must FIRE
#   G  ring_on_holiday=1 + comp workday today + future holiday        -> must NOT fire today
#
# Alarm creation: every scenario inserts the alarm row directly into the app database
# (via run-as on the debuggable build, device-protected storage) and then enables it
# through the public SET_ALARM intent carrying exactly the injected hour/minute/days.
# HandleApiCalls matches that selection, enables the alarm at its database time (the
# workday type stays intact) and registers the instance - the production scheduling
# path, with no uiautomator dependency (dumps came back empty on aosp_atd). Only
# scenario C touches the UI (the settings "Update holiday data" preference).

set -uo pipefail

# Bash exits silently on unbound variables and similar errors; surface the crash site
# through an annotation because workflow log downloads may be unavailable.
trap 'rc=$?; if [ "$rc" -ne 0 ]; then echo "::error::alarm-test aborted unexpectedly (rc=$rc, last command: $BASH_COMMAND)"; fi' EXIT

PKG="com.android.deskclock.dev"
APK="${APK:-build/outputs/apk/debug/DeskClock-debug.apk}"
# ClockDatabaseHelper opens the database through a device-protected storage context,
# so it lives under /data/user_de (NOT the /data/user dir that run-as starts in).
DB_PATH="/data/user_de/0/$PKG/databases/alarms.db"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FIXTURES="$HERE/fixtures"
LOGS="$HERE/logs"
mkdir -p "$FIXTURES" "$LOGS"

RESULTS=()

note() { echo "[alarm-test] $*"; }

annotate_error() { echo "::error::alarm-test: $*"; }

crash_report() {
    local crashes
    crashes="$(adb logcat -d 2>/dev/null | grep -E 'FATAL EXCEPTION|Process: com\.android\.deskclock' | head -n 6 | tr '\n' '|' | cut -c1-500)"
    if [ -n "$crashes" ]; then
        annotate_error "app crash detected: $crashes"
    fi
}

logcat_app_tail() {
    adb logcat -d 2>/dev/null | grep -iE "deskclock|AlarmClock:|AlarmStateManager|AlarmKlaxon|HandleApiCalls|WorkdayAlarmScheduler|HolidayRepository|AlarmInitReceiver|Disabling parent|Deleting instance" | tail -n 15 | tr '\n' '|' | tail -c 700
}

window_focus() {
    { adb shell dumpsys window 2>/dev/null | tr -d '\r' | grep -iE 'mCurrentFocus|mFocusedWindow'
      adb shell dumpsys activity activities 2>/dev/null | tr -d '\r' | grep -iE 'topResumedActivity|ResumedActivity' | head -n 2
    } | tr '\n' '|' | cut -c1-300
}

ui_texts_summary() {
    python3 "$HERE/ui.py" texts 2>/dev/null | head -n 20 | tr '\n' '|' | cut -c1-600
}

pass_scenario() { RESULTS+=("PASS $1"); echo "::notice::alarm-test PASS: $1"; note "PASS: $1"; }
fail_scenario() { RESULTS+=("FAIL $1: $2"); echo "::error::alarm-test FAIL: $1 - $2"; note "FAIL: $1 - $2"; }

dev_epoch() { adb shell date +%s | tr -d '\r\n'; }
dev_tz() { adb shell getprop persist.sys.timezone | tr -d '\r\n'; }

# dev_date_field <epoch> <format-char>  (H, M, F=date, u=ISO weekday 1..7)
dev_date_field() {
    local tz
    tz="$(dev_tz)"
    [ -n "$tz" ] || tz=UTC
    TZ="$tz" date -d "@$1" "+%$2"
}

launch_app() { adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1; }
stop_app() { adb shell am force-stop "$PKG" >/dev/null 2>&1; }
clear_app() { adb shell pm clear "$PKG" >/dev/null 2>&1; }

wake() {
    adb shell input keyevent KEYCODE_WAKEUP >/dev/null 2>&1
    adb shell wm dismiss-keyguard >/dev/null 2>&1
}

ui() { python3 "$HERE/ui.py" "$@"; }

fired() {
    if adb logcat -d 2>/dev/null | grep -qE 'AlarmKlaxon|alarms\.AlarmActivity'; then
        return 0
    fi
    if adb shell dumpsys activity activities 2>/dev/null | tr -d '\r' | grep -q 'alarms\.AlarmActivity'; then
        return 0
    fi
    return 1
}

wait_fired() { # <timeout-seconds>
    local deadline=$(( $(date +%s) + $1 ))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        if fired; then
            return 0
        fi
        sleep 5
    done
    fired
}

logcat_wait_for() { # <pattern> <timeout-seconds>
    local deadline=$(( $(date +%s) + $2 ))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        if adb logcat -d 2>/dev/null | grep -qE "$1"; then
            return 0
        fi
        sleep 3
    done
    adb logcat -d 2>/dev/null | grep -qE "$1"
}

snapshot() { # <label>
    adb logcat -d >"$LOGS/$1.logcat.txt" 2>/dev/null
    adb exec-out screencap -p >"$LOGS/$1.png" 2>/dev/null
    adb shell dumpsys alarm >"$LOGS/$1.dumpsys-alarm.txt" 2>/dev/null
    adb shell dumpsys activity activities >"$LOGS/$1.dumpsys-activity.txt" 2>/dev/null
}

# --- alarm creation: database insert + real UI toggle ---------------------------

# Calendar day-of-week int (Mon=2..Sat=7, Sun=1) -> Weekdays bit (Mon=0x01..Sat=0x20, Sun=0x40)
cal_to_bit() {
    case "$1" in
        1) echo 64 ;;
        2) echo 1 ;;
        3) echo 2 ;;
        4) echo 4 ;;
        5) echo 8 ;;
        6) echo 16 ;;
        7) echo 32 ;;
    esac
}

db_exec() { # <sql>  (app must be stopped)
    # The SQL travels in a file and is executed via sqlite3's .read command: passing it
    # as an adb shell argument mangles the quotes (adb joins arguments and the device
    # shell re-splits them, producing "incomplete input" errors).
    local out
    if ! adb shell run-as "$PKG" ls "$DB_PATH" >/dev/null 2>&1; then
        annotate_error "database missing at $DB_PATH; dir contents: $(adb shell run-as "$PKG" ls /data/user_de/0/"$PKG"/databases/ 2>&1 | tr '\r\n' ' ')"
        return 1
    fi
    printf '%s\n' "$1" >/tmp/alarm-test.sql
    if ! adb push /tmp/alarm-test.sql /data/local/tmp/alarm-test.sql >/dev/null 2>&1; then
        annotate_error "pushing the sql file failed"
        return 1
    fi
    out="$(adb shell "run-as $PKG sqlite3 $DB_PATH '.read /data/local/tmp/alarm-test.sql'" 2>&1 | tr -d '\r')"
    if printf '%s' "$out" | grep -qi 'error\|denied\|not found'; then
        annotate_error "sqlite3 .read failed: ${out:0:400}"
        return 1
    fi
    return 0
}

db_query() { # <sql>
    local out
    printf '%s\n' "$1" >/tmp/alarm-test-query.sql
    if ! adb push /tmp/alarm-test-query.sql /data/local/tmp/alarm-test-query.sql >/dev/null 2>&1; then
        annotate_error "pushing the query sql file failed"
        return 1
    fi
    out="$(adb shell "run-as $PKG sqlite3 $DB_PATH '.read /data/local/tmp/alarm-test-query.sql'" 2>&1 | tr -d '\r')"
    printf '%s' "$out"
}

# insert_alarm_db <hour> <minute> <weekdays-bits> <workday-type-int> [extra-sql]
# Honors RING_ON_HOLIDAY (default 0). The app must have run once (so the database exists)
# and be stopped now.
insert_alarm_db() {
    local h="$1" m="$2" bits="$3" type="$4" extra="${5:-}"
    local ring_holiday="${RING_ON_HOLIDAY:-0}"
    db_exec "DELETE FROM alarm_instances; DELETE FROM alarm_templates; $extra
INSERT INTO alarm_templates (hour, minutes, daysofweek, enabled, vibrate, label, ringtone,
                             delete_after_use, incvol, workday_type,
                             shift_cycle_days, shift_start_date, shift_skip_holiday,
                             ring_on_holiday, shift_days_mask, shift_times)
VALUES ($h, $m, $bits, 0, 1, 'alarm-test', 'content://settings/system/alarm_sound',
        0, 0, $type, 7, '', 0, $ring_holiday, '', '');"
}

# Enable the single injected alarm through the public SET_ALARM intent.
# setSelectionFromIntent matches on hour AND minutes AND daysofweek, so an intent
# carrying exactly the injected alarm's values hits the update branch: it enables
# the alarm at ITS database time (workday type intact) and schedules the instance.
# A uiautomator-driven UI switch is deliberately not used: uiautomator dumps came
# back empty on the aosp_atd image.
# Enable the alarm in the database, plant a STALE instance and deliver BOOT_COMPLETED
# to AlarmInitReceiver. fixAlarmInstances sees the stale instance, deletes it via
# deleteInstanceAndUpdateParent, and the production asyncUpdateAlarm ->
# getNextAlarmTime path rebuilds and registers the next workday-aware instance - the
# exact scheduling code under test. (The SET_ALARM intent is NOT used: on this image
# am starts it cleanly but HandleApiCalls leaves no trace in logcat.)
#
# One-shot alarms (daysofweek 0) are disabled by updateParentAlarm during this
# cleanup, so every scenario uses a repeating weekly pattern.
boot_reschedule_toggle() { # <hour> <minute>
    local h=$((10#$1)) m=$((10#$2)) f y rest mon d out
    # Stop the app first: a running process may hold stale alarm state in memory and
    # write it back over the database rows injected below (scenario C hits this after
    # its settings UI flow). The fresh launch a few lines below re-reads our rows.
    stop_app
    sleep 1
    f="$(dev_date_field $(( $(dev_epoch) - 86400 )) F)"
    y="${f%%-*}"
    rest="${f#*-}"
    mon=$((10#${rest%%-*} - 1))     # Calendar months are zero-based
    d="${rest##*-}"
    db_exec "UPDATE alarm_templates SET enabled=1;
INSERT INTO alarm_instances (year, month, day, hour, minutes, vibrate, label, ringtone, alarm_state, alarm_id, incvol)
VALUES ($y, $mon, $d, $h, $m, 1, 'alarm-test', 'content://settings/system/alarm_sound', 0, (SELECT _id FROM alarm_templates LIMIT 1), 0);" || return 1
    local pre_counts
    pre_counts="$(db_query 'SELECT (SELECT count(*) FROM alarm_templates WHERE enabled=1), (SELECT count(*) FROM alarm_instances), (SELECT count(*) FROM holiday);')"
    note "pre-launch DB counts (enabled_tpl|inst|holiday): $pre_counts"
    adb logcat -c
    launch_app
    sleep 4
    local boot_out upd_out
    boot_out="$(adb shell am broadcast -a android.intent.action.BOOT_COMPLETED -n "$PKG/com.android.deskclock.AlarmInitReceiver" 2>&1 | tr '\r\n' ' ')"
    note "BOOT_COMPLETED broadcast: ${boot_out:0:200}"
    if ! logcat_wait_for 'Fixing alarm instances' 15; then
        note "BOOT_COMPLETED did not log within 15s; sending UPDATE_ALARM foreground broadcast"
        upd_out="$(adb shell am broadcast --receiver-foreground -a org.codeaurora.poweroffalarm.action.UPDATE_ALARM -n "$PKG/com.android.deskclock.AlarmInitReceiver" 2>&1 | tr '\r\n' ' ')"
        note "UPDATE_ALARM broadcast: ${upd_out:0:200}"
        if ! logcat_wait_for 'Fixing alarm instances' 25; then
            annotate_error "boot reschedule did not run (BOOT: ${boot_out:0:180}; UPD: ${upd_out:0:180}); app logcat: $(logcat_app_tail)"
            crash_report
            return 1
        fi
    fi
    return 0
}

toggle_alarm_on() { # <hour> <minute> <calendar-days-csv-or-empty; days are unused now>
    boot_reschedule_toggle "$1" "$2"
}

verify_scheduled() {
    local deadline=$(( $(date +%s) + 30 ))
    while [ "$(date +%s)" -lt "$deadline" ]; do
        local count
        count="$(adb shell dumpsys alarm 2>/dev/null | tr -d '\r' | grep -c "$PKG")"
        if [ "${count:-0}" -gt 0 ]; then
            note "alarm scheduled (AlarmManager shows $count entries for the app)"
            return 0
        fi
        sleep 3
    done
    local db_state sched_trace clock_logs
    db_state="tpl=[$(db_query 'SELECT _id,hour,minutes,daysofweek,enabled,workday_type,ring_on_holiday FROM alarm_templates;')] inst=[$(db_query 'SELECT _id,year,month,day,hour,minutes,alarm_state,alarm_id FROM alarm_instances;')] hol=[$(db_query 'SELECT name,start_date,end_date,comp_days FROM holiday;')]"
    sched_trace="$(adb logcat -d 2>/dev/null | grep -iE 'Holiday dataset|Workday policy|No valid|Fixing alarm|AlarmInitReceiver|A time change|Deleting instance|Disabling parent|Creating new|Found instance' | tail -n 20 | tr '\n' '|' | tail -c 900)"
    clock_logs="$(adb logcat -d 2>/dev/null | grep -iE 'AlarmClock|HolidayRepository|AlarmInitReceiver|Workday' | tail -n 15 | tr '\n' '|' | tail -c 600)"
    annotate_error "no AlarmManager entries for the app; db: ${db_state:0:450}; sched: ${sched_trace}; tail: ${clock_logs}"
    crash_report
    return 1
}

# --- holiday data ---------------------------------------------------------------

# Writes the holiday_data_url preference into device-protected storage BEFORE the app
# ever starts, so HolidayRepository reads it on first init.
set_holiday_url_pref() { # <url>
    local tmp
    tmp="$(mktemp -d)"
    cat >"$tmp/prefs.xml" <<XML
<?xml version='1.0' encoding='utf-8' standalone='yes' ?>
<map>
    <string name="holiday_data_url">$1</string>
</map>
XML
    adb push "$tmp/prefs.xml" /data/local/tmp/alarm-test-prefs.xml >/dev/null
    adb shell run-as "$PKG" sh -c \
        "mkdir -p /data/user_de/0/$PKG/shared_prefs && cp /data/local/tmp/alarm-test-prefs.xml /data/user_de/0/$PKG/shared_prefs/${PKG}_preferences.xml"
    rm -rf "$tmp"
}

update_holiday_data_via_ui() {
    # The settings activity is not exported and uiautomator dumps do not go idle on
    # this app's own screens, so three ways to open settings are tried - uiautomator
    # tap, a coordinate tap of the toolbar icon, d-pad - each verified through
    # dumpsys before continuing. The preference itself is then reached by d-pad:
    # "Update holiday data" is the second-to-last row, so overshooting DOWN clamps
    # the focus on the last row and a single UP lands on the target.
    local i
    # Cold-launch into Tab.ALARMS so AnalogClock is never instantiated and uiautomator dumps go idle.
    stop_app
    sleep 1
    adb shell am start -a android.intent.action.SHOW_ALARMS -n "$PKG/com.android.deskclock.HandleApiCalls" >/dev/null 2>&1
    sleep 4
    # belt and braces: dismiss a permission dialog if one still showed up
    ui tap --text "Allow" --timeout 5 --no-scroll 2>/dev/null

    in_settings() {
        adb shell dumpsys activity activities 2>/dev/null | tr -d '\r' | grep -q "settings.SettingsActivity"
    }

    if ui tap --desc "Settings" --timeout 15 --no-scroll; then
        wait_activity "settings\.SettingsActivity" 8 || true
    fi
    if ! in_settings; then
        # coordinate tap of the toolbar settings icon (right edge, toolbar center)
        local w dens pxdp tx ty
        w="$(adb shell wm size 2>/dev/null | tr -d '\r' | grep -oE '[0-9]+' | head -1)"
        dens="$(adb shell wm density 2>/dev/null | tr -d '\r' | grep -oE '[0-9]+' | head -1)"
        if [ -n "$w" ] && [ -n "$dens" ]; then
            pxdp=$((dens / 160))
            [ "$pxdp" -ge 1 ] || pxdp=1
            tx=$((w - 24 * pxdp))
            ty=$((56 * pxdp))
            note "tapping toolbar settings at $tx,$ty (w=$w dens=$dens)"
            adb shell input tap "$tx" "$ty" >/dev/null 2>&1
            wait_activity "settings\.SettingsActivity" 8 || true
        fi
    fi
    if ! in_settings; then
        # d-pad: climb into the toolbar and activate the settings button
        for i in 1 2 3; do adb shell input keyevent 19 >/dev/null 2>&1; done
        sleep 1
        adb shell input keyevent 23 >/dev/null 2>&1
        wait_activity "settings\.SettingsActivity" 8 || true
    fi
    if ! in_settings; then
        annotate_error "could not open the settings screen; focus: $(window_focus); UI now: $(ui_texts_summary)"
        return 1
    fi
    note "settings screen open; navigating to Update holiday data"
    for i in $(seq 1 30); do
        adb shell input keyevent 20 >/dev/null 2>&1
    done
    sleep 1
    adb shell input keyevent 19 >/dev/null 2>&1
    sleep 1
    adb shell input keyevent 23 >/dev/null 2>&1
    if logcat_wait_for 'Holiday data updated' 60; then
        return 0
    fi
    # last resort: uiautomator tap by text
    if ui tap --text "Update holiday data" --timeout 15; then
        logcat_wait_for 'Holiday data updated' 60 && return 0
    fi
    annotate_error "holiday update never ran; focus: $(window_focus)"
    return 1
}

# --- scenarios ------------------------------------------------------------------

scenario_a() {
    note "=== A: plain alarm, no workday logic -> must fire ==="
    local target h m
    target=$(( $(dev_epoch) + 180 ))
    h="$(dev_date_field "$target" H)"
    m="$(dev_date_field "$target" M)"
    # A daily alarm with NO workday type. (A one-shot alarm would be disabled by
    # updateParentAlarm when the boot path cleans up its stale instance, which is
    # correct production behavior for one-shots, but not what this scenario tests.)
    prepare_alarm_db "$h" "$m" 127 0 || {
        fail_scenario "A plain alarm" "database setup failed"
        snapshot scenario-a
        return
    }
    toggle_alarm_on "$h" "$m" "" || {
        fail_scenario "A plain alarm" "enable through SET_ALARM intent failed"
        snapshot scenario-a
        return
    }
    verify_scheduled || {
        fail_scenario "A plain alarm" "alarm not scheduled after toggle"
        snapshot scenario-a
        return
    }
    adb logcat -c
    if wait_fired 300; then
        pass_scenario "A plain alarm fired"
    else
        fail_scenario "A plain alarm" "did not fire within window"
        annotate_error "A no-fire; app logcat: $(logcat_app_tail)"
        crash_report
    fi
    snapshot scenario-a
}

# prepare_alarm_db <hour> <minute> <bits> <type> [extra-sql]
# Common B-E setup: clear, wake, run the app once so the database exists, stop it,
# then inject the alarm row (plus optional holiday rows) while the database is cold.
prepare_alarm_db() {
    clear_app
    # pm clear revokes runtime permissions; grant it back so the POST_NOTIFICATIONS
    # dialog can never cover the UI during the scenario.
    adb shell pm grant "$PKG" android.permission.POST_NOTIFICATIONS >/dev/null 2>&1
    sleep 2
    wake
    launch_app
    sleep 6
    stop_app
    sleep 1
    insert_alarm_db "$1" "$2" "$3" "$4" "${5:-}"
}

scenario_b() {
    note "=== B: statutory type + EMPTY holiday data -> must fire ==="
    local target h m
    target=$(( $(dev_epoch) + 240 ))
    h="$(dev_date_field "$target" H)"
    m="$(dev_date_field "$target" M)"
    prepare_alarm_db "$h" "$m" 127 1 || {
        fail_scenario "B statutory+empty" "database setup failed"
        snapshot scenario-b
        return
    }
    toggle_alarm_on "$h" "$m" "1,2,3,4,5,6,7" || {
        fail_scenario "B statutory+empty" "enable through SET_ALARM intent failed"
        snapshot scenario-b
        return
    }
    verify_scheduled || {
        fail_scenario "B statutory+empty" "alarm not scheduled after toggle"
        snapshot scenario-b
        return
    }
    adb logcat -c
    if wait_fired 400; then
        pass_scenario "B statutory type with empty dataset fired"
    else
        fail_scenario "B statutory+empty dataset" "did not fire; an empty dataset must never suppress alarms"
        annotate_error "B no-fire; app logcat: $(logcat_app_tail)"
        crash_report
    fi
    snapshot scenario-b
}

scenario_c() {
    note "=== C: third-party data URL -> data loads + statutory alarm fires ==="
    local future_start future_end
    future_start="$(date -u -d '+30 days' +%F)"
    future_end="$(date -u -d '+32 days' +%F)"
    cat >"$FIXTURES/holiday_c.json" <<JSON
[{"name": "FixtureFutureHoliday", "startDate": "$future_start", "endDate": "$future_end", "compDays": []}]
JSON
    local target h m
    target=$(( $(dev_epoch) + 240 ))
    h="$(dev_date_field "$target" H)"
    m="$(dev_date_field "$target" M)"
    prepare_alarm_db "$h" "$m" 127 1 || {
        fail_scenario "C third-party source" "database setup failed"
        snapshot scenario-c
        return
    }
    # pm clear (inside prepare_alarm_db) wipes preferences, so the custom data URL is
    # written after the database setup, while the app is stopped.
    set_holiday_url_pref "http://10.0.2.2:8080/holiday_c.json"
    if ! update_holiday_data_via_ui; then
        fail_scenario "C third-party source" "data update through the UI failed"
        snapshot scenario-c
        return
    fi
    adb shell input keyevent BACK >/dev/null 2>&1
    sleep 2
    toggle_alarm_on "$h" "$m" "1,2,3,4,5,6,7" || {
        fail_scenario "C third-party source" "enable through SET_ALARM intent failed"
        snapshot scenario-c
        return
    }
    verify_scheduled || {
        fail_scenario "C third-party source" "alarm not scheduled after data update + toggle"
        snapshot scenario-c
        return
    }
    adb logcat -c
    if wait_fired 400; then
        pass_scenario "C third-party data source loaded and alarm fired"
    else
        fail_scenario "C third-party source" "data loaded but alarm did not fire"
        annotate_error "C no-fire; app logcat: $(logcat_app_tail)"
        crash_report
    fi
    snapshot scenario-c
}

scenario_d() {
    note "=== D: statutory type + today is a legal holiday -> must NOT fire ==="
    local target tdate h m
    target=$(( $(dev_epoch) + 240 ))
    tdate="$(dev_date_field "$target" F)"
    h="$(dev_date_field "$target" H)"
    m="$(dev_date_field "$target" M)"
    local extra="DELETE FROM holiday; INSERT INTO holiday (name, start_date, end_date, comp_days) VALUES ('FixtureHolidayD', '$tdate', '$tdate', '[]');"
    prepare_alarm_db "$h" "$m" 127 1 "$extra" || {
        fail_scenario "D legal holiday" "database setup failed"
        snapshot scenario-d
        return
    }
    toggle_alarm_on "$h" "$m" "1,2,3,4,5,6,7" || {
        fail_scenario "D legal holiday" "enable through SET_ALARM intent failed"
        snapshot scenario-d
        return
    }
    verify_scheduled || {
        fail_scenario "D legal holiday" "alarm not scheduled after toggle"
        snapshot scenario-d
        return
    }
    adb logcat -c
    if wait_fired 400; then
        fail_scenario "D legal holiday" "alarm FIRED although today is a legal holiday"
    else
        pass_scenario "D legal holiday skipped (no ring)"
    fi
    snapshot scenario-d
}

scenario_e() {
    note "=== E: make-up workday today, weekly pattern excludes today -> must fire ==="
    local target tdate iso_dow cal_dow hol_start hol_end h m bits
    target=$(( $(dev_epoch) + 240 ))
    tdate="$(dev_date_field "$target" F)"
    h="$(dev_date_field "$target" H)"
    m="$(dev_date_field "$target" M)"
    iso_dow="$(dev_date_field "$target" u)"
    # Calendar day-of-week int: ISO 1..7 (Mon..Sun) -> Calendar 2..7,1
    cal_dow=$(( iso_dow == 7 ? 1 : iso_dow + 1 ))
    # Weekly pattern covers every day EXCEPT today's weekday: only the make-up day
    # logic can make the alarm ring today.
    bits=$(( 127 - $(cal_to_bit "$cal_dow") ))
    local days_csv="" d
    for d in 1 2 3 4 5 6 7; do
        [ "$d" -eq "$cal_dow" ] || days_csv="${days_csv:+$days_csv,}$d"
    done
    # A holiday next week whose make-up workday is today.
    hol_start="$(dev_date_field $(( target + 5 * 86400 )) F)"
    hol_end="$(dev_date_field $(( target + 6 * 86400 )) F)"
    local extra="DELETE FROM holiday; INSERT INTO holiday (name, start_date, end_date, comp_days) VALUES ('FixtureHolidayE', '$hol_start', '$hol_end', '[\"$tdate\"]');"
    prepare_alarm_db "$h" "$m" "$bits" 1 "$extra" || {
        fail_scenario "E make-up workday" "database setup failed"
        snapshot scenario-e
        return
    }
    toggle_alarm_on "$h" "$m" "$days_csv" || {
        fail_scenario "E make-up workday" "enable through SET_ALARM intent failed"
        snapshot scenario-e
        return
    }
    verify_scheduled || {
        fail_scenario "E make-up workday" "alarm not scheduled after toggle"
        snapshot scenario-e
        return
    }
    adb logcat -c
    if wait_fired 400; then
        pass_scenario "E make-up workday fired"
    else
        fail_scenario "E make-up workday" "did not fire; the weekly pattern skipped the make-up day (PR #2 regression)"
        annotate_error "E no-fire; app logcat: $(logcat_app_tail)"
        crash_report
    fi
    snapshot scenario-e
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

scenario_ui() {
    note "=== UI: Alarms tab, WorkdayTypeActivity, ring_on_holiday save & ShiftScheduleActivity ==="
    local target h m audit_out db_val
    target=$(( $(dev_epoch) + 3600 ))
    h="$(dev_date_field "$target" H)"
    m="$(dev_date_field "$target" M)"
    prepare_alarm_db "$h" "$m" 31 1 || {
        fail_scenario "UI workday flow" "database setup failed"
        snapshot scenario-ui
        return
    }
    boot_reschedule_toggle "$h" "$m" || {
        fail_scenario "UI workday flow" "boot reschedule failed"
        snapshot scenario-ui
        return
    }
    # Stop DeskClock first so HandleApiCalls starts DeskClock directly on Tab.ALARMS
    # without ever instantiating ClockFragment (whose AnalogClock ticks every second
    # and keeps uiautomator dump from going idle).
    stop_app
    sleep 1
    adb logcat -c
    local show_out
    show_out="$(adb shell am start -a android.intent.action.SHOW_ALARMS -n "$PKG/com.android.deskclock.HandleApiCalls" 2>&1 | tr '\r\n' ' ')"
    note "SHOW_ALARMS start: ${show_out:0:200}"
    sleep 4
    if [ -z "$(adb shell pidof "$PKG" 2>/dev/null | tr -d '\r\n')" ]; then
        fail_scenario "UI workday flow" "app crashed opening Alarms tab (check ClockProvider projection)"
        crash_report
        snapshot scenario-ui
        return
    fi
    if ! ui exists --rid digital_clock --timeout 15 --no-scroll; then
        fail_scenario "UI workday flow" "alarm row did not render on Alarms tab"
        annotate_error "Alarms tab focus: $(window_focus); show_out=${show_out:0:150}; UI: $(ui texts 2>/dev/null | head -n 15 | tr '\n' '|'); dump_err: $(adb exec-out uiautomator dump /dev/tty 2>&1 | head -c 200 | tr '\n' '|')"
        crash_report
        snapshot scenario-ui
        return
    fi

    ui tap --rid arrow --timeout 10 --no-scroll || {
        fail_scenario "UI workday flow" "could not expand alarm card"
        snapshot scenario-ui
        return
    }
    ui exists --rid workday_type_row --timeout 15 || {
        fail_scenario "UI workday flow" "workday_type_row missing after expanding alarm"
        snapshot scenario-ui
        return
    }
    ui exists --rid repeat_days --timeout 5 --no-scroll || {
        fail_scenario "UI workday flow" "repeat_days should be visible for statutory workday alarm"
        snapshot scenario-ui
        return
    }
    snapshot ui-alarm-expanded

    ui tap --rid workday_type_row --timeout 10 || {
        fail_scenario "UI workday flow" "could not tap workday_type_row"
        snapshot scenario-ui
        return
    }
    wait_activity "workdays\.WorkdayTypeActivity" 10 || {
        fail_scenario "UI workday flow" "WorkdayTypeActivity did not resume; focus: $(window_focus)"
        crash_report
        snapshot scenario-ui
        return
    }
    sleep 1
    snapshot ui-workday-type-top
    ui exists --rid workday_ring_on_holiday_row --timeout 15 || {
        fail_scenario "UI workday flow" "holiday-only row missing in WorkdayTypeActivity"
        snapshot scenario-ui
        return
    }
    audit_out="$(ui audit-workday --expect-holiday false --expect-shift false 2>&1)" || {
        fail_scenario "UI workday flow" "WorkdayTypeActivity layout check failed: $audit_out"
        snapshot scenario-ui
        return
    }
    note "UI WorkdayType initial: $audit_out"
    snapshot ui-workday-type

    ui tap --rid workday_ring_on_holiday_row --timeout 10 --no-scroll || {
        fail_scenario "UI workday flow" "could not toggle workday_ring_on_holiday_row"
        snapshot scenario-ui
        return
    }
    audit_out="$(ui audit-workday --expect-holiday true --expect-shift false 2>&1)" || {
        fail_scenario "UI workday flow" "WorkdayTypeActivity holiday-on check failed: $audit_out"
        snapshot scenario-ui
        return
    }
    note "UI WorkdayType holiday-on: $audit_out"
    snapshot ui-workday-holiday

    ui tap --rid workday_type_save --timeout 10 --no-scroll || {
        fail_scenario "UI workday flow" "could not tap Save button"
        snapshot scenario-ui
        return
    }
    wait_activity "\.DeskClock\b" 10 || {
        fail_scenario "UI workday flow" "did not return to DeskClock after Save; focus: $(window_focus)"
        snapshot scenario-ui
        return
    }
    sleep 1
    db_val="$(db_query 'SELECT workday_type, ring_on_holiday FROM alarm_templates LIMIT 1;')"
    if [ "$db_val" != "1|1" ]; then
        fail_scenario "UI workday flow" "expected DB workday_type|ring_on_holiday=1|1, got '$db_val'"
        snapshot scenario-ui
        return
    fi
    ui exists --rid workday_type_row --contains "Only ring on legal holidays" --timeout 15 --no-scroll || {
        fail_scenario "UI workday flow" "alarm card did not display 'Only ring on legal holidays'"
        snapshot scenario-ui
        return
    }
    ui absent --rid repeat_days --timeout 10 || {
        fail_scenario "UI workday flow" "repeat_days should be hidden when ring_on_holiday is enabled"
        snapshot scenario-ui
        return
    }
    snapshot ui-alarm-holiday-only

    # Verify inline two-card Shift rotation flow and unified Save commit
    ui tap --rid workday_type_row --timeout 10 || {
        fail_scenario "UI workday flow" "could not re-open WorkdayTypeActivity"
        snapshot scenario-ui
        return
    }
    wait_activity "workdays\.WorkdayTypeActivity" 10 || {
        fail_scenario "UI workday flow" "WorkdayTypeActivity did not resume on re-open"
        snapshot scenario-ui
        return
    }
    ui tap --rid workday_ring_on_holiday_row --timeout 10 || {
        fail_scenario "UI workday flow" "could not turn off holiday-only switch"
        snapshot scenario-ui
        return
    }
    ui tap --contains "Shift rotation" --timeout 10 || {
        fail_scenario "UI workday flow" "could not select Shift rotation option"
        snapshot scenario-ui
        return
    }
    sleep 1
    audit_out="$(ui audit-workday --expect-holiday false --expect-shift true 2>&1)" || {
        fail_scenario "UI workday flow" "WorkdayTypeActivity inline shift card check failed: $audit_out"
        snapshot scenario-ui
        return
    }
    note "UI WorkdayType inline shift two-card: $audit_out"
    snapshot ui-shift-schedule

    ui tap --rid shift_skip_holiday_row --timeout 15 || {
        fail_scenario "UI workday flow" "could not toggle shift_skip_holiday_row"
        snapshot scenario-ui
        return
    }
    ui exists --rid shift_days_container --timeout 15 || {
        fail_scenario "UI workday flow" "shift_days_container missing inside inline shift card"
        snapshot scenario-ui
        return
    }
    db_val="$(db_query 'SELECT workday_type, ring_on_holiday, shift_skip_holiday FROM alarm_templates LIMIT 1;')"
    if [ "$db_val" != "1|1|0" ]; then
        fail_scenario "UI workday flow" "staged edit committed before Save: expected 1|1|0, got '$db_val'"
        snapshot scenario-ui
        return
    fi

    ui tap --rid workday_type_save --timeout 10 --no-scroll || {
        fail_scenario "UI workday flow" "could not tap Save for Shift rotation"
        snapshot scenario-ui
        return
    }
    wait_activity "\.DeskClock\b" 10 || {
        fail_scenario "UI workday flow" "did not return directly to DeskClock after Save; focus: $(window_focus)"
        snapshot scenario-ui
        return
    }
    sleep 1
    db_val="$(db_query 'SELECT workday_type, ring_on_holiday, shift_skip_holiday FROM alarm_templates LIMIT 1;')"
    if [ "$db_val" != "5|0|1" ]; then
        fail_scenario "UI workday flow" "expected 5|0|1 after unified Save, got '$db_val'"
        snapshot scenario-ui
        return
    fi
    ui exists --rid workday_type_row --contains "Shift rotation" --timeout 15 --no-scroll || {
        fail_scenario "UI workday flow" "alarm card did not display 'Shift rotation' after Save"
        snapshot scenario-ui
        return
    }

    # Verify default Vivo-style quick timers appear on Timers tab and tap starts one
    adb shell am start -a android.intent.action.SHOW_TIMERS -n "$PKG/com.android.deskclock.HandleApiCalls" >/dev/null 2>&1
    sleep 2
    ui exists --rid quick_timer_carousel --timeout 15 --no-scroll || {
        fail_scenario "UI workday flow" "quick_timer_carousel did not render on Timers tab"
        snapshot scenario-ui
        return
    }
    ui exists --contains "Instant noodles (03:00)" --timeout 15 --no-scroll || {
        fail_scenario "UI workday flow" "default quick timer 'Instant noodles (03:00)' missing"
        snapshot scenario-ui
        return
    }
    local qt_prefs
    qt_prefs="$(adb shell "run-as $PKG cat /data/user_de/0/$PKG/shared_prefs/${PKG}_preferences.xml" 2>/dev/null | tr -d '\r')"
    for label in "Instant noodles" "Face mask" "Brush teeth" "Nap"; do
        if ! printf '%s' "$qt_prefs" | grep -qF "$label"; then
            fail_scenario "UI workday flow" "missing seeded default quick timer '$label' in prefs"
            snapshot scenario-ui
            return
        fi
    done
    ui tap --contains "Instant noodles (03:00)" --timeout 10 --no-scroll || {
        fail_scenario "UI workday flow" "could not tap default quick timer"
        snapshot scenario-ui
        return
    }
    sleep 2
    qt_prefs="$(adb shell "run-as $PKG cat /data/user_de/0/$PKG/shared_prefs/${PKG}_preferences.xml" 2>/dev/null | tr -d '\r')"
    if ! printf '%s' "$qt_prefs" | grep -q "timer_label_.*Instant noodles"; then
        fail_scenario "UI workday flow" "tapping quick timer did not create timer in prefs"
        snapshot scenario-ui
        return
    fi
    crash_report
    pass_scenario "UI Alarms tab, WorkdayTypeActivity, holiday-only save, inline shift two-card Save, and default quick timers verified"
}

scenario_f() {
    note "=== F: ring_on_holiday=1 plain alarm (no repeat, type=0) + holiday today -> must fire ==="
    local target tdate h m enabled_val
    target=$(( $(dev_epoch) + 180 ))
    tdate="$(dev_date_field "$target" F)"
    h="$(dev_date_field "$target" H)"
    m="$(dev_date_field "$target" M)"
    local extra="DELETE FROM holiday; INSERT INTO holiday (name, start_date, end_date, comp_days) VALUES ('FixtureHolidayF', '$tdate', '$tdate', '[]');"
    RING_ON_HOLIDAY=1 prepare_alarm_db "$h" "$m" 0 0 "$extra" || {
        fail_scenario "F holiday-only plain alarm" "database setup failed"
        snapshot scenario-f
        return
    }
    boot_reschedule_toggle "$h" "$m" || {
        fail_scenario "F holiday-only plain alarm" "boot reschedule failed"
        snapshot scenario-f
        return
    }
    enabled_val="$(db_query 'SELECT enabled FROM alarm_templates LIMIT 1;')"
    if [ "$enabled_val" != "1" ]; then
        fail_scenario "F holiday-only plain alarm" "alarm was disabled (updateParentAlarm regression: enabled=$enabled_val)"
        snapshot scenario-f
        return
    fi
    verify_scheduled || {
        fail_scenario "F holiday-only plain alarm" "alarm not scheduled after toggle"
        snapshot scenario-f
        return
    }
    adb logcat -c
    if wait_fired 300; then
        pass_scenario "F holiday-only plain alarm fired on legal holiday"
    else
        fail_scenario "F holiday-only plain alarm" "did not fire on legal holiday"
        annotate_error "F no-fire; app logcat: $(logcat_app_tail)"
        crash_report
    fi
    snapshot scenario-f
}

scenario_g() {
    note "=== G: ring_on_holiday=1 + make-up workday today + future holiday -> must NOT fire today ==="
    local target tdate future_date fy frest fmon fd h m inst_date
    target=$(( $(dev_epoch) + 150 ))
    tdate="$(dev_date_field "$target" F)"
    h="$(dev_date_field "$target" H)"
    m="$(dev_date_field "$target" M)"
    future_date="$(dev_date_field $(( target + 30 * 86400 )) F)"
    fy="${future_date%%-*}"
    frest="${future_date#*-}"
    fmon=$((10#${frest%%-*} - 1))
    fd=$((10#${frest##*-}))
    local extra="DELETE FROM holiday; INSERT INTO holiday (name, start_date, end_date, comp_days) VALUES ('FixtureHolidayG', '$future_date', '$future_date', '[\"$tdate\"]');"
    RING_ON_HOLIDAY=1 prepare_alarm_db "$h" "$m" 127 1 "$extra" || {
        fail_scenario "G holiday-only ignores comp day" "database setup failed"
        snapshot scenario-g
        return
    }
    boot_reschedule_toggle "$h" "$m" || {
        fail_scenario "G holiday-only ignores comp day" "boot reschedule failed"
        snapshot scenario-g
        return
    }
    verify_scheduled || {
        fail_scenario "G holiday-only ignores comp day" "alarm not scheduled for future holiday"
        snapshot scenario-g
        return
    }
    inst_date="$(db_query 'SELECT year, month, day FROM alarm_instances LIMIT 1;')"
    if [ "$inst_date" != "$fy|$fmon|$fd" ]; then
        fail_scenario "G holiday-only ignores comp day" "expected instance date $fy|$fmon|$fd, got '$inst_date'"
        snapshot scenario-g
        return
    fi
    adb logcat -c
    if wait_fired 200; then
        fail_scenario "G holiday-only ignores comp day" "alarm FIRED today on make-up workday instead of waiting for holiday"
    else
        pass_scenario "G holiday-only silenced make-up workday and scheduled future holiday ($fy-$((fmon+1))-$fd)"
    fi
    snapshot scenario-g
}

main() {
    note "installing $APK"
    if ! adb install -r "$APK"; then
        echo "::error::adb install failed"
        exit 1
    fi
    if ! adb shell pm list packages 2>/dev/null | tr -d '\r' | grep -q "$PKG"; then
        annotate_error "package $PKG missing after install"
        exit 1
    fi

    local sanity
    sanity="$(adb shell echo alarm-test-sanity 2>&1 | tr -d '\r\n')"
    if [ "$sanity" != "alarm-test-sanity" ]; then
        annotate_error "adb shell sanity check failed, got: '${sanity:0:200}'"
    else
        note "adb shell sanity: OK"
    fi

    local ui_probe dump_probe
    ui_probe="$(adb shell 'command -v uiautomator || echo MISSING' 2>/dev/null | tr -d '\r')"
    dump_probe="$(adb exec-out uiautomator dump /dev/tty 2>&1 | head -c 150 | tr '\n' '|')"
    echo "::notice::uiautomator probe: binary='${ui_probe:-none}' dump=${dump_probe:-empty}"

    adb shell settings put global window_animation_scale 0.0 >/dev/null 2>&1
    adb shell settings put global transition_animation_scale 0.0 >/dev/null 2>&1
    adb shell settings put global animator_duration_scale 0.0 >/dev/null 2>&1

    wake
    launch_app
    sleep 5
    if [ -z "$(adb shell pidof "$PKG" 2>/dev/null | tr -d '\r\n')" ]; then
        annotate_error "app process not running after first launch; it may be crashing"
        crash_report
    else
        note "app launches and runs"
    fi

    scenario_ui
    if [ "${SCENARIOS:-all}" != "ui" ]; then
        scenario_a
        scenario_b
        scenario_c
        scenario_d
        scenario_e
        scenario_f
        scenario_g
    fi

    echo
    note "==== scenario summary ===="
    local r failed=0
    for r in ${RESULTS[@]+"${RESULTS[@]}"}; do
        echo "$r"
        case "$r" in
            FAIL*) failed=$((failed + 1)) ;;
        esac
    done
    if [ "$failed" -gt 0 ]; then
        echo "::error::${failed} alarm-test scenario(s) failed (evidence under scripts/alarm-test/logs)"
        exit 1
    fi
    note "all scenarios passed"
}

main "$@"
