---
name: rename-tab
description: Rename the calling Herdr tab from the current conversation. Run only on explicit user invocation.
disable-model-invocation: true
---

Run only when the user explicitly invokes rename-tab. Work in the calling
pane yourself. Stop unless `HERDR_ENV=1`.

This skill takes no arguments. Use only the current conversation to name
the latest substantive task in a few words in the user's language. Ignore
the rename request itself. Keep useful project identifiers and omit secrets.
If there is no clear topic, leave the title unchanged and say why.

Read `~/Projects/main/docs/delegation.md` before locating the pane. Run the
following in one shell with the chosen title safely quoted as a literal.
The helper verifies the caller even when the inherited tab ID is stale.
If it fails, report the error and stop. Never fall back to the focused tab.

```sh
set -eu
test "${HERDR_ENV:-}" = 1
title='chosen title'
pane=$(~/Projects/main/bin/herdr-pane)
tab=$(herdr pane get "$pane" | jq -er '.result.pane.tab_id | select(length > 0)')
herdr tab rename "$tab" "$title"
herdr tab get "$tab" | jq -e --arg title "$title" '
  .result.tab.label | . == $title or (sub("^[◐×✓] "; "") == $title)'
```

Confirm the verified title in one line. If verification fails, report the
uncertainty without retrying on another tab.
