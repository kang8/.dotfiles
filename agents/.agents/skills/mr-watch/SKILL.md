---
name: mr-watch
description: One round of watching this session's GitLab MR after reviewers are set — answer new review comments with code and draft replies, catch up conflicts, fix failed pipelines, report approvals. Runs self-paced under `/loop /mr-watch`, which the session starts itself after opening or shipping an MR with reviewers. Use also when the user asks to watch or monitor an MR (盯着 MR, 监控 MR).
argument-hint: '[MR URL or group/repo!iid]...'
---

You are running one **round** of a watch over this session's MR; `/loop` repeats
the round in this session with a backoff. A round acts only on what is new since
the last saved round, and ends with the state saved and the next round
scheduled. Merging stays with the user.

The watched MRs are the arguments; with none, the script resolves the MR of the
branch checked out in the current directory, so run it from the worktree this
session worked in (`cd <worktree> && python3 …`). `<MR>...` below stands for the
arguments, or nothing.

**Starting the watch** (from `ship`, `gitlab-mr-create`, or a pane brief): once
the MR has reviewers, invoke the `loop` skill with `/mr-watch <MR URL>` (no
interval, so the loop is self-paced) yourself; the URL keeps later rounds
independent of the shell's directory. No reviewers → no watch.

Read [`local.md`](local.md) beside this file when it exists: it names the user's
local context sources.

## Step 1 — Check

```bash
python3 -I ~/.agents/skills/mr-watch/check.py <MR>...
```

It runs GitLab GETs only and prints one JSON object per MR: `state`, `head`
(`moved_from` when the head moved since the last round), `target`
(`merge_status`, `behind`, `conflict_new`), `pipeline` (`changed` since the last
round), `approvals.new`, `threads.actionable` (unresolved threads whose last
note is someone else's, with no draft reply of the user's, new since the last
round), `ready_new`, `done_new` and `quiet`. Every `*_new` flag fires once per
head sha, and `pipeline.changed` once per pipeline status.

Every MR `quiet` and not `first_round` → go to Step 3; the report is at most one
line.

## Step 2 — Act, per MR

Take the branches below in order. An MR whose `author_is_me` is false gets the
report only.

1. **`done_new`** (merged or closed) → report it once; the check stays silent on
   it afterwards.
2. **`threads.actionable`** → locate the worktree with Steps 1–2 of
   `~/.agents/skills/mr-catch-up/SKILL.md`, then follow Steps 2–5 of
   `~/.agents/skills/gitlab-review-followup/SKILL.md` with two changes for the
   loop:
   - Implement the threads you **agree** with without waiting, then ship and
     post the replies as draft notes per its Step 5.
   - A thread that needs a decision, a permission the user lacks, or reverses a
     choice the user already made (see `local.md`), and every **partly** or
     **disagree** verdict, gets no code change: put it in the report with your
     reasoning and the reply you would send.

   A bot's note counts only when it is a review finding. A thread whose last
   note asks nothing (a reviewer thinking aloud, "I'll look at it") goes in the
   report as information.
3. **`target.conflict_new`** → `~/.agents/skills/mr-catch-up/SKILL.md`, unless
   branch 2 already shipped onto a fresh target this round.
4. **`pipeline.changed` to `failed`** → read the failed jobs' traces
   (`glab api projects/<p>/pipelines/<id>/jobs?per_page=100`) and compare with
   the pipeline before the latest push. A failure the MR's diff causes → fix it
   and ship. A failure that predates the push or comes from infrastructure →
   report the cause.
5. **`ready_new`** (approved by someone else, pipeline green, no unresolved
   threads, mergeable) → report it ready to merge, with the link. With
   `target.behind` > 0, first run `mr-catch-up` so the user merges onto a fresh
   target, and report the new pipeline. Once per MR per watch: on a busy target
   a second catch-up only restarts the pipeline, so later rounds report the
   `behind` count instead.
6. **`approvals.new`** on an MR not ready → report who approved and what still
   blocks the merge.

`first_round` → a one-line status per MR, so the user sees what the watch starts
from.

## Step 3 — Save

```bash
python3 -I ~/.agents/skills/mr-watch/check.py --save <MR>...
```

It records what Step 1 saw, so the next round skips it. Run it after Step 2,
including for MRs where a branch stopped with a report: a reported item stays
reported. Done when no `*.pending.json` is left in `$TMPDIR/mr-watch/` for these
MRs.

## Step 4 — Pace

Each MR's `pace.next_delay_s` is the backoff the check computed: 270 s after a
round with a change, doubling while rounds stay quiet, `null` once an hour has
passed without a change. Call `ScheduleWakeup` with the smallest non-null value
as `delaySeconds`, the loop's prompt, and `noop` set to whether every MR was
quiet. Every value `null` (all watched MRs done, or an hour quiet) → stop the
loop with `ScheduleWakeup` `stop: true` (a cron-driven watch: `CronDelete` the
job `CronList` shows) and say in the report that the watch ended and why.

## Report

Chinese, short, one block per MR that changed; link every MR, commit, thread and
pipeline. Draft notes are visible only to the user until they publish them in
the MR page. End with `你需要做：…`: publish the drafts, decide the listed
threads, merge the ready MRs, or `无`.
