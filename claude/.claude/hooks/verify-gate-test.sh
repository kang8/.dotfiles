#!/usr/bin/env bash
# Self-test for verify-gate.py: feeds fake hook payloads under a throwaway HOME.
set -u
hook="$(cd "$(dirname "$0")" && pwd)/verify-gate.py"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home" GIT_CONFIG_GLOBAL=/dev/null
mkdir -p "$HOME"
repo="$tmp/repo" docs="$tmp/docs"
for r in "$repo" "$docs"; do
  git init -q "$r" && git -C "$r" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
done
echo 'x' >"$repo/a.ts" && git -C "$repo" add a.ts
echo 'x' >"$docs/README.md" && git -C "$docs" add README.md
log="$HOME/.claude/logs/verify-gate.jsonl"
pass=0 fail=0

payload() { # event tool session cwd command-or-skill
  python3 -I -c 'import json,sys; e,t,s,c,x=sys.argv[1:]
inp={"skill":x} if t=="Skill" else {"command":x}
d={"hook_event_name":e,"tool_name":t,"session_id":s,"cwd":c,"tool_input":inp}
if e=="PostToolUse" and t=="Bash": d["tool_response"]={"stdout":"","stderr":"","interrupted":False,"isImage":False}
print(json.dumps(d))' "$@"
}
run() { # mode event tool session cwd cmd -> sets rc
  payload "$2" "$3" "$4" "$5" "$6" | CLAUDE_VERIFY_GATE="$1" python3 -I "$hook" "$([ "$2" = PreToolUse ] && echo gate || echo record)" 2>"$tmp/err"
  rc=$?
}
last() { tail -1 "$log" | python3 -I -c "import json,sys; print(json.load(sys.stdin).get('$1'))"; }
check() { # name expected actual
  if [ "$2" = "$3" ]; then pass=$((pass + 1)); echo "ok   $1"; else fail=$((fail + 1)); echo "FAIL $1: want '$2' got '$3'"; fi
}
commit="git commit -m 'feat: x'"

# off: nothing logged, never blocks
run off PreToolUse Bash s-off "$repo" "$commit"
check "off allows" 0 "$rc"
check "off writes no log" no "$([ -s "$log" ] && echo yes || echo no)"

# observe: unverified commit passes, logged as would-block / none
run observe PreToolUse Bash s-obs "$repo" "$commit"
check "observe allows unverified" 0 "$rc"
check "observe logs would-block" would-block "$(last decision)"
check "observe logs verified=none" none "$(last verified)"
check "observe classifies code" code "$(last category)"

# default mode (no env, no file) is observe
payload PreToolUse Bash s-def "$repo" "$commit" | env -u CLAUDE_VERIFY_GATE python3 -I "$hook" gate; rc=$?
check "default mode allows" 0 "$rc"
check "default mode is observe" observe "$(last mode)"

# record: passing runs are stored, non-verification commands are not
run observe PostToolUse Bash s-obs "$repo" "cd $repo && pnpm --filter web vitest run 2>&1 | tail -20"
check "record vitest" vitest "$(last tool)"
check "record piped flag" True "$(last piped)"
n=$(wc -l <"$log" | tr -d " ")
run observe PostToolUse Bash s-obs "$repo" "ls && echo pytest && pnpm install"
check "ignore non-verification" "$n" "$(wc -l <"$log" | tr -d " ")"
run observe PostToolUse Bash s-obs "$repo" "pnpm lint || true"
check "ignore 'x || true'" "$n" "$(wc -l <"$log" | tr -d " ")"
run observe PostToolUse Bash s-obs "$repo" "cat > t.sh <<'EOF'
pytest tests/
EOF"
check "ignore heredoc body" "$n" "$(wc -l <"$log" | tr -d " ")"
run observe PostToolUse Bash s-obs "$repo" "shellcheck x.sh; echo rc=\$?"
check "ignore 'x; echo'" "$n" "$(wc -l <"$log" | tr -d " ")"
run observe PostToolUse Bash s-obs "$repo" "command -v pytest && which tsc"
check "ignore 'command -v'" "$n" "$(wc -l <"$log" | tr -d " ")"
run observe PostToolUse Bash s-obs "$repo" "tsc --help"
check "ignore --help" "$n" "$(wc -l <"$log" | tr -d " ")"
for c in "npx tsc --noEmit" "python3 -m pytest -q" "uv run pytest" "sqlfluff lint models/" "pnpm run build" "make test" "prek run --all-files" "ruff check ." "dbt build -s x"; do
  n=$(wc -l <"$log")
  run observe PostToolUse Bash s-mix "$repo" "$c"
  check "record '$c'" $((n + 1)) "$(wc -l <"$log" | tr -d ' ')"
done
run observe PostToolUse Skill s-skill "$repo" "verify"
check "record verify skill" skill:verify "$(last tool)"
run observe PreToolUse Bash s-obs "$repo" "$commit"
check "observe logs verified commit" verified "$(last decision)"

# enforce: block twice, let the third through, then start counting again
for i in 1 2; do
  run enforce PreToolUse Bash s-enf "$repo" "$commit"
  check "enforce blocks attempt $i" 2 "$rc"
  check "enforce logs block $i" block "$(last decision)"
done
check "block message names skip-verify" yes "$(grep -q skip-verify "$tmp/err" && echo yes || echo no)"
run enforce PreToolUse Bash s-enf "$repo" "$commit"
check "enforce escape on attempt 3" 0 "$rc"
check "enforce logs escape" escape "$(last decision)"
run enforce PreToolUse Bash s-enf "$repo" "$commit"
check "counter resets after escape" 2 "$rc"

# enforce: exemptions
run enforce PreToolUse Bash s-skip "$repo" "git commit -m 'chore: bump [skip-verify: lockfile only]'"
check "skip-verify allows" 0 "$rc"
check "skip-verify reason logged" "lockfile only" "$(last skip_reason)"
run enforce PreToolUse Bash s-heredoc "$repo" "git commit -F - <<'EOF'
fix: x

[skip-verify: generated file]
EOF"
check "skip-verify in heredoc allows" 0 "$rc"
run enforce PreToolUse Bash s-docs "$docs" "$commit"
check "docs-only allows" 0 "$rc"
check "docs-only logged" docs-only "$(last decision)"
run enforce PreToolUse Bash s-inline "$repo" "pnpm test && git add -A && git commit -m x"
check "inline 'test && commit' allows" 0 "$rc"
run enforce PreToolUse Bash s-semi "$tmp" "pnpm test; git -C $repo commit -m x"
check "'test; commit' still blocks" 2 "$rc"
run enforce PostToolUse Bash s-ver "$tmp" "cd $repo && pnpm tsc --noEmit"
run enforce PreToolUse Bash s-ver "$tmp" "git -C $repo commit -m x"
check "verified session allows (git -C)" 0 "$rc"
run enforce PreToolUse Bash s-other "$repo" "git status && git log --oneline -3"
check "non-commit untouched" 0 "$rc"
run enforce PreToolUse Bash s-other "$repo" "git commit --help"
check "commit --help untouched" 0 "$rc"
check "no internal errors logged" 0 "$(grep -c '"event": "error"' "$log")"

echo "passed $pass, failed $fail"
[ "$fail" -eq 0 ]
