#!/usr/bin/env python3
"""Stop hook: rename a default-numbered herdr tab ("3", "✓ 8") after its agents' titles.

Claude detaches a worker here. Codex launches this script detached with --codex-session ID.
`--session-name NAME` (run by statusline-command.sh after /rename) replaces any label.
Every error exits 0 so Claude Code never notices the hook.
"""
import fcntl
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

MAX_LEN = 24
# Status glyphs (tab-status.py ◐ × ✓, later ⏳ 🔥 👀) followed by the tab number
DEFAULT_RE = re.compile(r"^((?:[^\w\s]{1,3}\s+)*)\d+$")
STATUS_PREFIX_RE = re.compile(r"^(?:[^\w\s]{1,3}\s+)*")
ID_RE = re.compile(r"[A-Z][A-Z0-9]+-\d+|!\d+")
PATH_TOKEN_RE = re.compile(r"^[\w.~-]+(?:/[\w.-]+)+$")
GENERIC_TITLE_RE = re.compile(
    r"^(?:claude(?: code)?|codex|zsh|bash|fish|sh|\S+@\S+:.*|[~/].*)$", re.IGNORECASE
)
STATE_DIR = Path.home() / ".cache" / "herdr-tab-namer"
HERDR = os.environ.get("HERDR_BIN_PATH") or "herdr"
# Allow for a late Codex title or a stale label from tab-status.py's 2s tick.
RECHECK_SECONDS = 3


def herdr(*args, timeout=3):
    proc = subprocess.run([HERDR, *args], capture_output=True, text=True, timeout=timeout, check=True)
    return json.loads(proc.stdout)["result"] if proc.stdout.strip() else {}


def current_tab():
    pane_id = os.environ.get("HERDR_PANE_ID")
    tab_id = os.environ["HERDR_TAB_ID"]
    if pane_id:
        # A pane moved by /later keeps its original HERDR_TAB_ID
        try:
            tab_id = herdr("pane", "get", pane_id, timeout=1)["pane"]["tab_id"]
        except Exception:
            pass
    return herdr("tab", "get", tab_id, timeout=1)["tab"]


def default_prefix(label):
    """The status prefix of a default label ("" for "3", "✓ " for "✓ 8"), else None."""
    m = DEFAULT_RE.match((label or "").strip())
    return m.group(1) if m else None


def clean(title):
    title = " ".join((title or "").split())
    if not title or GENERIC_TITLE_RE.match(title):
        return ""
    # "Projects/main 备份" -> "main 备份"
    return " ".join(t.rsplit("/", 1)[-1] if PATH_TOKEN_RE.match(t) else t for t in title.split(" "))


def shorten(text):
    if len(text) <= MAX_LEN:
        return text
    ids = ID_RE.findall(text)
    cut = text[: MAX_LEN - 1]
    space = cut.rfind(" ")
    if space >= MAX_LEN // 2:
        cut = cut[:space]
    cut = cut.rstrip(" /-·:,，") + "…"
    missing = [i for i in ids if i not in cut]
    if missing:
        rest = " ".join(w for w in text.split(" ") if w not in missing)
        return shorten(" ".join(missing) + " " + rest) if rest else " ".join(missing)[:MAX_LEN]
    return cut


def codex_id(pane):
    if pane.get("agent") == "codex":
        return (pane.get("agent_session") or {}).get("value")


def codex_titles(session_ids):
    home = Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex")
    titles = {}
    try:
        with (home / "session_index.jsonl").open("rb") as index:
            for line in index:
                try:
                    row = json.loads(line)
                    if row["id"] in session_ids:
                        # Renames append a new entry for the same session.
                        titles[row["id"]] = " ".join(row["thread_name"].split())
                except (ValueError, KeyError, TypeError, AttributeError):
                    continue
    except OSError:
        pass
    return titles


def build_name(panes, tab_id, own_pane, codex_session):
    panes = [p for p in panes if p.get("tab_id") == tab_id and p.get("agent")]
    panes.sort(key=lambda p: p.get("pane_id") != own_pane)
    ids = {sid for p in panes if (sid := codex_id(p))}
    names = codex_titles(ids) if ids else {}
    if codex_session and not names.get(codex_session):
        return ""
    titles = []
    for p in panes:
        if p["agent"] == "codex":
            t = names.get(codex_id(p))
        else:
            t = clean(p.get("terminal_title_stripped"))
        if t and not any(t.lower() in o.lower() or o.lower() in t.lower() for o in titles):
            titles.append(t)
    if not titles:
        return ""
    name = shorten(titles[0])
    for t in titles[1:]:
        if len(name) + 3 + len(t) > MAX_LEN:
            break
        name += " / " + t
    return name


def worker(tab_id=None, codex_session=None):
    own_pane = os.environ.get("HERDR_PANE_ID")
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    for attempt in range(2):
        panes = herdr("pane", "list")["panes"]
        if codex_session:
            # Moving a pane can invalidate both HERDR_*_ID values.
            matches = [p for p in panes if codex_id(p) == codex_session]
            if len(matches) != 1 or (tab_id and matches[0]["tab_id"] != tab_id):
                return
            tab_id = matches[0]["tab_id"]
            own_pane = matches[0]["pane_id"]
        if attempt == 0:
            lock = open(STATE_DIR / f"{re.sub(r'[^A-Za-z0-9]', '_', tab_id)}.lock", "w")
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError:
                return  # another pane of this tab is already renaming it
        label = herdr("tab", "get", tab_id)["tab"]["label"]
        prefix = default_prefix(label)
        if prefix is None:
            return
        name = build_name(panes, tab_id, own_pane, codex_session)
        if name:
            herdr("tab", "rename", tab_id, prefix + name)
            with open(STATE_DIR / "renames.log", "a", encoding="utf-8") as log:
                log.write(f"{time.strftime('%F %T')} {tab_id} {label!r} -> {prefix + name!r}\n")
        elif not codex_session:
            return  # Claude retries on the next Stop.
        if attempt == 0:
            time.sleep(RECHECK_SECONDS)


def apply_session_name(name):
    """Name this pane's tab after its /rename session name, replacing any label but the status glyphs."""
    name = shorten(" ".join(name.split()))
    if not name:
        return
    for attempt in range(2):
        tab = current_tab()
        label = tab.get("label") or ""
        prefix = STATUS_PREFIX_RE.match(label).group(0)
        if label[len(prefix):] == name:
            return
        herdr("tab", "rename", tab["tab_id"], prefix + name)
        with open(STATE_DIR / "renames.log", "a", encoding="utf-8") as log:
            log.write(f"{time.strftime('%F %T')} {tab['tab_id']} {label!r} -> {prefix + name!r} (/rename)\n")
        if attempt == 0:
            time.sleep(RECHECK_SECONDS)


def main():
    if os.environ.get("HERDR_ENV") != "1":
        return
    if sys.argv[1:2] == ["--codex-session"]:
        if sys.argv[2]:
            worker(codex_session=sys.argv[2])
        return
    if not os.environ.get("HERDR_TAB_ID"):
        return
    if sys.argv[1:2] == ["--session-name"]:
        STATE_DIR.mkdir(parents=True, exist_ok=True)
        apply_session_name(sys.argv[2])
        return
    try:
        sys.stdin.read()
    except Exception:
        pass
    tab = current_tab()
    if default_prefix(tab.get("label")) is None:
        return
    subprocess.Popen(
        [sys.executable, "-I", os.path.abspath(__file__), "--worker", tab["tab_id"]],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )


if __name__ == "__main__":
    try:
        worker(tab_id=sys.argv[2]) if sys.argv[1:2] == ["--worker"] else main()
    except Exception:
        pass
    sys.exit(0)
