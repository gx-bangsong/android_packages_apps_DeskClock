#!/usr/bin/env python3
"""Tiny uiautomator-based UI driver and layout auditor used by scripts/alarm-test/run.sh.

Only the standard library is used. Every selector command retries with optional
scrolling until its timeout, so slow redraws and off-screen items do not fail a
scenario.

Usage:
    ui.py tap    [--text T | --contains T | --rid R | --desc D] [--timeout S] [--no-scroll]
    ui.py exists [--text T | --contains T | --rid R | --desc D] [--timeout S] [--no-scroll]
    ui.py absent [--text T | --contains T | --rid R | --desc D] [--timeout S]
    ui.py texts
    ui.py audit-workday [--expect-holiday true|false]
    ui.py audit-shift
"""

import argparse
import os
import re
import subprocess
import sys
import time
import xml.etree.ElementTree as ET

SCREEN_H = 1920
SCREEN_W = 720

# uiautomator waits for the UI to go idle. Images with Google services running can
# take much longer to settle than a stripped aosp_atd build, so the dump timeout is
# configurable through the environment.
DUMP_TIMEOUT = int(os.environ.get("UI_DUMP_TIMEOUT", "25"))


def sh(*args, timeout=60):
    """Runs a command and returns stdout, ignoring failures."""
    try:
        result = subprocess.run(list(args), capture_output=True, text=True, timeout=timeout)
        return result.stdout or ""
    except Exception:
        return ""


def extract_xml(out):
    """Extracts the <hierarchy>...</hierarchy> XML document, stripping any uiautomator banner/trailer."""
    if not out:
        return ""
    start = out.find("<?xml")
    if start < 0:
        start = out.find("<hierarchy")
    if start < 0:
        return ""
    end = out.find("</hierarchy>", start)
    if end < 0:
        return ""
    return out[start:end + len("</hierarchy>")]


def dump_xml_anywhere():
    """Runs the dump without an explicit path, which stores it in /sdcard.

    /dev/tty works on stripped images, but some builds cannot write there; this
    path is used when the first attempt produced no XML at all.
    """
    out = sh("adb", "exec-out", "uiautomator", "dump", timeout=DUMP_TIMEOUT)
    xml = extract_xml(out)
    if xml:
        return xml
    match = re.search(r"dumped to:?\s*(\S+\.xml)", out)
    if match:
        return extract_xml(sh("adb", "exec-out", "cat", match.group(1), timeout=DUMP_TIMEOUT))
    return ""


def dump_xml():
    # /dev/tty avoids any dependency on emulated storage, which stripped test images
    # (aosp_atd) may not provide; uiautomator prints a trailing "UI hierchary dumped to: ..."
    # line after </hierarchy>, so extract_xml trims it before ET parsing.
    xml = extract_xml(sh("adb", "exec-out", "uiautomator", "dump", "/dev/tty", timeout=DUMP_TIMEOUT))
    if xml:
        return xml
    sh("adb", "shell", "uiautomator", "dump", "/data/local/tmp/alarm-test-ui.xml",
       timeout=DUMP_TIMEOUT)
    xml = extract_xml(sh("adb", "exec-out", "cat", "/data/local/tmp/alarm-test-ui.xml"))
    if xml:
        return xml
    return dump_xml_anywhere()


def parse_bounds(node):
    match = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", node.get("bounds", ""))
    if not match:
        return None
    x1, y1, x2, y2 = (int(v) for v in match.groups())
    if x2 <= x1 or y2 <= y1:
        return None
    return x1, y1, x2, y2


def find_nodes(xml, args):
    try:
        root = ET.fromstring(xml)
    except ET.ParseError:
        return []
    hits = []
    for node in root.iter("node"):
        if args.text is not None and node.get("text") != args.text:
            continue
        if args.contains is not None:
            text = (node.get("text") or "") + "\n" + (node.get("content-desc") or "")
            if args.contains not in text:
                continue
        if args.rid is not None:
            rid = node.get("resource-id") or ""
            if rid != args.rid and not rid.endswith("/" + args.rid):
                continue
        if args.desc is not None and node.get("content-desc") != args.desc:
            continue
        hits.append(node)
    return hits


def find_by_rid(root, rid_suffix):
    hits = []
    for node in root.iter("node"):
        rid = node.get("resource-id") or ""
        if rid == rid_suffix or rid.endswith("/" + rid_suffix):
            hits.append(node)
    return hits


def center(node):
    b = parse_bounds(node)
    if not b:
        return None
    x1, y1, x2, y2 = b
    return (x1 + x2) // 2, (y1 + y2) // 2


def get_screen_size():
    out = sh("adb", "shell", "wm", "size", timeout=10)
    match = re.search(r"(\d+)x(\d+)", out)
    if match:
        return int(match.group(1)), int(match.group(2))
    return SCREEN_W, SCREEN_H


def scroll():
    w, h = get_screen_size()
    sh("adb", "shell", "input", "swipe", str(w // 2), str(int(h * 0.78)),
       str(w // 2), str(int(h * 0.22)), "300")


def scroll_up():
    w, h = get_screen_size()
    sh("adb", "shell", "input", "swipe", str(w // 2), str(int(h * 0.25)),
       str(w // 2), str(int(h * 0.78)), "300")


def wait_node(args):
    deadline = time.time() + args.timeout
    attempt = 0
    while time.time() < deadline:
        nodes = find_nodes(dump_xml(), args)
        if nodes:
            return nodes[0]
        if not args.no_scroll:
            if attempt % 4 < 2:
                scroll()
            else:
                scroll_up()
            attempt += 1
        else:
            time.sleep(0.5)
    return None


def wait_absent(args):
    deadline = time.time() + args.timeout
    while time.time() < deadline:
        xml = dump_xml()
        if xml and not find_nodes(xml, args):
            return True
        time.sleep(0.5)
    return False


def cmd_texts():
    """Print visible texts for diagnostics (used on UI failures)."""
    xml = dump_xml()
    if not xml:
        print("EMPTY_XML")
        return 1
    nodes = []
    try:
        root = ET.fromstring(xml)
        for node in root.iter("node"):
            text = node.get("text") or ""
            desc = node.get("content-desc") or ""
            rid = (node.get("resource-id") or "").split("/")[-1]
            if text or desc or rid:
                nodes.append(f"{text!r}/{desc!r}/{rid}@{node.get('bounds', '')}")
    except ET.ParseError as e:
        print(f"PARSE_ERR: {e}")
        return 1
    for line in nodes[:40]:
        print(line)
    return 0


def root_screen_bounds(root):
    for node in root.iter("node"):
        b = parse_bounds(node)
        if b:
            return b[2], b[3]
    return SCREEN_W, SCREEN_H


def require_node(root, rid, errors, screen_w, screen_h, check_screen_bounds=True):
    hits = find_by_rid(root, rid)
    if not hits:
        errors.append(f"missing view {rid}")
        return None, None
    b = parse_bounds(hits[0])
    if not b:
        errors.append(f"view {rid} has empty bounds: {hits[0].get('bounds')}")
        return hits[0], None
    x1, y1, x2, y2 = b
    if check_screen_bounds and (x1 < 0 or y1 < 0 or x2 > screen_w or y2 > screen_h):
        errors.append(f"view {rid} bounds {b} outside screen {screen_w}x{screen_h}")
    return hits[0], b


def cmd_audit_workday(expect_holiday, expect_shift):
    xml = dump_xml()
    if not xml:
        print("audit-workday: empty uiautomator dump", file=sys.stderr)
        return 1
    try:
        root = ET.fromstring(xml)
    except ET.ParseError as e:
        print(f"audit-workday: XML parse error: {e}", file=sys.stderr)
        return 1

    screen_w, screen_h = root_screen_bounds(root)
    errors = []

    _, toolbar_b = require_node(root, "workday_type_toolbar", errors, screen_w, screen_h)
    require_node(root, "workday_type_back", errors, screen_w, screen_h)
    title_node, _ = require_node(root, "workday_type_toolbar_title", errors, screen_w, screen_h)
    _, scroll_b = require_node(root, "workday_type_scroll", errors, screen_w, screen_h)
    _, card_b = require_node(
        root, "workday_type_card", errors, screen_w, screen_h, check_screen_bounds=False)
    holiday_row, holiday_b = require_node(
        root, "workday_ring_on_holiday_row", errors, screen_w, screen_h,
        check_screen_bounds=False)
    holiday_sw, _ = require_node(
        root, "workday_ring_on_holiday_switch", errors, screen_w, screen_h,
        check_screen_bounds=False)
    _, bottom_b = require_node(root, "workday_type_bottom", errors, screen_w, screen_h)
    save_btn, save_b = require_node(root, "workday_type_save", errors, screen_w, screen_h)

    radios = find_by_rid(root, "workday_option_radio")
    if len(radios) < 1:
        errors.append("expected workday_option_radio nodes, found 0")

    if toolbar_b and card_b and card_b[1] < toolbar_b[3]:
        errors.append(f"card top {card_b[1]} overlaps toolbar bottom {toolbar_b[3]}")
    if scroll_b and bottom_b and scroll_b[3] > bottom_b[1]:
        errors.append(f"scroll bottom {scroll_b[3]} overlaps bottom bar top {bottom_b[1]}")
    if save_btn is not None:
        if save_btn.get("enabled") != "true":
            errors.append("save button is not enabled")
        if save_btn.get("clickable") != "true":
            errors.append("save button is not clickable")
    if holiday_sw is not None and expect_holiday is not None:
        checked = holiday_sw.get("checked")
        if checked != expect_holiday:
            errors.append(f"expected holiday switch checked={expect_holiday}, got {checked}")
    if holiday_row is not None and holiday_row.get("enabled") != "true":
        errors.append("holiday row is unexpectedly disabled")

    shift_cards = find_by_rid(root, "workday_shift_card")
    shift_b = None
    if expect_shift == "false":
        if shift_cards:
            errors.append("expected workday_shift_card to be hidden when non-shift type selected")
    elif expect_shift == "true":
        _, shift_b = require_node(
            root, "workday_shift_card", errors, screen_w, screen_h, check_screen_bounds=False)
        require_node(root, "shift_cycle_row", errors, screen_w, screen_h, check_screen_bounds=False)
        require_node(
            root, "shift_start_date_row", errors, screen_w, screen_h, check_screen_bounds=False)
        require_node(
            root, "shift_skip_holiday_switch", errors, screen_w, screen_h,
            check_screen_bounds=False)
        require_node(
            root, "shift_days_container", errors, screen_w, screen_h, check_screen_bounds=False)
        if card_b and shift_b and shift_b[1] < card_b[3]:
            errors.append(f"shift card top {shift_b[1]} overlaps workday card bottom {card_b[3]}")

    title_txt = title_node.get("text", "") if title_node is not None else ""
    save_txt = save_btn.get("text", "") if save_btn is not None else ""
    sw_checked = holiday_sw.get("checked", "?") if holiday_sw is not None else "?"
    summary = (f"screen={screen_w}x{screen_h} title={title_txt!r} toolbar={toolbar_b} "
               f"card={card_b} shift_card={shift_b} radios={len(radios)} "
               f"holiday={holiday_b}(checked={sw_checked}) save={save_b}(text={save_txt!r})")
    if errors:
        print(f"FAIL {summary}; errors={'; '.join(errors)}", file=sys.stderr)
        return 1
    print(f"OK {summary}")
    return 0


def cmd_audit_shift():
    xml = dump_xml()
    if not xml:
        print("audit-shift: empty uiautomator dump", file=sys.stderr)
        return 1
    try:
        root = ET.fromstring(xml)
    except ET.ParseError as e:
        print(f"audit-shift: XML parse error: {e}", file=sys.stderr)
        return 1

    screen_w, screen_h = root_screen_bounds(root)
    errors = []
    _, toolbar_b = require_node(root, "shift_toolbar", errors, screen_w, screen_h)
    cancel_node, cancel_b = require_node(root, "shift_cancel", errors, screen_w, screen_h)
    done_node, done_b = require_node(root, "shift_done", errors, screen_w, screen_h)
    require_node(root, "shift_cycle_row", errors, screen_w, screen_h, check_screen_bounds=False)
    require_node(
        root, "shift_start_date_row", errors, screen_w, screen_h, check_screen_bounds=False)
    require_node(
        root, "shift_skip_holiday_switch", errors, screen_w, screen_h, check_screen_bounds=False)
    _, days_card_b = require_node(
        root, "shift_days_card", errors, screen_w, screen_h, check_screen_bounds=False)

    if cancel_node is not None and cancel_node.get("clickable") != "true":
        errors.append("shift_cancel is not clickable")
    if done_node is not None and done_node.get("clickable") != "true":
        errors.append("shift_done is not clickable")

    summary = (f"screen={screen_w}x{screen_h} toolbar={toolbar_b} "
               f"cancel={cancel_b} done={done_b} days_card={days_card_b}")
    if errors:
        print(f"FAIL {summary}; errors={'; '.join(errors)}", file=sys.stderr)
        return 1
    print(f"OK {summary}")
    return 0


def main():
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="command", required=True)
    for name in ("tap", "exists", "absent"):
        p = sub.add_parser(name)
        p.add_argument("--text")
        p.add_argument("--contains")
        p.add_argument("--rid")
        p.add_argument("--desc")
        p.add_argument("--timeout", type=int, default=20)
        p.add_argument("--no-scroll", action="store_true")
    sub.add_parser("texts")
    aw = sub.add_parser("audit-workday")
    aw.add_argument("--expect-holiday", choices=("true", "false"))
    aw.add_argument("--expect-shift", choices=("true", "false"))
    sub.add_parser("audit-shift")
    args = parser.parse_args()

    if args.command == "texts":
        return cmd_texts()
    if args.command == "audit-workday":
        return cmd_audit_workday(args.expect_holiday, args.expect_shift)
    if args.command == "audit-shift":
        return cmd_audit_shift()

    selectors = [args.text, args.contains, args.rid, args.desc]
    if all(v is None for v in selectors):
        print("error: choose a selector (--text/--contains/--rid/--desc)", file=sys.stderr)
        return 2

    if args.command == "absent":
        if wait_absent(args):
            return 0
        print("absent: selector still present before timeout", file=sys.stderr)
        return 1

    node = wait_node(args)
    if node is None:
        print(f"{args.command}: selector not found before timeout", file=sys.stderr)
        return 1
    if args.command == "exists":
        return 0

    point = center(node)
    if point is None:
        print(f"{args.command}: node has no usable bounds", file=sys.stderr)
        return 1
    sh("adb", "shell", "input", "tap", str(point[0]), str(point[1]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
