---
name: gitlab-mr-review
description: Post code-review findings to a GitLab MR as inline draft notes, without publishing.
disable-model-invocation: true
---

You are publishing a set of code-review findings to a GitLab MR as **draft
notes** — the "add to review" flow, where comments accumulate unpublished until
the reviewer submits the whole review.

Call GitLab through `glab api`; it carries the auth and host. The helper script
in this skill wraps it.

## Step 0 — Have findings ready

This skill posts findings that already exist — usually from a code review you
just produced in this conversation, or a list the user pasted. If there are no
findings yet, run the review first (e.g. the `/code-review` flow) and confirm
the list with the user before posting. Each finding needs: a file path
(repo-relative), a line, a comment body, and a severity:

- **Important** — a bug this MR adds or makes worse.
- **Nit** — a minor issue.
- **Pre-existing** — a bug the MR did not cause; it is never charged to the
  author.

When you run the review here, read the repo's review rules (`REVIEW.md`,
`AGENTS.md`, `CLAUDE.md`, `.agents/skills/review/**`) as they are on the MR's
target branch: `git fetch` then `git show origin/<target_branch>:<path>`, or
`glab api "projects/<id>/repository/files/<url-encoded-path>/raw?ref=<target_branch>"`.
The working tree holds the MR's version, and an MR is judged by the rules it was
written against, never by rules it rewrote.

## Step 1 — Identify the MR

Run in parallel:

- `git rev-parse --abbrev-ref HEAD` — current branch
- `glab mr view 2>/dev/null | head -20` — shows `number`, `url`, `reviewers` for
  the branch's open MR

If no MR is found for the branch, ask the user for the MR iid — do not guess.
The helper script auto-resolves the MR from the current branch, so you normally
only need `--mr` when overriding.

Then list the touched files with
`git diff --name-only origin/<target_branch>...HEAD` and note every **rule
file** among them for the Step 5 report: `REVIEW.md`, `AGENTS.md`, `CLAUDE.md`,
`.agents/skills/**`, `.claude/**` (hooks, settings), git hooks (`.githooks/`,
`.husky/`, `lefthook.yml`, `.pre-commit-config.yaml`), test infrastructure (test
runner config, shared fixtures and helpers), and CI gates (`.gitlab-ci.yml`,
`.gitlab/ci/**`, linter config).

## Step 2 — Map each finding to a diff line

**Every finding is inline: it carries a `file` and at least one line number.** A
finding with neither `new_line` nor `old_line` lands as an MR-level draft note,
which is not the user's style — put the preamble that tempted you into the one
inline note it belongs to, or drop it. Cross-cutting context (what you skipped
and why, the overall verdict) goes in your **reply in the conversation**.

GitLab **binds** a note to a diff line through a `position`. Get the line _type_
wrong and the note comes back **unbound** — a general comment on the MR, posted
with a successful-looking 200:

- **Added line** (`+` in the diff) → `new_line` only. This is the common case
  for reviewing new code.
- **Removed line** (`-`) → `old_line` only.
- **Context line** (unchanged, shown for context) → **both** `new_line` and
  `old_line`.

Line numbers are 1-based and refer to the file _as it appears in the diff_
(new-file numbering for added/context lines; old-file numbering for removed).
When in doubt for a touched file, run
`git diff origin/<target_branch>...HEAD -- <file>` (after
`git fetch origin <target_branch>`) and read the hunk headers to confirm which
side a line lives on.

Give lines in that `origin/<target_branch>...HEAD` numbering, even when the MR
page shows different numbers. The Changes tab defaults to the merge-ref diff
(the MR merged into the current target HEAD), so once master changes a touched
file its numbers drift from yours. The script detects this and re-maps each line
onto the merge ref itself.

## Step 3 — Write the findings JSON

Build a JSON array, mirroring the language of the existing MR description and
threads.

```json
[
  { "file": "transform/models/.../x.sql", "new_line": 11, "body": "..." },
  { "file": "transform/models/.../x.sql", "new_line": 87, "body": "..." }
]
```

To reword a draft you already created, see Step 5.

Write it to `"$TMPDIR/mr_findings.json"` — easier than escaping a long heredoc.

### Comment shape

**Verdict first, as its own one-line paragraph. Then one paragraph giving the
single most fundamental reason. Then stop.** Shape of a real comment the user
wrote after cutting an AI draft to a third of its length:

```
These two lines are unnecessary.

"TagPills is real" answers the last review round; it is not written for a
reader of the docs. Someone reading this for the first time in six months
does not care whether the example exists elsewhere — they care whether
copying it works.
```

Note what that does: it names _who the text is for_ — one criterion the author
can reuse on the next comment like it — and nothing else. Hold that shape:

- Open on the plain verdict, no bold tag prefix (`**[bug]**`, `**[nit]**`) — the
  user strips them. Severity goes in your conversation reply.
- A Pre-existing finding's verdict says the code predates this MR, so the author
  reads it as a follow-up candidate.
- Assert it flatly: "these two lines are unnecessary", not "I'd suggest",
  "perhaps", "it might be worth".
- Give one reason, the most fundamental. Extra evidence proves you did the
  homework; it does not change what the author does next.
- Trust the author as a competent colleague: name what is wrong, and leave the
  downstream consequences unsaid.
- Attribute to the process, not the person: "this answers the last review round"
  lands better than "you wrote this to satisfy a reviewer".
- For prose, leave the rewording to the author unless the fix is genuinely
  non-obvious.

Add, but only when it earns its place:

- a `>` blockquote of evidence — only when the claim rests on a fact the reader
  cannot confirm by re-reading the commented line (a cross-file interaction, a
  constant defined elsewhere, framework behaviour). Never for a judgement call
  about the line itself.
- a fenced code block introduced by a softening lead-in — only when proposing
  concrete replacement code. In Chinese threads the user's own lead-in is
  `仅供参考：`.

Length check before posting: prefer the shortest version that still gives the
author a reusable criterion. A comment longer than the hunk it annotates is
almost always padded.

## Step 4 — Create the drafts

```bash
python3 ~/.claude/skills/gitlab-mr-review/post_review.py "$TMPDIR/mr_findings.json"
```

The script: resolves project from `git remote` + MR from the branch, fetches the
MR's `diff_refs`, writes each finding as a draft note with a freshly built JSON
`position`, then **reads each draft back** and prints a table with an `OK` /
`NOT-BOUND` status per note.

Optional flags: `--mr <iid>` to target a specific MR, `--project <path|id>` to
override the project.

## Step 5 — Verify and report

Done means: every draft shows a line number _and_ a file path. Read the script's
status table, then confirm independently — this also catches unbound leftovers
from an earlier run:

```bash
glab api projects/<id>/merge_requests/<iid>/draft_notes | python3 -c "
import sys, json
for n in sorted(json.load(sys.stdin), key=lambda x: x['id']):
    p = n.get('position') or {}
    print(n['id'], str(p.get('new_line') or '-').rjust(4), p.get('new_path') or 'MR-level')
"
```

Judge by `new_path`, not by the line alone: an unbound draft keeps a `position`
object full of nulls plus a stale `line_code`, so both of those still look
healthy. An `MR-level` or `NOT-BOUND` row is a bug, almost always a wrong line
type (`new_line` alone for a context line that needs both).

A `HIDDEN` row bound fine, but the UI places drafts by `line_code`, and that
code points at a different row than the one the page displays: "Your review N"
counts it, yet no line shows it. GitLab stores `position` normalized back to the
MR's `diff_refs`, so this check reads `line_code`, not `position`. A `PUT` on a
draft created before master moved stays `HIDDEN`; re-post it without `draft_id`
and delete the old one.

**Reword a draft in place: re-run the script with that draft's `draft_id`,
keeping its `file` and line keys.**

```json
[{ "draft_id": 35458, "file": "...x.sql", "new_line": 11, "body": "reworded" }]
```

The script `PUT`s instead of `POST`ing and the status table shows `PUT`. Drop
the line keys and the update unbinds the draft — the script's docstring has the
mechanism. `PUT` never refreshes `line_code`, and the UI places a draft by
`line_code`, so a draft moved to another line by `PUT` still renders on the old
one. To move a draft, post it as a new finding without `draft_id`, then
`glab api -X DELETE projects/<id>/merge_requests/<iid>/draft_notes/<draft_id>`.

Verify only the drafts you just created. The current draft list is
authoritative: a draft missing on read-back was deleted by the user on purpose,
so leave it gone.

Then tell the user:

- First, when Step 1 found rule files in the diff: a **Rule changes — review by
  hand** section listing each file and what the MR changes in it. These files
  decide how this and later changes are judged, so they get the user's own read.
- The MR (`!<iid>` + url) and how many drafts you wrote, grouped by severity
  (Important, Nit, Pre-existing), with the line each landed on.
- That they are **drafts** — visible only to the user until submitted.
- How to publish: Submit review in the MR UI, **or** ask you to re-run with
  `--publish` (which calls the `draft_notes/bulk_publish` endpoint).

Clean up the temp findings file. Pass `--publish` only when the user explicitly
asks to publish or submit the review now.
