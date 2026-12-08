---
name: apple-reminders
description: Read and write the user's Apple Reminders (提醒事项) as JSON — lists, 待办, overdue and due-today items (到期提醒), search by title, each reminder's URL, notes and subtasks; add, edit and complete reminders. Use whenever the user mentions Reminders, asks you to act on a reminder, or asks to capture something for later (记一下, 提醒我, 加到提醒事项, 后面处理, 回头看, 下周记得, remind me, add a reminder).
---

Use the `apple-reminders` CLI (EventKit plus private ReminderKit for the URL
field, flag and subtasks, under a second). It is the only interface: AppleScript
stalls for minutes on this data and cannot see the URL field.

## Reading

```bash
apple-reminders lists                           # lists + incomplete counts
apple-reminders list --overdue --today          # what needs doing now
apple-reminders list --incomplete --list 生活   # one list (--list repeats)
apple-reminders list --incomplete --search 升包 # title substring
```

Each item carries `id`, `title`, `list`, `due`, `priority`, `flagged`,
`completed`, and, when set, `notes`, `url`, `completedAt`, `parent` (the
parent's `id`, on a subtask) and `subtasks` (child `id`s, on a parent; `list`
only). `due` is an ISO timestamp with the local offset, or a bare `YYYY-MM-DD`
for date-only reminders. Pass `--incomplete` unless you need history: recurring
reminders keep one completed copy per occurrence.

### Working out what a reminder means

The title is a terse label the user wrote for themselves; the `url` and `notes`
hold the actual task. Before you describe or act on a reminder, open its `url`
(WebFetch, `gh`, or the browser for logged-in pages) and read its `notes`, then
state the task from what they say. Example: 升包 links to a GitHub search of
open Renovate PRs, so it means "review and merge Renovate dependency PRs".

## Writing

When the user asks to record something or defer work, create a reminder; a reply
of "noted" alone is lost when the session ends. When a reminder would help but
the user did not ask, offer it and wait.

```bash
apple-reminders add --title "回复 data!2385 的 review" --list 工作 \
  --url https://gitlab.rightcapital.io/platform/data/-/merge_requests/2385 \
  --notes "$(printf '下一步：按 reviewer 要求把 migration 拆成两个 commit\nworktree：~/Projects/data.yodlee')" \
  --due "2026-12-02 10:00"
apple-reminders add --title "拆 migration 为两个 commit" --parent PARENT_ID \
  --notes "先拆 schema 变更"                   # a subtask, in the parent's list
apple-reminders edit ID --due "2026-12-03 10:00" # change only the given fields
apple-reminders complete ID
```

The user acts on the reminder later, without this session, so it must stand on
its own:

- `--title`: a terse label in the user's language.
- `--url`: the MR, ticket, Slack message, or thread the task is about. Attach
  one whenever it exists.
- `--notes`: at most three short lines, one fact per line, the next step first
  (`下一步：…`), then only what that step needs (an ID, the worktree path).
  Reminders.app shows notes as one wrapped block, so a long paragraph is
  unreadable: leave out progress history, results already confirmed, and URLs
  (the link goes in `--url`); put detail in a `logs/` or `wiki/` file and name
  its path.
- `--due`: ALWAYS include an explicit `HH:mm` time (`YYYY-MM-DD HH:mm`) on every
  top-level reminder (subtasks inherit from parent; collection lists like
  `Blogs`, `Idea`, `电影` do not need due times). A bare date without time does
  not trigger a notification alert. Resolve relative words (明天, 下周一)
  against today's date into an absolute `YYYY-MM-DD HH:mm`; if the user did not
  specify a clock time, default to `10:00` for `工作` reminders (and a sensible
  time like `10:00` or `20:00` for `生活`/`待办事项`). If no date was given
  either for an actionable reminder, pick the nearest appropriate date with
  `HH:mm` (e.g. today or next workday `10:00`).
- `--list 工作` on every reminder you create, unless the user names another list
  (`生活`, `电影`, `Blogs`, `个人兴趣`, `待办事项`). The CLI would otherwise use
  the system default list.

An item with several concrete steps becomes one parent and one subtask per step:
the parent carries the thing itself (title, the main `--url`, `--notes` with
context), and each step is `add --parent <parent id>` with its own `--url` when
it has one; subtasks take no `--list`, they live in the parent's list. A
single-step item stays one flat reminder. When `add --parent` exits non-zero,
tell the user the steps were not created; keep them out of the parent's notes.

`add` and `edit` print the saved reminder as JSON. Confirm to the user from that
output: title, list, due, link, and `parent` for each subtask.
`"urlField": "reminderkit"` means the link is in Reminders.app's URL field;
`"notes-fallback"` means the ReminderKit write failed and the link went into
notes instead, so tell the user.

## Setup

`build.sh` next to this file compiles the CLI into `~/.local/bin`; `init.sh` in
`~/.dotfiles` runs it, and `build.sh --force` rebuilds by hand. On exit code 77
or 75 the terminal app lacks Reminders access: tell the user to grant it in
System Settings → Privacy & Security → Reminders and wait for them.
