#!/usr/bin/env python3
"""Mark/unmark/list Herdr tabs and panes for deferred handling (/later)."""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

MARKERS = ("⏳", "🔥", "👀")
ALIASES = {
    "⏳": "⏳",
    "wait": "⏳",
    "later": "⏳",
    "🔥": "🔥",
    "urgent": "🔥",
    "hot": "🔥",
    "!": "🔥",
    "👀": "👀",
    "review": "👀",
    "check": "👀",
    "look": "👀",
}
# herdr/tab-status.py prefixes ◐ × ✓; strip them too so they are not frozen behind the marker.
STATUS_GLYPHS = "◐×✓"
MARKER_RE = re.compile(rf"^(?:[⏳🔥👀{STATUS_GLYPHS}]\s*)+")
STATUS_RE = re.compile(rf"^[{STATUS_GLYPHS}]\s*")
STATE_PATH = Path.home() / ".cache" / "herdr-later" / "state.json"


def run_herdr(*args: str) -> dict:
    proc = subprocess.run(
        ["herdr", *args],
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        err = (proc.stderr or proc.stdout).strip()
        raise RuntimeError(f"herdr {' '.join(args)} failed: {err}")
    out = proc.stdout.strip()
    if not out:
        return {}
    return json.loads(out)


def load_state() -> dict:
    if not STATE_PATH.exists():
        return {"panes": {}}
    try:
        data = json.loads(STATE_PATH.read_text(encoding="utf-8"))
        if isinstance(data, dict) and isinstance(data.get("panes"), dict):
            return data
    except Exception:
        pass
    return {"panes": {}}


def save_state(state: dict) -> None:
    STATE_PATH.parent.mkdir(parents=True, exist_ok=True)
    STATE_PATH.write_text(
        json.dumps(state, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )


def strip_marker(label: str) -> str:
    return MARKER_RE.sub("", label or "").strip()


def extract_marker(label: str) -> str | None:
    if not label:
        return None
    label = STATUS_RE.sub("", label)
    for m in MARKERS:
        if label.startswith(m):
            return m
    return None


def get_current_context() -> tuple[dict, dict]:
    if os.environ.get("HERDR_ENV") != "1":
        raise RuntimeError(
            "Not running inside a Herdr pane (HERDR_ENV!=1). "
            "Use `later.py list` to inspect marked tabs from anywhere."
        )
    pane_id = os.environ.get("HERDR_PANE_ID")
    if pane_id:
        pane = run_herdr("pane", "get", pane_id)["result"]["pane"]
    else:
        pane = run_herdr("pane", "current", "--current")["result"]["pane"]
    tab = run_herdr("tab", "get", pane["tab_id"])["result"]["tab"]
    return pane, tab


def cmd_mark(args: list[str]) -> int:
    pane, tab = get_current_context()
    marker = "⏳"
    note_parts = list(args)
    if note_parts and note_parts[0].lower() in ALIASES:
        marker = ALIASES[note_parts[0].lower()]
        note_parts = note_parts[1:]
    elif note_parts and note_parts[0] in ALIASES:
        marker = ALIASES[note_parts[0]]
        note_parts = note_parts[1:]
    note = " ".join(note_parts).strip()

    tab_id = tab["tab_id"]
    pane_id = pane["pane_id"]
    workspace_id = tab["workspace_id"]
    pane_count = int(tab.get("pane_count", 1))
    clean_tab_label = strip_marker(tab.get("label", "")) or str(tab.get("number", tab_id))
    new_tab_label = f"{marker} {clean_tab_label}"

    run_herdr("tab", "rename", tab_id, new_tab_label)

    pane_renamed = False
    if pane_count > 1:
        base_pane = note or strip_marker(pane.get("terminal_title_stripped", "")) or pane_id
        if len(base_pane) > 40:
            base_pane = base_pane[:39] + "…"
        run_herdr("pane", "rename", pane_id, f"{marker} {base_pane}")
        pane_renamed = True

    state = load_state()
    state["panes"][pane_id] = {
        "pane_id": pane_id,
        "tab_id": tab_id,
        "workspace_id": workspace_id,
        "marker": marker,
        "note": note,
        "clean_tab_label": clean_tab_label,
        "pane_renamed": pane_renamed,
        "marked_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
    }
    save_state(state)

    print(
        json.dumps(
            {
                "action": "marked",
                "marker": marker,
                "tab_id": tab_id,
                "tab_label": new_tab_label,
                "pane_id": pane_id,
                "pane_renamed": pane_renamed,
                "note": note,
            },
            ensure_ascii=False,
        )
    )
    return 0


def cmd_done() -> int:
    pane, tab = get_current_context()
    tab_id = tab["tab_id"]
    pane_id = pane["pane_id"]
    clean_tab_label = strip_marker(tab.get("label", "")) or str(tab.get("number", tab_id))

    state = load_state()
    entry = state["panes"].pop(pane_id, None)

    if entry and entry.get("pane_renamed"):
        try:
            run_herdr("pane", "rename", "--clear", pane_id)
        except RuntimeError:
            pass

    # Check if any other live pane in the same tab is still marked
    live_panes = {
        p["pane_id"]
        for p in run_herdr("pane", "list")["result"].get("panes", [])
    }
    remaining_in_tab = [
        v for pid, v in state["panes"].items()
        if pid in live_panes and v.get("tab_id") == tab_id
    ]
    save_state(state)

    if remaining_in_tab:
        # Keep the highest-priority remaining marker on the tab
        priority = {"🔥": 0, "👀": 1, "⏳": 2}
        remaining_in_tab.sort(key=lambda v: priority.get(v.get("marker", "⏳"), 9))
        next_marker = remaining_in_tab[0].get("marker", "⏳")
        new_tab_label = f"{next_marker} {clean_tab_label}"
        run_herdr("tab", "rename", tab_id, new_tab_label)
        tab_cleared = False
    else:
        run_herdr("tab", "rename", tab_id, clean_tab_label)
        new_tab_label = clean_tab_label
        tab_cleared = True

    print(
        json.dumps(
            {
                "action": "cleared",
                "tab_id": tab_id,
                "tab_label": new_tab_label,
                "tab_cleared": tab_cleared,
                "pane_id": pane_id,
                "remaining_marked_panes_in_tab": len(remaining_in_tab),
            },
            ensure_ascii=False,
        )
    )
    return 0


def cmd_list() -> int:
    workspaces = {
        w["workspace_id"]: w.get("label", w["workspace_id"])
        for w in run_herdr("workspace", "list")["result"].get("workspaces", [])
    }
    tabs = run_herdr("tab", "list")["result"].get("tabs", [])
    panes = run_herdr("pane", "list")["result"].get("panes", [])

    panes_by_tab: dict[str, list[dict]] = {}
    live_pane_ids: set[str] = set()
    for p in panes:
        live_pane_ids.add(p["pane_id"])
        panes_by_tab.setdefault(p["tab_id"], []).append(p)

    state = load_state()
    # Prune closed panes
    pruned = {pid: v for pid, v in state["panes"].items() if pid in live_pane_ids}
    if len(pruned) != len(state["panes"]):
        state["panes"] = pruned
        save_state(state)

    items = []
    for t in tabs:
        marker = extract_marker(t.get("label", ""))
        tab_id = t["tab_id"]
        tab_entries = [v for v in state["panes"].values() if v.get("tab_id") == tab_id]
        if not marker and not tab_entries:
            continue
        marker = marker or tab_entries[0].get("marker", "⏳")
        ws_id = t["workspace_id"]
        tab_panes = panes_by_tab.get(tab_id, [])
        notes = [
            {"pane_id": e["pane_id"], "marker": e.get("marker", marker), "note": e.get("note", ""), "marked_at": e.get("marked_at", "")}
            for e in tab_entries
        ]
        items.append(
            {
                "marker": marker,
                "workspace_id": ws_id,
                "workspace": workspaces.get(ws_id, ws_id),
                "tab_id": tab_id,
                "tab_label": t.get("label", ""),
                "agent_status": t.get("agent_status", "unknown"),
                "pane_count": t.get("pane_count", len(tab_panes)),
                "pane_ids": [p["pane_id"] for p in tab_panes],
                "notes": notes,
            }
        )

    priority = {"🔥": 0, "👀": 1, "⏳": 2}
    items.sort(key=lambda x: (priority.get(x["marker"], 9), x["workspace"], x["tab_id"]))
    print(json.dumps({"count": len(items), "items": items}, ensure_ascii=False, indent=2))
    return 0


def main(argv: list[str]) -> int:
    if not argv:
        return cmd_mark([])
    sub = argv[0].lower()
    if sub in ("done", "clear", "unmark", "off"):
        return cmd_done()
    if sub in ("list", "ls"):
        return cmd_list()
    if sub == "mark":
        return cmd_mark(argv[1:])
    return cmd_mark(argv)


if __name__ == "__main__":
    try:
        raise SystemExit(main(sys.argv[1:]))
    except Exception as exc:
        print(json.dumps({"error": str(exc)}, ensure_ascii=False), file=sys.stderr)
        raise SystemExit(1)
