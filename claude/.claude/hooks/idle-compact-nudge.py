#!/usr/bin/env python3
"""UserPromptSubmit hook: nudge /compact when a large context sits idle past the cache TTL.

The main conversation's prompt cache lasts CLAUDE_CODE_PROMPT_CACHE_TTL (5m or 1h,
default 5m). After a longer idle gap the next turn rewrites the whole context into
the cache, so a 300k-token session pays for 300k tokens
of cache writes. Compacting first makes that rewrite much smaller.

- Prompts typed by the user: block once per idle gap with a hint; resending the
  same prompt goes through.
- Prompts from other sessions (briefs, dispatcher, hand-backs, task
  notifications) are never blocked; they only get a visible warning.
"""
import json
import os
import sys
import time
from datetime import datetime

CTX_LIMIT = 150_000  # tokens
IDLE_SECONDS = 60 * 60 if os.environ.get("CLAUDE_CODE_PROMPT_CACHE_TTL") == "1h" else 5 * 60
TAIL_BYTES = 2_000_000
AUTOMATED_PREFIXES = (
    "Another Claude session",
    "Dispatcher",
    "Brief from",
    "Pane worker",
    "Read and execute the brief",
    "Read and follow",
    "<task-notification",
    "<cross-session-message",
    "<agent-message",
)


def last_usage(path):
    with open(path, "rb") as f:
        f.seek(0, os.SEEK_END)
        f.seek(max(0, f.tell() - TAIL_BYTES))
        lines = f.read().decode("utf-8", "ignore").splitlines()
    for line in reversed(lines):
        if '"usage"' not in line:
            continue
        try:
            e = json.loads(line)
        except ValueError:
            continue
        m = e.get("message")
        if e.get("type") != "assistant" or not isinstance(m, dict) or not m.get("usage"):
            continue
        u = m["usage"]
        ctx = sum(u.get(k) or 0 for k in ("input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"))
        ts = datetime.fromisoformat(e["timestamp"].replace("Z", "+00:00")).timestamp()
        return ctx, ts
    return None


def main():
    try:
        data = json.load(sys.stdin)
        # Any later submit makes a saved blocked prompt stale.
        pending = os.path.expanduser(f"~/.cache/claude-continue/{data.get('session_id', 'x')}.txt")
        if os.path.exists(pending):
            os.remove(pending)
        prompt = (data.get("prompt") or "").strip()
        if prompt.startswith("/"):
            return
        found = last_usage(data["transcript_path"])
    except Exception:
        return
    if not found:
        return
    ctx, ts = found
    idle = time.time() - ts
    if ctx < CTX_LIMIT or idle < IDLE_SECONDS:
        return

    msg = (
        f"上下文 {ctx // 1000}k，已空闲 {int(idle // 60)} 分钟，缓存已过期："
        f"这一轮会把 {ctx // 1000}k 整段重写进缓存。"
    )
    if prompt.startswith(AUTOMATED_PREFIXES):
        print(json.dumps({"systemMessage": msg + " 来自其他会话的消息不拦截。"}, ensure_ascii=False))
        return

    marker = os.path.join(
        os.environ.get("TMPDIR", "/tmp"), f"idle-compact-nudge.{data.get('session_id', 'x')}"
    )
    try:
        if float(open(marker).read()) == ts:
            return  # already warned for this idle gap; let the resend through
    except (OSError, ValueError):
        pass
    with open(marker, "w") as f:
        f.write(repr(ts))
    # continue-session.sh (cmd+shift+i in herdr and Rex) drafts this prompt into a new pane.
    os.makedirs(os.path.dirname(pending), exist_ok=True)
    with open(pending, "w") as f:
        f.write(data.get("prompt") or "")
    print(json.dumps({
        "decision": "block",
        "reason": msg + " 按 cmd+shift+i 在新 pane 里续接（自动填好“读一下本会话 + 这条消息”）；"
        "或先 /compact；不想压缩就直接重发这条消息。",
    }, ensure_ascii=False))


main()
