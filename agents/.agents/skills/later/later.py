#!/usr/bin/env python3
"""Park Herdr tabs in a shared "Later" workspace, bring them back, or list them (/later)."""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

LATER_LABEL = "Later"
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
PRIORITY = {"🔥": 0, "👀": 1, "⏳": 2}
# herdr/tab-status.py prefixes ◐ × ✓; strip them too so they are not frozen behind the marker.
STATUS_GLYPHS = "◐×✓"
MARKER_RE = re.compile(rf"^(?:[⏳🔥👀{STATUS_GLYPHS}]\s*)+")
STATUS_RE = re.compile(rf"^[{STATUS_GLYPHS}]\s*")
STATE_PATH = Path.home() / ".cache" / "herdr-later" / "state.json"


def run_herdr(*args: str) -> dict:
    proc = subprocess.run(["herdr", *args], capture_output=True, text=True)
    if proc.returncode != 0:
        err = (proc.stderr or proc.stdout).strip()
        raise RuntimeError(f"herdr {' '.join(args)} failed: {err}")
    out = proc.stdout.strip()
    return json.loads(out) if out else {}


def load_state() -> dict:
    try:
        data = json.loads(STATE_PATH.read_text(encoding="utf-8"))
        if isinstance(data, dict) and isinstance(data.get("tabs"), dict):
            return data
    except Exception:
        pass
    return {"tabs": {}}


def save_state(state: dict) -> None:
    STATE_PATH.parent.mkdir(parents=True, exist_ok=True)
    STATE_PATH.write_text(json.dumps(state, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def strip_marker(label: str) -> str:
    return MARKER_RE.sub("", label or "").strip()


def extract_marker(label: str) -> str | None:
    label = STATUS_RE.sub("", label or "")
    return next((m for m in MARKERS if label.startswith(m)), None)


def workspaces() -> dict[str, dict]:
    return {w["workspace_id"]: w for w in run_herdr("workspace", "list")["result"].get("workspaces", [])}


def find_later_workspace() -> dict | None:
    return next((w for w in workspaces().values() if w.get("label") == LATER_LABEL), None)


def get_tab(tab_id: str) -> dict:
    return run_herdr("tab", "get", tab_id)["result"]["tab"]


def current_tab_id() -> str:
    pane_id = os.environ.get("HERDR_PANE_ID")
    if os.environ.get("HERDR_ENV") != "1" or not pane_id:
        raise RuntimeError("Not inside a Herdr pane; pass --tab <tab_id> (see `later.py list`).")
    # A moved pane keeps resolving its original HERDR_PANE_ID for its own processes.
    return run_herdr("pane", "get", pane_id)["result"]["pane"]["tab_id"]


def tab_layout(tab_id: str) -> dict:
    panes = run_herdr("pane", "list")["result"].get("panes", [])
    any_pane = next(p["pane_id"] for p in panes if p["tab_id"] == tab_id)
    return run_herdr("pane", "layout", "--pane", any_pane)["result"]["layout"]


def split_tree(layout: dict):
    """Rebuild the split tree from pane rects: a pane id, or (direction, ratio, first, second)."""
    rects = {p["pane_id"]: p["rect"] for p in layout["panes"]}
    splits = layout.get("splits", [])

    def build(ids: list[str]):
        if len(ids) == 1:
            return ids[0]
        x0 = min(rects[i]["x"] for i in ids)
        y0 = min(rects[i]["y"] for i in ids)
        x1 = max(rects[i]["x"] + rects[i]["width"] for i in ids)
        y1 = max(rects[i]["y"] + rects[i]["height"] for i in ids)
        split = next(
            (s for s in splits
             if (s["rect"]["x"], s["rect"]["y"], s["rect"]["x"] + s["rect"]["width"],
                 s["rect"]["y"] + s["rect"]["height"]) == (x0, y0, x1, y1)),
            {"direction": "right", "ratio": 0.5},
        )
        axis, lo, size = ("x", x0, x1 - x0) if split["direction"] == "right" else ("y", y0, y1 - y0)
        starts = sorted({rects[i][axis] for i in ids if rects[i][axis] > lo})
        first = ids[:1]
        if starts:
            cut = min(starts, key=lambda s: abs(s - (lo + size * split["ratio"])))
            first = [i for i in ids if rects[i][axis] < cut]
        second = [i for i in ids if i not in first]
        return (split["direction"], split["ratio"], build(first), build(second))

    return build([p["pane_id"] for p in layout["panes"]])


def first_leaf(node) -> str:
    return node if isinstance(node, str) else first_leaf(node[2])


def relocate(tab_id: str, tab_label: str, first_move: list[str]) -> dict:
    """Move every pane of tab_id into one new tab, keeping the split layout; returns the first moved pane."""
    tree = split_tree(tab_layout(tab_id))
    head = run_herdr("pane", "move", first_leaf(tree), *first_move)["result"]["move_result"]["pane"]
    new_ids = {first_leaf(tree): head["pane_id"]}

    def place(node) -> None:
        if isinstance(node, str):
            return
        direction, ratio, a, b = node
        moved = run_herdr(
            "pane", "move", first_leaf(b), "--tab", head["tab_id"], "--split", direction,
            "--target-pane", new_ids[first_leaf(a)], "--ratio", str(ratio), "--no-focus",
        )["result"]["move_result"]["pane"]
        new_ids[first_leaf(b)] = moved["pane_id"]
        place(a)
        place(b)

    place(tree)
    run_herdr("tab", "rename", head["tab_id"], tab_label)
    return head


def parse_tab_flag(args: list[str]) -> tuple[str | None, list[str]]:
    if "--tab" in args:
        i = args.index("--tab")
        return args[i + 1], args[:i] + args[i + 2:]
    return None, args


def cmd_mark(args: list[str]) -> int:
    tab_id, args = parse_tab_flag(args)
    tab = get_tab(tab_id or current_tab_id())
    marker = "⏳"
    if args and args[0].lower() in ALIASES:
        marker = ALIASES[args[0].lower()]
        args = args[1:]
    note = " ".join(args).strip()
    clean_label = strip_marker(tab.get("label", "")) or str(tab.get("number", tab["tab_id"]))
    label = f"{marker} {clean_label}"
    state = load_state()
    later = find_later_workspace()

    if later and tab["workspace_id"] == later["workspace_id"]:
        # Already parked: only update marker and note.
        run_herdr("tab", "rename", tab["tab_id"], label)
        entry = state["tabs"].setdefault(tab["tab_id"], {"clean_tab_label": clean_label})
        entry["marker"] = marker
        entry["note"] = note or entry.get("note", "")
        save_state(state)
        print(json.dumps({"action": "updated", "tab_id": tab["tab_id"], "tab_label": label}, ensure_ascii=False))
        return 0

    origin = workspaces()[tab["workspace_id"]]
    placeholder = None
    if not later:
        created = run_herdr("workspace", "create", "--label", LATER_LABEL, "--cwd", str(Path.home()), "--no-focus")
        later = created["result"]["workspace"]
        placeholder = created["result"]["tab"]["tab_id"]

    head = relocate(tab["tab_id"], label, ["--new-tab", "--workspace", later["workspace_id"], "--label", label, "--no-focus"])
    if placeholder:
        # workspace create always opens a shell tab; drop it once the parked tab exists.
        run_herdr("tab", "close", placeholder)

    state["tabs"][head["tab_id"]] = {
        "clean_tab_label": clean_label,
        "marker": marker,
        "note": note,
        "origin_workspace_id": origin["workspace_id"],
        "origin_workspace_label": origin.get("label", ""),
        "marked_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
    }
    save_state(state)
    print(json.dumps({
        "action": "parked", "tab_id": head["tab_id"], "tab_label": label, "note": note,
        "from_workspace": origin.get("label", origin["workspace_id"]),
    }, ensure_ascii=False))
    return 0


def cmd_done(args: list[str]) -> int:
    tab_id, _ = parse_tab_flag(args)
    tab = get_tab(tab_id or current_tab_id())
    later = find_later_workspace()
    if not later or tab["workspace_id"] != later["workspace_id"]:
        raise RuntimeError(f"Tab {tab['tab_id']} is not in the {LATER_LABEL} workspace.")

    state = load_state()
    entry = state["tabs"].pop(tab["tab_id"], {})
    clean_label = entry.get("clean_tab_label") or strip_marker(tab.get("label", "")) or str(tab["number"])
    origin_id = entry.get("origin_workspace_id")
    origin_label = entry.get("origin_workspace_label") or clean_label
    live = workspaces()
    if origin_id not in live:
        # The origin closes when its last tab is parked; reuse a same-label workspace if one came back.
        origin_id = next((w for w, v in live.items() if v.get("label") == origin_label), None)
    if origin_id:
        first_move = ["--new-tab", "--workspace", origin_id, "--label", clean_label, "--focus"]
    else:
        first_move = ["--new-workspace", "--label", origin_label, "--tab-label", clean_label, "--focus"]

    head = relocate(tab["tab_id"], clean_label, first_move)
    save_state(state)
    print(json.dumps({
        "action": "resumed", "tab_id": head["tab_id"], "tab_label": clean_label,
        "workspace": origin_label, "recreated_workspace": origin_id is None,
    }, ensure_ascii=False))
    return 0


def cmd_list() -> int:
    later = find_later_workspace()
    state = load_state()
    tabs = run_herdr("tab", "list", "--workspace", later["workspace_id"])["result"].get("tabs", []) if later else []
    live = {t["tab_id"] for t in tabs}
    if set(state["tabs"]) - live:
        state["tabs"] = {k: v for k, v in state["tabs"].items() if k in live}
        save_state(state)
    items = []
    for t in tabs:
        entry = state["tabs"].get(t["tab_id"], {})
        items.append({
            "marker": extract_marker(t.get("label", "")) or entry.get("marker", "⏳"),
            "tab_id": t["tab_id"],
            "tab_label": t.get("label", ""),
            "agent_status": t.get("agent_status", "unknown"),
            "pane_count": t.get("pane_count", 1),
            "from_workspace": entry.get("origin_workspace_label", ""),
            "note": entry.get("note", ""),
            "marked_at": entry.get("marked_at", ""),
        })
    items.sort(key=lambda x: (PRIORITY.get(x["marker"], 9), x["marked_at"]))
    print(json.dumps({"count": len(items), "items": items}, ensure_ascii=False, indent=2))
    return 0


def main(argv: list[str]) -> int:
    sub = argv[0].lower() if argv else ""
    if sub in ("done", "clear", "unmark", "off", "resume"):
        return cmd_done(argv[1:])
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
