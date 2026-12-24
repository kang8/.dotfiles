"""A Codex statusline provider using newline-delimited MCP over stdio."""

import json
import os
import sys


URI = "ui://context-footer/footer"
TOOL = {
    "name": "statusline",
    "title": "Context footer",
    "description": "Show current context usage and configured fields in the Codex footer.",
    "inputSchema": {"type": "object", "properties": {}},
    "_meta": {
        "openai/ui": {"entrypoints": [{"type": "statusline", "resourceUri": URI}]}
    },
}


def tokens(value):
    if value is None:
        return "—"
    if value < 1000:
        return str(value)
    divisor, unit = (1_000_000, "M") if value >= 999_500 else (1000, "K")
    number = value / divisor
    return (f"{number:.0f}" if number >= 100 else f"{number:.1f}".removesuffix(".0")) + unit


def weekly_limit(account):
    for limit in account.get("rate_limits") or []:
        if limit.get("limit_id") != "codex":
            continue
        for window in (limit.get("primary_limit"), limit.get("secondary_limit")):
            if window and window.get("window_minutes") == 10080:
                used = window.get("used_percent")
                if used is not None:
                    return f"weekly {max(0, 100 - used):.0f}% left"


def render(state):
    thread = state.get("thread") or {}
    model = thread.get("model") or {}
    name = model.get("display_name") or model.get("id")
    reasoning = model.get("reasoning_level")
    cwd = (thread.get("workspace") or {}).get("cwd", "")
    home = os.environ.get("HOME")
    if home and (cwd == home or cwd.startswith(home + "/")):
        cwd = "~" + cwd[len(home):]
    reviewer = (thread.get("approval") or {}).get("reviewer")
    approval = {"auto-review": "Approve for me", "user": "Ask for approval"}.get(reviewer)

    usage = thread.get("usage") or {}
    context = usage.get("context") or {}
    used = context.get("used_tokens")
    size = context.get("context_window_size") or None
    counts = f"{tokens(used)}/{tokens(size)}" if used is not None or size else None
    cost = (usage.get("cost") or {}).get("total_cost_usd")
    fields = {
        "thread-id": ("thread", thread.get("id")),
        "model-with-reasoning": ("model", f"{name} {reasoning}" if name and reasoning else name),
        "current-dir": ("path", cwd),
        "approval-mode": ("mode", approval),
        "used-tokens": ("usage", counts),
        "estimated-thread-cost": ("usage", f"${cost:.2f}" if cost is not None else None),
        "weekly-limit": ("limit", weekly_limit(state.get("account") or {})),
    }
    children = []
    for item in (state.get("config") or {}).get("statusline_items") or []:
        if item == "context-remaining":
            item = "used-tokens"
        color, value = fields.pop(item, (None, None))
        if value:
            if children:
                children.append("·")
            children.append({"type": "text", "props": {"color": "status-" + color}, "children": [value]})
    if not children:
        return None
    return {
        "type": "row",
        "props": {"gap": 1, "rowGap": 0, "wrap": "wrap"},
        "children": children,
    }


def respond(method, params):
    if method == "initialize":
        return {
            "protocolVersion": "2025-06-18",
            "capabilities": {"tools": {}, "resources": {}},
            "serverInfo": {"name": "context-footer", "version": "1.0"},
        }
    if method == "ping":
        return {}
    if method == "tools/list":
        return {"tools": [TOOL]}
    if method == "tools/call":
        if params.get("name") != TOOL["name"]:
            raise ValueError("Unknown tool name")
        return {
            "content": [{"type": "text", "text": f"The statusline resource is {URI}."}]
        }
    if method == "resources/list":
        return {
            "resources": [
                {"name": "footer", "uri": URI, "mimeType": "application/json"}
            ]
        }
    if method == "resources/templates/list":
        return {"resourceTemplates": []}
    if method == "resources/read":
        if params.get("uri") != URI:
            raise ValueError("Unknown resource URI")
        state = params.get("_meta", {}).get("com.openai/codex-statusline-state", {})
        return {
            "contents": [
                {
                    "uri": URI,
                    "mimeType": "application/json",
                    "text": json.dumps(render(state), ensure_ascii=False),
                }
            ]
        }
    raise KeyError(method)


def main():
    for line in sys.stdin.buffer:
        reply = {"jsonrpc": "2.0", "id": None}
        try:
            request = json.loads(line)
            if not isinstance(request, dict) or not isinstance(
                request.get("method"), str
            ):
                reply["error"] = {"code": -32600, "message": "Invalid request"}
            elif "id" not in request:
                continue
            else:
                reply["id"] = request["id"]
                reply["result"] = respond(request["method"], request.get("params", {}))
        except json.JSONDecodeError:
            reply["error"] = {"code": -32700, "message": "Parse error"}
        except KeyError:
            reply["error"] = {"code": -32601, "message": "Method not found"}
        except (TypeError, ValueError, AttributeError):
            reply["error"] = {"code": -32602, "message": "Invalid parameters"}
        print(json.dumps(reply), flush=True)


if __name__ == "__main__":
    main()
