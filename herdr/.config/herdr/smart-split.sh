#!/bin/sh
# Bound to cmd+n in config.toml. Splits the focused pane along its longer
# visual axis (accounting for terminal cells being ~2x taller than wide),
# with min-width/min-height guards so panes don't get crushed too narrow/short.
set -u

layout=$(herdr pane layout) || exit 1

read -r pane dir <<EOF
$(printf '%s' "$layout" | jq -r '
  .result.layout as $l
  | ($l.panes[] | select(.pane_id == $l.focused_pane_id)) as $p
  | $p.rect.width as $w
  | $p.rect.height as $h
  | (
      if $w < 120 and $h >= 24 then "down"
      elif $h < 24 and $w >= 120 then "right"
      elif ($w * 10) >= ($h * 22) then "right"
      else "down"
      end
    ) as $dir
  | "\($p.pane_id) \($dir)"
')
EOF

[ -n "${pane:-}" ] && [ -n "${dir:-}" ] || exit 1

exec herdr pane split "$pane" --direction "$dir" --focus
