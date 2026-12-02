---
name: later
description: Park the current Herdr tab in the shared `Later` workspace (with an urgency marker ⏳ / 🔥 / 👀 and an optional note), bring a parked tab back to its own workspace when work on it resumes, or list what is parked. Use when the user invokes `/later`, or wants to defer this tab (晚点看、延后处理、先放一边), pick a deferred one back up (开始处理、拿回来、清除标记), or see the backlog (看看有哪些延后的).
argument-hint: '[⏳|🔥|👀|urgent|review] [note] | done | list'
---

The `Later` workspace is the backlog: a tab sitting there is waiting; a tab
moved out of it is in progress. Every mode goes through the helper, which moves
every pane of the tab and rebuilds its split layout on arrival:

```bash
python3 -I ~/.agents/skills/later/later.py <args>
```

Each mode acts on the tab holding the current pane; add `--tab <tab_id>` (IDs
from `list`) to act on another tab, including from outside Herdr.

## Modes

- **Park** — `/later`, `/later 🔥`, `/later 👀 !1863 等 review`: pass the user's
  arguments straight through. The first argument picks the marker (`⏳` default,
  aliases `wait`/`later`; `🔥` `urgent`/`hot`/`!`; `👀`
  `review`/`check`/`look`); the rest is the note. The tab moves to `Later`
  (created on first use) as `<marker> <label>`, and its origin workspace is
  saved in `~/.cache/herdr-later/state.json`. Running it on a tab already in
  `Later` only updates the marker and note. Reply in one line with the new tab
  label, the workspace it left, and the note.
- **Resume** — `/later done` (also `resume` / `clear`): moves the tab back to
  its origin workspace without the marker and focuses it. A workspace closes
  when its last tab leaves, so the helper reuses a live workspace with the
  origin's label, or recreates it. Reply in one line with the tab label and
  workspace.
- **List** — `/later list` (also `ls`): present the parked tabs ordered by
  urgency (`🔥` → `👀` → `⏳`, oldest first within each) with tab label, origin
  workspace, agent status, note, and parked time in UTC+8. Say so when `Later`
  is empty.

A moved pane gets a new ID, while its own processes keep resolving the old
`HERDR_PANE_ID`, so `/later done` works from the agent inside a parked tab.
