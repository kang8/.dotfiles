#!/bin/sh
# Draft a handoff to a fresh pane of the same agent without submitting either prompt.
set -eu

# The shortcut uses the focused pane. Tests can pass a pane ID.
if [ $# -gt 0 ]; then info=$(herdr pane get "$1"); else info=$(herdr pane current); fi
pane=$(printf '%s' "$info" | jq -er '.result.pane.pane_id')
agent=$(printf '%s' "$info" | jq -er '.result.pane.agent | select(. == "codex" or . == "claude")') || exit 0
herdr_sid=$(printf '%s' "$info" | jq -er --arg agent "$agent" '
  .result.pane.agent_session | select(.agent == $agent and .kind == "id")
  | .value | strings | select(test("^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\\z"; "i"))') || herdr_sid=
cwd=$(printf '%s' "$info" | jq -er '.result.pane.cwd | strings | select(startswith("/"))')

# A suspended agent keeps its label. Only accept the agent alone or with its editor.
foreground() {
  herdr pane process-info --pane "$1" | jq -er --arg agent "$2" '
    def named($name): .name == $name or ((.argv0 // "") | split("/")[-1]) == $name;
    .result.process_info | select(.foreground_process_group_id and .foreground_process_group_id != .shell_pid)
    # Claude keeps an aspell child running for spellcheck.
    | [.foreground_processes[] | select(.name != "aspell")]
    | (.[] | select(named($agent)) | .pid | numbers) as $pid
    | if length == 1 then $pid
      elif length == 2 then .[] | select(named("nvim") and .pid and .argv[-1])
        | "\($pid):\(.pid):\(.argv[-1])"
      else empty end'
}

# Codex can report idle even with a menu open. Check the visible prompt too.
input_visible() {
  herdr pane read "$1" --source visible | awk -v mark="$2" -v fresh="$3" '
    # macOS awk treats ❯ and › as equal under ==; use index().
    index($0, mark) == 1 { prompt = $0; footer = 0; if (!fresh) dialog = 0 }
    prompt && /[?] for shortcuts|shift[+]tab to cycle|^ +[Gg][Pp][Tt]-.* ·|Context [0-9]+% left/ { footer = 1 }
    /reverse-i-search:|[Ee]sc to cancel|[Ee]nter to (select|confirm)|[Ee]sc to interrupt/ { dialog = 1 }
    # A blank row separates the composer from the wrapped model line and optional hint.
    !fresh && index(mark, "›") && prompt && NF {
      if (/^ +[Gg][Pp][Tt]-/) status = NR > last + 1 ? $0 : ""
      else if (status && /^ +(← for agents · )?[?] for shortcuts *$/) next
      else if (status && NR == last + 1 && sub(/^ +/, "")) status = status $0
      else status = ""
      sub(/ +$/, "", status)
      last = NR
    }
    END {
      if (dialog || prompt ~ /^› \/[a-z-]*$/) exit 2
      if (!prompt || (fresh && (!footer || (index(mark, "›") && prompt !~ /Ask Codex to do anything/)))) exit 1
      n = split(status, item, / *· */)
      if (item[n] !~ /^[[:xdigit:]]{8}(-[[:xdigit:]]{4}){3}-[[:xdigit:]]{12}$/) exit
      for (i = 2; i < n; i++)
        if (item[i] ~ /^Context *([0-9]{1,2}|100)% *left$/) {
          gsub(/[^0-9]/, "", item[i])
          print item[n], item[i]
          break
        }
    }'
}

if [ "$agent" = codex ]; then mark=›; else mark=❯; fi
footer=$(input_visible "$pane" "$mark" 0) || exit 0
sid=${footer%% *}
sid=${sid:-$herdr_sid}
[ -n "$sid" ] || exit 0

codex=${CODEX_HOME:-$HOME/.codex}
codex=${codex%/}
pending=/dev/null
if [ "$agent" = codex ]; then
  set -- "$codex"/sessions/????/??/??/rollout-*-"$sid".jsonl
else
  set -- "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"/projects/*/"$sid".jsonl
  blocked="$HOME/.cache/claude-continue/$sid.txt"
  if [ -f "$blocked" ]; then pending=$blocked; fi
fi
ref="$agent $sid"
if [ "$#" = 1 ] && [ -f "$1" ] && [ -r "$1" ]; then
  ref=$1
elif [ "${footer##* }" = 100 ] && [ "$#" = 1 ] && [ ! -e "$1" ]; then
  ref=
fi

# Herdr can attribute a thread to another pane. Compare its own two reports for switches.
herdr agent get "$pane" | jq -e --arg kind "$agent" --arg sid "$herdr_sid" --arg footer "$footer" '
  .result.agent | (.agent_session.value // "") as $current
  | .agent == $kind and ($current == $sid or ($footer != "" and ($current == "" or $sid == "")))
  and .interactive_ready != false and (.agent_status == "idle" or .agent_status == "done")' >/dev/null || exit 0
pid=$(foreground "$pane" "$agent") || exit 0
case "$pid" in *:*) exit 0 ;; esac
herdr agent send-keys "$pane" ctrl+g >/dev/null

# Ctrl+G writes expanded pastes to the editor file, including a zero-byte empty draft.
i=0
while [ "$i" -lt 100 ]; do
  editor=$(foreground "$pane" "$agent") || editor=
  case "$editor" in
    "$pid":*:*) break ;;
    ""|"$pid") sleep 0.05 ;;
    *) exit 1 ;;
  esac
  i=$((i + 1))
done
[ "$i" -lt 100 ] || exit 1
file=${editor#*:*:}
case "$agent:$file" in
  codex:"$codex"/editor/.tmp*.md | claude:/*/claude-prompt-*.md) ;;
  *) exit 1 ;;
esac
[ -f "$file" ] || exit 1
draft=$(jq -Rs . "$file")
# Recheck both PIDs and the file just before sending one batch of keys.
[ "$(foreground "$pane" "$agent")" = "$editor" ] || exit 1
herdr pane send-keys "$pane" esc : q '!' enter >/dev/null

text=$(printf '%s' "$draft" | jq -er --arg agent "$agent" --arg ref "$ref" --rawfile pending "$pending" '
  if $agent == "claude" then
    sub("\\A(?:#[^\n]*\n|\n)*?# [^\n]*Write your reply below this line[^\n]*\n*"; "")
  else . end
  | if . == "" then $pending else . end
  | if $ref == "" then . else "读一下旧会话的内容（\($ref)）" + (if . == "" then "" else "\n\n" + . end) end
  | select(test("[\u0000\u001b]") | not)
  | if . == "" then "" else "\u001b[200~\(.)\u001b[201~" end')

new=$(herdr pane split "$pane" --direction right --cwd "$cwd" --focus | jq -er '.result.pane.pane_id')
herdr pane run "$new" "$agent" >/dev/null
[ -n "$text" ] || exit 0
# The prompt can appear before Herdr identifies the foreground process.
i=0
while :; do
  if input_visible "$new" "$mark" 1; then
    herdr pane get "$new" | jq -e --arg id "$new" --arg agent "$agent" '
      .result.pane | .pane_id == $id and (.agent == null or .agent == $agent)
      and .agent_status != "blocked" and .agent_status != "working"' >/dev/null
    if target=$(foreground "$new" "$agent"); then break; fi
  else
    [ "$?" -eq 1 ] || exit 1
  fi
  i=$((i + 1))
  [ "$i" -lt 200 ] || exit 1
  sleep 0.05
done
case "$target" in *:*) exit 1 ;; esac
exec herdr pane send-text "$new" "$text"
