#!/usr/bin/env python3
# herdr 0.9.5 draws no agent state in the tab bar; prefix tab labels with it.
# launchd keeps this running: herdr/Library/LaunchAgents/local.herdr-tab-status.plist
import json
import signal
import subprocess
import sys
import time

# Same glyphs as [ui] status_indicators = "symbols"
GLYPHS = {"working": "◐", "blocked": "×", "done": "✓"}
PREFIXES = tuple(f"{glyph} " for glyph in GLYPHS.values())
INTERVAL_SECONDS = 2


def herdr(*args):
    result = subprocess.run(
        ["herdr", *args], capture_output=True, text=True, check=True, timeout=10
    )
    return json.loads(result.stdout)["result"]


def strip_prefix(label):
    for prefix in PREFIXES:
        if label.startswith(prefix):
            return label[len(prefix) :]
    return label


def sync(clear=False):
    for tab in herdr("tab", "list")["tabs"]:
        glyph = None if clear else GLYPHS.get(tab["agent_status"])
        base = strip_prefix(tab["label"])
        wanted = f"{glyph} {base}" if glyph else base
        if wanted != tab["label"]:
            herdr("tab", "rename", tab["tab_id"], wanted)


def stop(_signum, _frame):
    # Leave plain labels behind when launchd stops the job
    try:
        sync(clear=True)
    finally:
        sys.exit(0)


signal.signal(signal.SIGTERM, stop)
signal.signal(signal.SIGINT, stop)

while True:
    try:
        sync()
    except (subprocess.SubprocessError, OSError, ValueError, KeyError) as error:
        # The server may be down or restarting; retry on the next tick
        print(f"tab-status: {error}", file=sys.stderr, flush=True)
    time.sleep(INTERVAL_SECONDS)
