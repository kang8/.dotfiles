---
name: later
description: Mark the current Herdr tab (and pane when multi-pane) for deferred handling with an emoji prefix (⏳ / 🔥 / 👀), clear the mark when done, or list all deferred tabs across Herdr. Use when the user invokes `/later`, or says they want to defer/snooze/mark this pane for later (晚点看、延后处理、打个标、清除标记、看看有哪些延后的).
argument-hint: '[⏳|🔥|👀|urgent|review] [note] | done | list'
---

Mark, clear, or list deferred Herdr tabs/panes so long agent replies can be
safely left for later without losing track after clicking into the pane.

Run the helper script directly — do not invent ad-hoc `herdr` rename commands:

```bash
python3 -I ~/.agents/skills/later/later.py <args>
```

## Modes

- **Mark current tab/pane (default)** — `/later`, `/later 🔥`, `/later 👀`,
  `/later 晚点看 !1863`, `/later 🔥 今晚 03:30 前必须处理`:
  - Pass the user's arguments straight through to `later.py` (with no arguments,
    defaults to `⏳`).
  - Supported markers & aliases: `⏳` (`wait`/`later`), `🔥`
    (`urgent`/`hot`/`!`), `👀` (`review`/`check`/`look`).
  - Always prefixes the Herdr tab label (replacing any existing marker rather
    than stacking).
  - If the tab has multiple panes, also prefixes the current pane title and
    saves the note in `~/.cache/herdr-later/state.json`.
  - Reply in one short line confirming the new tab label (and note if provided).

- **Clear mark** — `/later done` (also `clear` / `unmark`):
  - Run `python3 -I ~/.agents/skills/later/later.py done`.
  - Clears the current pane's mark; removes the tab prefix once no other marked
    pane remains in that tab.
  - Reply in one short line confirming the restored tab label.

- **List all deferred tabs** — `/later list` (also `ls`):
  - Run `python3 -I ~/.agents/skills/later/later.py list`.
  - Works even outside Herdr (e.g. from Alma) as long as `herdr` CLI can reach
    the server.
  - Present the items grouped or ordered by urgency (`🔥` → `👀` → `⏳`) with
    workspace, tab label, pane IDs, status, and any saved note. If empty, say
    there are no deferred tabs.
