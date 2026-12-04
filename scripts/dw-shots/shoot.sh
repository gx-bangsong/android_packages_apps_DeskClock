#!/usr/bin/env bash
# Captures the Digital Wellbeing "Bedtime mode" screens from an emulator: the
# onboarding, the set-up page and the configured settings page after Done.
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

# The visible text of the newest dump for <slug>, one item per line.
dump_texts() { # <slug>
    local path
    path=$(ls -t "$OUT"/*_"$1".xml 2>/dev/null | head -1)
    [ -n "$path" ] || return 0
    grep -oE 'text="[^"]+"' "$path" | sed 's/text="//;s/"$//' | grep -v '^$' | head -60 \
        > "$OUT/$1.txt" 2>/dev/null || true
    echo "texts($1): $(tr '\n' '|' < "$OUT/$1.txt" 2>/dev/null)"
}

# Coordinates of the first node whose text or content-desc contains <needle>, taken
# from the newest dump for <slug>. Prints "x y" or fails.
center_of() { # <slug> <needle> [occurrence]
    local path
    path=$(ls -t "$OUT"/*_"$1".xml 2>/dev/null | head -1)
    [ -n "$path" ] || return 1
    python3 - "$path" "$2" "${3:-0}" <<'PYEOF'
import sys
import xml.etree.ElementTree as ET
path, needle, which = sys.argv[1], sys.argv[2], int(sys.argv[3])
data = open(path, encoding="utf-8", errors="replace").read()
end = data.find("</hierarchy>")
if end < 0:
    sys.exit(1)
root = ET.fromstring(data[:end + len("</hierarchy>")])
if needle.startswith("id:"):
    # Exact resource-id match, for labels that also occur inside longer sentences.
    hits = [n for n in root.iter("node")
            if (n.get("resource-id") or "").endswith(needle[3:])]
else:
    hits = [n for n in root.iter("node")
            if needle in (n.get("text") or "") or needle in (n.get("content-desc") or "")]
if not hits:
    sys.exit(1)
if which >= len(hits):
    which = 0
x1, y1, x2, y2 = (int(v) for v in hits[which].get("bounds").replace("][", ",").strip("[]").split(","))
print((x1 + x2) // 2, (y1 + y2) // 2)
PYEOF
}

# Taps the node matching <needle> in the newest dump for <slug>. Returns failure when
# there is no such node, so callers can try the next label.
tap_from_dump() { # <slug> <needle> [occurrence]
    local coords
    coords=$(center_of "$@") || return 1
    echo "tapping \"$2\" (from $1) at $coords"
    # shellcheck disable=SC2086
    adb shell input tap $coords >/dev/null 2>&1
}

# Walks the onboarding with Next until the set-up page replaces it.
walk_onboarding() { # <slug> [max-steps]
    local slug="$1" steps="${2:-4}" i
    for i in $(seq 1 "$steps"); do
        dump_texts "$slug" >/dev/null
        if ! grep -qiE "^next$|^get started$|^continue$" "$OUT/$slug.txt" 2>/dev/null; then
            return 0
        fi
        tap_from_dump "$slug" "Next" 0 || tap_from_dump "$slug" "Get started" 0 || return 0
        sleep 6
        shot "onboarding_$i"
        slug="onboarding_$i"
    done
}

# Digital Wellbeing publishes a settings activity; starting it directly avoids the
# launcher, whose long-press menu swallows monkey launches on this image.
note "launching the Digital Wellbeing dashboard"
adb shell am start -n com.google.android.apps.wellbeing/.settings.TopLevelSettingsActivity \
    >/dev/null 2>&1 || true
sleep 10
shot "dashboard"
dump_texts "dashboard"

# 1. Bedtime mode from the dashboard: onboarding first, then the set-up page.
if tap_from_dump "dashboard" "Bedtime mode" 0; then
    sleep 8
    shot "bedtime_onboarding"
    walk_onboarding "bedtime_onboarding" 3
    shot "bedtime_setup"
    dump_texts "bedtime_setup"
else
    note "Bedtime mode not on the dashboard; skipping the screens"
fi

# 2. Done saves the default schedule. The configured page is what the workday option
#    card should resemble, so capture it after Done.
if tap_from_dump "bedtime_setup" "Done" 0; then
    note "tapped Done on the set-up page"
    sleep 6
    shot "after_done"
    dump_texts "after_done"
    # Done asks for usage and sensor access first. The emulator is a throwaway device,
    # so accept it to reach the configured page.
    if tap_from_dump "after_done" "id:opt_in_allow_button" 0; then
        note "accepted the data access prompt"
        sleep 8
    fi
    shot "bedtime_configured"
    dump_texts "bedtime_configured"
else
    note "no Done button on the set-up page"
fi

# 3. If Done returned to the dashboard, reopen Bedtime mode to reach the configured page.
if grep -qi "Bedtime mode" "$OUT/bedtime_configured.txt" 2>/dev/null \
        && ! grep -qiE "Bedtime routine|Customize" "$OUT/bedtime_configured.txt" 2>/dev/null; then
    if tap_from_dump "bedtime_configured" "Bedtime mode" 0; then
        sleep 8
        shot "bedtime_settings"
        dump_texts "bedtime_settings"
    fi
fi

echo "=== captured $(ls "$OUT"/*.png 2>/dev/null | wc -l) screenshots in $OUT ==="
ls -l "$OUT" || true
