#!/usr/bin/env python3
# herdr 0.9.5 draws no agent state in the tab bar; prefix tab labels with it.
# Also titles the kitty OS window after the focused pane's task, for Timing.
# launchd keeps this running: herdr/Library/LaunchAgents/local.herdr-tab-status.plist
import json
import os
import signal
import socket
import subprocess
import sys
import time

# Same glyphs as [ui] status_indicators = "symbols"
GLYPHS = {"working": "◐", "blocked": "×", "done": "✓"}
PREFIXES = tuple(f"{glyph} " for glyph in GLYPHS.values())
CODEX_LABELS = {"working": "▶ 运行中 · codex", "blocked": "⚠ 等确认 · codex"}
ERRORS = (subprocess.SubprocessError, OSError, ValueError, KeyError)
INTERVAL_SECONDS = 2
SOCKET_PATH = os.environ.get(
    "HERDR_SOCKET_PATH", os.path.expanduser("~/.config/herdr/herdr.sock")
)
# Pane titles that name the shell or a file rather than a task
SHELL_TITLES = {"zsh", "-zsh", "bash", "-bash", "fish", "sh", "login"}


def herdr(*args):
    result = subprocess.run(
        ["herdr", *args], capture_output=True, text=True, check=True, timeout=10
    )
    return json.loads(result.stdout)["result"]


def request(method, params=None):
    # The herdr CLI has no command for client.window_title.*; speak the socket API
    with socket.socket(socket.AF_UNIX) as sock:
        sock.settimeout(10)
        sock.connect(SOCKET_PATH)
        message = {"id": "tab-status", "method": method, "params": params or {}}
        sock.sendall(json.dumps(message).encode() + b"\n")
        buffer = b""
        while not buffer.endswith(b"\n"):
            chunk = sock.recv(65536)
            if not chunk:
                break
            buffer += chunk
    response = json.loads(buffer)
    if "error" in response:
        raise ValueError(f"{method}: {response['error']}")
    return response["result"]


def strip_prefix(label):
    for prefix in PREFIXES:
        if label.startswith(prefix):
            return label[len(prefix) :]
    return label


def sync_tabs(clear):
    for tab in herdr("tab", "list")["tabs"]:
        glyph = None if clear else GLYPHS.get(tab["agent_status"])
        base = strip_prefix(tab["label"])
        wanted = f"{glyph} {base}" if glyph else base
        if wanted != tab["label"]:
            herdr("tab", "rename", tab["tab_id"], wanted)


def sync_panes(panes, clear):
    for pane in panes:
        label = pane.get("label") or None
        if label and label not in CODEX_LABELS.values():
            continue
        wanted = None
        if not clear and pane.get("agent") == "codex":
            wanted = CODEX_LABELS.get(pane.get("agent_status"))
        if wanted != label:
            try:
                herdr("pane", "rename", pane["pane_id"], wanted or "--clear")
            except ERRORS as error:
                # A pane can close between the snapshot and the rename.
                print(f"tab-status: pane: {error}", file=sys.stderr, flush=True)


def window_title(snapshot):
    workspace = next(
        (w["label"] for w in snapshot["workspaces"] if w["focused"]), "herdr"
    )
    pane = next(
        (p for p in snapshot["panes"] if p["pane_id"] == snapshot["focused_pane_id"]),
        {},
    )
    task = (pane.get("terminal_title_stripped") or "").strip()
    codex_placeholder = pane.get("agent") == "codex" and (
        not task
        or task.lower() == "codex"
        or task == os.path.basename((pane.get("cwd") or "").rstrip("/"))
    )
    if (
        codex_placeholder
        or task in SHELL_TITLES
        or task.startswith(("/", "~", "%"))
        or task == workspace
    ):
        tab = next(
            (t for t in snapshot["tabs"] if t["tab_id"] == snapshot["focused_tab_id"]),
            {},
        )
        task = strip_prefix(tab.get("label", "")).strip()
        # Unnamed tabs carry their number as the label
        if task.isdigit():
            task = ""
    return f"{task} - {workspace}" if task else workspace


last_title = None


def sync_window_title(snapshot):
    global last_title
    title = window_title(snapshot)
    if title != last_title:
        result = request("client.window_title.set", {"title": title})
        # With no client attached nothing was set; retry once one attaches
        if result.get("reason") != "no_foreground_client":
            last_title = title


def sync(clear=False):
    global last_title
    try:
        sync_tabs(clear)
    except ERRORS as error:
        # The server may be down or restarting; retry on the next tick
        print(f"tab-status: {error}", file=sys.stderr, flush=True)
    try:
        snapshot = request("session.snapshot")["snapshot"]
        sync_panes(snapshot["panes"], clear)
        if not clear:
            sync_window_title(snapshot)
    except ERRORS as error:
        # Resend on the next tick, since a restarted server forgets the title
        last_title = None
        print(f"tab-status: session: {error}", file=sys.stderr, flush=True)


def stop(_signum, _frame):
    # Leave plain labels and herdr's own window title behind when launchd stops the job
    try:
        sync(clear=True)
    finally:
        try:
            request("client.window_title.clear")
        finally:
            sys.exit(0)


signal.signal(signal.SIGTERM, stop)
signal.signal(signal.SIGINT, stop)

while True:
    sync()
    time.sleep(INTERVAL_SECONDS)
