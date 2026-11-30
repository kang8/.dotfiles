---
name: apple-reminders
description: Read the user's Apple Reminders (提醒事项) as JSON — lists, 待办, overdue and due-today items (到期提醒), search by title — including each reminder's URL and notes. Use whenever the user mentions Reminders or asks you to act on a reminder.
---

Read Reminders with the `apple-reminders` CLI (EventKit, read-only, under a
second). It is the only reader: AppleScript stalls for minutes on this data and
cannot see the URL field.

```bash
apple-reminders lists                           # lists + incomplete counts
apple-reminders list --overdue --today          # what needs doing now
apple-reminders list --incomplete --list 生活   # one list (--list repeats)
apple-reminders list --incomplete --search 升包 # title substring
```

Each item carries `title`, `list`, `due`, `priority`, `flagged`, `completed`,
and, when set, `notes`, `url`, `completedAt`. `due` is an ISO timestamp with the
local offset, or a bare `YYYY-MM-DD` for date-only reminders. Pass
`--incomplete` unless you need history: recurring reminders keep one completed
copy per occurrence.

## Working out what a reminder means

The title is a terse label the user wrote for themselves; the `url` and `notes`
hold the actual task. Before you describe or act on a reminder, open its `url`
(WebFetch, `gh`, or the browser for logged-in pages) and read its `notes`, then
state the task from what they say. Example: 升包 links to a GitHub search of
open Renovate PRs, so it means "review and merge Renovate dependency PRs".

## Setup

`build.sh` next to this file compiles the CLI into `~/.local/bin`; `init.sh` in
`~/.dotfiles` runs it, and `build.sh --force` rebuilds by hand. On exit code 77
or 75 the terminal app lacks Reminders access: tell the user to grant it in
System Settings → Privacy & Security → Reminders and wait for them.
