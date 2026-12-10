#!/bin/sh
# Rex port of ~/.config/herdr/continue-session.sh: open a fresh Claude Code pane beside BLOCK, drafted to read the old session plus the old draft.
# The old draft comes from ctrl+g's editor (pastes expanded), else the prompt idle-compact-nudge.py blocked.
# Usage: continue-session.sh BLOCK (init.lua passes the focused block)
set -u
# The Rex server starts actions without LANG or the shell's PATH.
export LANG=en_US.UTF-8 PATH="/opt/homebrew/bin:$HOME/.local/bin:/usr/bin:/bin"

block=$1
proc=$(rex block call -b "$block" process)
[ "$(printf '%s' "$proc" | jq -r '.foreground.argv0 // empty')" = claude ] || exit 0
cwd=$(printf '%s' "$proc" | jq -r '.foreground.cwd')
pid=$(printf '%s' "$proc" | jq -r '.foreground.pid')
sid=$(rex block call -b "$block" program_resume_records |
  jq -r '[.records[] | select(.program == "claude") | .command | index("--resume") as $i | select($i) | .[$i + 1]][0] // empty')
[ -n "$sid" ] || exit 1

# Start the new Claude first; it boots while the old draft is copied.
new=$(rex split -b "$block" --split=right -c "$cwd" --json | jq -r '.block_ids[0]') || exit 1
rex send --submit -b "$new" claude

dir="$HOME/.cache/claude-continue"
mkdir -p "$dir"
draft="$dir/$sid.draft"
rm -f "$draft"
# ctrl+g opens the draft in nvim; save a copy and quit without touching the draft.
rex send-key -b "$block" ctrl+g
i=0
# Rex reports claude as the foreground while its editor runs, so look for the editor among claude's children.
# Keys sent once nvim owns the terminal queue up for it, even before it draws.
while [ $i -lt 50 ] && ! pgrep -qP "$pid" vim; do
  sleep 0.1
  i=$((i + 1))
done
# Type the commands: a paste in nvim's normal mode would land in the buffer.
rex send-key -b "$block" escape
rex send -b "$block" ":noautocmd w! $draft"
rex send-key -b "$block" enter
rex send -b "$block" ":q!"
rex send-key -b "$block" enter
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

# Type once the input box is drawn.
i=0
while [ $i -lt 100 ] && ! rex capture -b "$new" --trim | grep -q '^❯'; do
  sleep 0.1
  i=$((i + 1))
done

text=$(printf '读一下 %s 中的内容\n\n%s' "$sid" "$prompt")
exec rex send -b "$new" "$text"
