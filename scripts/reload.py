#!/usr/bin/env python3
"""Move open Claude Code sessions onto the junban plugin you have installed.

A Claude Code session loads its plugins when it starts and keeps that copy:
after an update, a session opened last week still runs last week's hooks, and
a session opened before junban was installed runs none. /reload-plugins moves
it to the installed copy, so the heartbeat (summary.sh) types that for you.

It types only into a Claude Code window whose agent is idle (✓ already looked
at), that no one has on screen, and whose input box is empty; and only once
per window for each installed version. state.sh records the plugin folder a
session runs from in @junban_plugin, so up-to-date sessions are left alone.
@junban-update off turns this off too. Every path exits 0.
"""
import json
import os
import sys
import time

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from handoff import input_empty, opt, tmux  # noqa: E402
from restore import descends, sessions  # noqa: E402

EVERY = 60  # seconds between two scans


def installed():
    """Where the installed junban plugin lives, or "" if it is not installed."""
    path = os.path.join(os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude"),
                        "plugins", "installed_plugins.json")
    try:
        with open(path) as fh:
            rows = (json.load(fh).get("plugins") or {}).get("junban@junban") or []
    except Exception:
        return ""
    rows = [r for r in rows if isinstance(r, dict) and r.get("installPath")]
    row = next((r for r in rows if r.get("scope") == "user"), rows[0] if rows else {})
    return row.get("installPath") or ""


def main():
    if opt("@junban-update", "stable") == "off":
        return
    now = time.time()
    try:
        last = float(opt("@junban-reload-scan-at", "0"))
    except ValueError:
        last = 0
    if now - last < EVERY:
        return
    tmux("set", "-g", "@junban-reload-scan-at", str(int(now)))
    want = installed()
    if not want or not os.path.isdir(want):
        return
    live = sessions()
    rows = tmux("list-panes", "-a", "-F",
                "#{session_name}\t#{window_id}\t#{pane_id}\t#{pane_pid}\t#{@junban}"
                "\t#{@junban_plugin}\t#{@junban_reloaded}\t#{window_active}\t#{session_attached}")
    for row in rows.splitlines():
        sess, wid, pane, ppid, state, root, sent, active, attached = (row.split("\t") + [""] * 9)[:9]
        if root == want or sent == want or state != "idle":
            continue
        # A session from another copy (claude --plugin-dir, a test checkout) keeps it.
        if root and "/plugins/cache/" not in root:
            continue
        if active == "1" and attached not in ("", "0"):
            continue
        if not any(descends(r.get("pid"), ppid) for r in live.get(f"{sess}:{wid}.{pane}", [])):
            continue
        if not input_empty(pane):
            continue
        tmux("set", "-w", "-t", pane, "@junban_reloaded", want)
        tmux("send-keys", "-t", pane, "-l", "/reload-plugins")
        time.sleep(0.3)
        tmux("send-keys", "-t", pane, "Enter")


try:
    main()
except Exception:
    pass
