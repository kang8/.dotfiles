#!/usr/bin/env python3
"""Track verification runs per session and repo, and gate `git commit` on them.

  verify-gate.py record   PostToolUse(Bash|Skill): store successful verification runs
  verify-gate.py gate     PreToolUse(Bash): check a `git commit` against those runs

Mode: $CLAUDE_VERIFY_GATE, else the first word of ~/.claude/verify-gate.mode,
else "observe". off = do nothing; observe = log only; enforce = block a commit
with no verification, no `[skip-verify: <reason>]` and non-doc changes, but let
the 3rd blocked attempt per session and repo through.

Bash runs that exit non-zero fire PostToolUseFailure, so `record` only sees passing runs.
Every internal error exits 0: a broken hook must never block a commit.
"""
import fcntl
import json
import os
import re
import shlex
import sys
import time

HOME = os.path.expanduser("~")
STATE_DIR = os.path.join(HOME, ".claude", "state", "verify-gate")
LOG_FILE = os.path.join(HOME, ".claude", "logs", "verify-gate.jsonl")
MODE_FILE = os.path.join(HOME, ".claude", "verify-gate.mode")
MODES = ("off", "observe", "enforce")
ESCAPE_AFTER = 2  # blocked attempts before the next one goes through
STATE_TTL = 7 * 86400

SKIP_RE = re.compile(r"\[skip-verify:\s*([^\]]*\S)\s*\]")
HEREDOC_RE = re.compile(r"<<-?\s*['\"]?([A-Za-z_][A-Za-z0-9_]*)")
SEP_RE = re.compile(r"(&&|\|\||[;|\n])")
DOC_RE = re.compile(
    r"(\.(md|mdx|markdown|rst|txt|adoc)$|(^|/)(docs?|wiki|logs)/|(^|/)(LICENSE|CHANGELOG|AUTHORS|CODEOWNERS)[^/]*$)",
    re.IGNORECASE,
)
CONFIG_RE = re.compile(r"\.(json|jsonc|ya?ml|toml|ini|cfg|conf|env\.example)$|(^|/)\.[^/]+rc$|(^|/)\.gitignore$")

# Tools recognized by their own name; value: kind, or {subcommand: kind}.
TOOLS = {
    "tsc": "types", "vue-tsc": "types", "mypy": "types", "pyright": "types", "basedpyright": "types",
    "vitest": "test", "jest": "test", "pytest": "test", "phpunit": "test", "mocha": "test", "playwright": {"test": "test"},
    "eslint": "lint", "oxlint": "lint", "shellcheck": "lint", "phpstan": "lint", "psalm": "lint",
    "stylelint": "lint", "actionlint": "lint", "hadolint": "lint", "yamllint": "lint",
    "markdownlint": "lint", "markdownlint-cli2": "lint",
    "ruff": {"check": "lint"}, "biome": {"check": "lint", "lint": "lint", "ci": "lint"},
    "sqlfluff": {"lint": "lint", "parse": "lint"},
    "prek": {"run": "lint"}, "pre-commit": {"run": "lint"},
    "dbt": {"build": "test", "test": "test", "compile": "build", "parse": "build"},
    "go": {"test": "test", "vet": "lint", "build": "build"},
    "cargo": {"test": "test", "check": "types", "clippy": "lint", "build": "build"},
    "vite": {"build": "build"}, "next": {"build": "build"}, "turbo": {"build": "build", "test": "test", "lint": "lint"},
}
# package.json / Makefile script names, reached through pnpm/npm/yarn/bun/make.
SCRIPTS = [
    (re.compile(r"^(test|tests|vitest|jest|e2e)(:.*)?$"), "test"),
    (re.compile(r"^(lint|eslint|biome|format:check|prettier:check)(:.*)?$"), "lint"),
    (re.compile(r"^(typecheck|type-check|types|check-types|tsc)(:.*)?$"), "types"),
    (re.compile(r"^(build)(:.*)?$"), "build"),
    (re.compile(r"^(check|verify|ci)(:.*)?$"), "check"),
]
RUNNERS = {"pnpm", "npm", "yarn", "bun", "npx", "pnpx", "bunx", "uvx", "uv", "poetry", "pdm", "hatch", "rye", "make"}
RUNNER_VERBS = {"run", "exec", "dlx", "x"}
VALUE_OPTS = {"--filter", "-F", "-C", "--dir", "--prefix", "--cwd", "-w", "--workspace", "--with", "--project", "--directory", "-f"}
DIR_OPTS = {"-C", "--dir", "--prefix", "--cwd", "--directory", "--project"}
WRAPPERS = {"time", "nice", "command", "env", "exec"}
QUERY_FLAGS = {"--help", "-h", "--version", "--watch"}
GIT_VALUE_OPTS = {"-C", "-c", "--git-dir", "--work-tree", "--namespace", "--exec-path"}


def mode():
    m = os.environ.get("CLAUDE_VERIFY_GATE", "").strip().lower()
    if not m:
        try:
            with open(MODE_FILE) as f:
                m = (f.read().split() or [""])[0].lower()
        except OSError:
            pass
    return m if m in MODES else "observe"


def drop_heredocs(cmd):
    """Remove heredoc bodies so their lines are not read as commands."""
    out, end = [], None
    for line in cmd.split("\n"):
        if end is not None:
            if line.strip() == end:
                end = None
            continue
        out.append(line)
        m = HEREDOC_RE.search(line)
        if m:
            end = m.group(1)
    return "\n".join(out)


def segments(cmd):
    """Yield (tokens, next_separator) for each simple command in `cmd`."""
    parts = SEP_RE.split(drop_heredocs(cmd))
    for i in range(0, len(parts), 2):
        text = parts[i].strip().lstrip("(").rstrip(")").strip()
        sep = parts[i + 1] if i + 1 < len(parts) else ""
        if not text:
            continue
        try:
            tokens = shlex.split(text, comments=True)
        except ValueError:
            tokens = text.split()
        if tokens:
            yield tokens, sep


def resolve(path, base):
    path = os.path.expanduser(path)
    if not os.path.isabs(path):
        if not base:
            return None
        path = os.path.join(base, path)
    path = os.path.normpath(path)
    return path if os.path.isdir(path) else None


def classify(tokens, base):
    """Return (tool, kind, dir) when `tokens` run a verification, else None."""
    t = list(tokens)
    while t and re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", t[0]):
        t.pop(0)
    while t and t[0] in WRAPPERS:
        if t[0] == "command" and t[1:2] in (["-v"], ["-V"]):
            return None
        t.pop(0)
        while t and (re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", t[0]) or t[0].startswith("-")):
            t.pop(0)
    if t and t[0] == "timeout":
        t = t[2:]
    if not t or any(a in QUERY_FLAGS for a in t):
        return None
    d, via_runner = base, False

    def strip_opts():
        nonlocal d
        while t and t[0].startswith("-"):
            opt = t.pop(0)
            key, _, val = opt.partition("=")
            if key in VALUE_OPTS and not val and t:
                val = t.pop(0)
            if key in DIR_OPTS and val:
                d = resolve(val, d) or d

    if t[0] in ("python", "python3") and len(t) > 2 and t[1] == "-m":
        t = t[2:]
    elif os.path.basename(t[0]) in RUNNERS:
        via_runner = True
        t.pop(0)
        strip_opts()
        if t and t[0] in RUNNER_VERBS:
            t.pop(0)
            strip_opts()
    if not t:
        return None
    name = os.path.basename(t[0])
    sub = next((a for a in t[1:] if not a.startswith("-")), "")
    spec = TOOLS.get(name)
    if isinstance(spec, dict):
        kind = spec.get(sub)
        if name == "ruff" and not kind and sub == "format" and "--check" in t:
            kind = "lint"
        return (f"{name} {sub}", kind, d) if kind else None
    if spec:
        return name, spec, d
    if name == "prettier" and ("--check" in t or "-c" in t):
        return name, "lint", d
    if via_runner:
        for rx, kind in SCRIPTS:
            if rx.match(name):
                return name, kind, d
    return None


def walk(cmd, cwd):
    """Yield (tokens, sep, dir) per segment, following plain `cd DIR`."""
    d = cwd
    for tokens, sep in segments(cmd):
        if tokens[0] == "cd":
            d = resolve(tokens[1], d) if len(tokens) == 2 else None
            continue
        if tokens[0] in ("pushd", "popd"):
            d = None
        yield tokens, sep, d


_tops = {}


def toplevel(d):
    if not d:
        return None
    if d not in _tops:
        import subprocess

        try:
            p = subprocess.run(["git", "-C", d, "rev-parse", "--show-toplevel"],
                               capture_output=True, text=True, timeout=1.5)
            _tops[d] = p.stdout.strip() if p.returncode == 0 else None
        except Exception:
            _tops[d] = None
    return _tops[d]


def state_path(session):
    return os.path.join(STATE_DIR, re.sub(r"[^A-Za-z0-9_-]", "_", session) + ".json")


class State:
    """The session's state file, held under an exclusive lock."""

    def __init__(self, session):
        os.makedirs(STATE_DIR, exist_ok=True)
        self.path = state_path(session)
        self.fd = os.open(self.path, os.O_RDWR | os.O_CREAT, 0o600)
        fcntl.flock(self.fd, fcntl.LOCK_EX)
        raw = os.read(self.fd, 1 << 20)
        try:
            self.data = json.loads(raw) if raw.strip() else {}
        except ValueError:
            self.data = {}
        self.new = not raw.strip()

    def repo(self, top):
        return self.data.setdefault(top, {"verified": {}, "blocked": 0})

    def save(self):
        blob = json.dumps(self.data, ensure_ascii=False).encode()
        os.lseek(self.fd, 0, os.SEEK_SET)
        os.ftruncate(self.fd, 0)
        os.write(self.fd, blob)

    def close(self):
        os.close(self.fd)


def log(event):
    event = {"ts": time.strftime("%Y-%m-%dT%H:%M:%S%z"), **event}
    os.makedirs(os.path.dirname(LOG_FILE), exist_ok=True)
    with open(LOG_FILE, "a") as f:
        f.write(json.dumps(event, ensure_ascii=False) + "\n")


def prune():
    now = time.time()
    for name in os.listdir(STATE_DIR):
        p = os.path.join(STATE_DIR, name)
        try:
            if now - os.path.getmtime(p) > STATE_TTL:
                os.remove(p)
        except OSError:
            pass


def record(data):
    tool = data.get("tool_name")
    session = data.get("session_id") or ""
    cwd = data.get("cwd") or None
    hits = []  # (top, tool, kind, piped)
    if tool == "Skill":
        skill = str((data.get("tool_input") or {}).get("skill") or "")
        if "verify" in skill.split(":")[-1]:
            top = toplevel(cwd)
            if top:
                hits.append((top, f"skill:{skill}", "skill", False))
    elif tool == "Bash":
        resp = data.get("tool_response")
        if isinstance(resp, dict) and resp.get("interrupted"):
            return
        if not isinstance(resp, (dict, type(None))):
            return  # failed call: tool_response is the error text
        segs = list(walk((data.get("tool_input") or {}).get("command") or "", cwd))
        for i, (tokens, _, d) in enumerate(segs):
            # The exit status covers a run only through `&&` to the end; `|` makes it unknown
            after = [s for _, s, _ in segs[i:] if s]
            if any(s not in ("&&", "|") for s in after) or (i and segs[i - 1][1] == "||"):
                continue
            hit = classify(tokens, d)
            top = hit and toplevel(hit[2])
            if top:
                hits.append((top, hit[0], hit[1], "|" in after))
    if not hits or not session:
        return
    st = State(session)
    try:
        now = int(time.time())
        for top, name, kind, piped in hits:
            st.repo(top)["verified"][name] = {"kind": kind, "at": now, "piped": piped}
        st.save()
        if st.new:
            prune()
    finally:
        st.close()
    for top, name, kind, piped in hits:
        log({"event": "verify", "session_id": session, "agent_id": data.get("agent_id"),
             "repo": top, "tool": name, "kind": kind, "piped": piped})


def commit_message(tokens, d):
    """Text of -m/-F arguments; -F files are read when they resolve."""
    out, it = [], iter(tokens)
    for a in it:
        if a in ("-m", "--message", "-F", "--file"):
            val = next(it, "")
        elif a.startswith(("--message=", "--file=")):
            val = a.split("=", 1)[1]
            a = a.split("=", 1)[0]
        elif re.match(r"^-[a-zA-Z]*m.+", a) and not a.startswith("--"):
            out.append(a.split("m", 1)[1])
            continue
        else:
            continue
        if a in ("-F", "--file") and val not in ("-", ""):
            p = val if os.path.isabs(val) else os.path.join(d or "", val)
            try:
                with open(p) as f:
                    val = f.read(65536)
            except OSError:
                pass
        out.append(val)
    return "\n".join(out)


def changed_files(top, include_worktree):
    import subprocess

    files = set()
    cmds = [["git", "-C", top, "diff", "--cached", "--name-only"]]
    if include_worktree:
        cmds.append(["git", "-C", top, "diff", "--name-only"])
    for c in cmds:
        try:
            p = subprocess.run(c, capture_output=True, text=True, timeout=1.5)
        except Exception:
            return None
        if p.returncode != 0:
            return None
        files.update(x for x in p.stdout.splitlines() if x)
    return sorted(files)


def category(files):
    if not files:
        return "unknown"
    if all(DOC_RE.search(f) for f in files):
        return "docs"
    if all(DOC_RE.search(f) or CONFIG_RE.search(f) for f in files):
        return "config"
    return "code"


def find_commit(cmd, cwd):
    """Return (commit tokens, repo dir, verifications chained before it with &&)."""
    inline, prev = [], ""
    for tokens, sep, d in walk(cmd, cwd):
        if tokens[0] == "git":
            i, gd = 1, d
            while i < len(tokens) and tokens[i].startswith("-"):
                key = tokens[i].split("=", 1)[0]
                if key in GIT_VALUE_OPTS and "=" not in tokens[i]:
                    if key == "-C" and i + 1 < len(tokens):
                        gd = resolve(tokens[i + 1], gd)
                    i += 1
                i += 1
            if i < len(tokens) and tokens[i] == "commit":
                args = tokens[i + 1:]
                if any(a in ("--help", "-h", "--dry-run") for a in args):
                    return None
                return args, gd, inline
        hit = classify(tokens, d)
        if hit and sep == "&&" and prev != "||":
            inline.append(hit[0])
        elif sep != "&&":
            inline = []
        prev = sep
    return None


def gate(data, m):
    cmd = (data.get("tool_input") or {}).get("command") or ""
    found = find_commit(cmd, data.get("cwd") or None)
    if not found:
        return 0
    args, d, inline = found
    top = toplevel(d)
    if not top:
        return 0
    session = data.get("session_id") or ""
    skip = SKIP_RE.search(commit_message(args, d) or "") or SKIP_RE.search(cmd)
    all_flag = any(a == "--all" or re.fullmatch(r"-[b-zA-Z]*a[a-zA-Z]*", a) for a in args)
    files = changed_files(top, all_flag)
    cat = category(files)

    st = State(session)
    try:
        repo = st.repo(top)
        now = int(time.time())
        verified = [{"tool": k, "kind": v["kind"], "age_s": now - v["at"], "piped": v.get("piped", False)}
                    for k, v in sorted(repo["verified"].items(), key=lambda kv: -kv[1]["at"])]
        verified += [{"tool": t, "kind": "inline", "age_s": 0, "piped": False} for t in inline]
        if verified:
            decision = "verified"
        elif skip:
            decision = "skip-verify"
        elif cat == "docs":
            decision = "docs-only"
        elif m == "observe":
            decision = "would-block"
        elif repo["blocked"] >= ESCAPE_AFTER:
            decision = "escape"
            repo["blocked"] = 0
        else:
            decision = "block"
            repo["blocked"] += 1
        blocked_count = repo["blocked"]
        st.save()
    finally:
        st.close()

    log({"event": "commit", "mode": m, "decision": decision, "session_id": session,
         "agent_id": data.get("agent_id"), "repo": top, "verified": verified or "none",
         "category": cat, "files": len(files) if files is not None else None,
         "skip_reason": skip.group(1) if skip else None})

    if decision != "block":
        return 0
    print(
        f"BLOCKED by verify-gate (enforce): this session has run no verification in {top}.\n"
        "Run the repo's checks first (tsc, vitest, pytest, pnpm lint/test/build, sqlfluff lint, prek run, ...), "
        "then commit again.\n"
        "If no check applies, put `[skip-verify: <reason>]` in the commit message.\n"
        f"Blocked {blocked_count} of {ESCAPE_AFTER}; after {ESCAPE_AFTER} blocks in this session and repo the next commit goes through and is logged.",
        file=sys.stderr,
    )
    return 2


def main():
    raw = sys.stdin.read()
    m = mode()
    if m == "off" or len(sys.argv) < 2:
        return 0
    if sys.argv[1] == "gate" and "commit" not in raw:
        return 0
    try:
        data = json.loads(raw)
        if sys.argv[1] == "record":
            record(data)
        elif sys.argv[1] == "gate":
            return gate(data, m)
    except Exception as e:
        try:
            log({"event": "error", "mode": m, "stage": sys.argv[1], "error": repr(e)[:300]})
        except Exception:
            pass
    return 0


sys.exit(main())
