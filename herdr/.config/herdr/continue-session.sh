#!/bin/sh
# Opens a fresh Claude Code pane beside the focused one, drafted to read the old session plus the old draft.
# The old draft comes from ctrl+g's editor (pastes expanded), else the prompt idle-compact-nudge.py blocked.
set -u

# Optional pane id argument for testing; the key binding acts on the focused pane.
if [ $# -gt 0 ]; then info=$(herdr pane get "$1"); else info=$(herdr pane current); fi || exit 1
[ "$(printf '%s' "$info" | jq -r '.result.pane.agent // empty')" = claude ] || exit 0
pane=$(printf '%s' "$info" | jq -r '.result.pane.pane_id')
cwd=$(printf '%s' "$info" | jq -r '.result.pane.cwd')
sid=$(printf '%s' "$info" | jq -r '.result.pane.agent_session.value // empty')
[ -n "$sid" ] || exit 1

# Start the new Claude first; it boots while the old draft is copied.
new=$(herdr pane split "$pane" --direction right --cwd "$cwd" | jq -r '.result.pane.pane_id') || exit 1
herdr pane focus --pane "$pane" --direction right >/dev/null
herdr pane run "$new" claude >/dev/null

dir="$HOME/.cache/claude-continue"
mkdir -p "$dir"
draft="$dir/$sid.draft"
rm -f "$draft"
# ctrl+g opens the draft in nvim; save a copy and quit without touching the draft.
herdr pane send-keys "$pane" ctrl+g >/dev/null
i=0
# Keys sent once nvim owns the terminal queue up for it, even before it draws.
while [ $i -lt 50 ] && ! herdr pane process-info --pane "$pane" | jq -e '.result.process_info.foreground_processes[] | select(.argv0 | test("vim"))' >/dev/null; do
  sleep 0.1
  i=$((i + 1))
done
herdr pane send-keys "$pane" esc >/dev/null
herdr pane send-text "$pane" ":noautocmd w! $draft" >/dev/null
herdr pane send-keys "$pane" enter >/dev/null
herdr pane send-text "$pane" ":q!" >/dev/null
herdr pane send-keys "$pane" enter >/dev/null
i=0
while [ $i -lt 50 ] && [ ! -f "$draft" ]; do
  sleep 0.1
  i=$((i + 1))
done

# Claude Code prepends its last response as "# " lines, ending at "Write your reply below this line"; drop them.
prompt=$(awk '
  { lines[NR] = $0 }
  /^# .*Write your reply below this line/ { cut = NR }
  END { start = cut + 1; while (start <= NR && lines[start] == "") start++; for (i = start; i <= NR; i++) print lines[i] }
' "$draft" 2>/dev/null)
rm -f "$draft"
pending="$dir/$sid.txt"
if [ -z "$prompt" ] && [ -f "$pending" ]; then
  prompt=$(cat "$pending")
fi
rm -f "$pending"

# Type once the input box is drawn (~0.3s); herdr's idle status lags ~4s behind it.
i=0
while [ $i -lt 100 ] && ! herdr pane read "$new" --source visible | grep -q '^❯'; do
  sleep 0.1
  i=$((i + 1))
done

text=$(printf '读一下 %s 中的内容\n\n%s' "$sid" "$prompt")
exec herdr pane send-text "$new" "$text"
