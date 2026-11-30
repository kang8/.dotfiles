---
name: mr-catch-up
description: Catch an MR up with its target branch after it falls behind or conflicts, usually after Renovate's lockfile bumps land on master. Rebases in the MR's worktree, regenerates the lock, runs the repo's checks, force-pushes, reports the pipeline. Use for "rebase 这个 MR", "MR 冲突了", "和 master 冲突", "renovate 冲突".
argument-hint: '<MR URL or group/repo!iid>'
---

You are catching one MR up with its target. Done means: the MR's branch sits on
a freshly fetched target with a lockfile regenerated from the merged manifests,
the repo's checks pass, and the remote holds the result. Any conflict outside
manifests and lockfiles ends the run with a report; the user decides those.

Run each git command as its own Bash call: `git rebase` and
`git push --force-with-lease` match allow rules only when unchained.

## Step 1 — Locate

Read [`local.md`](local.md) beside this file when it exists: it maps projects to
local clones and holds repo-specific worktree rules and prior-context sources.

From the argument, take the project path (`group/repo`) and the iid. The local
clone of the project is its **primary checkout**: read it, fetch in it, never
change its branch or tree.

Run in parallel:

- `glab mr view <iid> -R <project> -F json | jq '{web_url, target_branch, source_branch, sha, author: .author.username}'`
- `glab api user | jq -r .username`
- `git -C <primary> worktree list`

Record `sha` as `MR_SHA`, the lease for Step 5. An author other than the user
makes this a **local-only** run: do Steps 2–4, skip the push, and report the
rebased branch for its author.

## Step 2 — Worktree

Reuse the worktree that has `source_branch` checked out. None → create one
beside the primary checkout, unless `local.md` names another command for the
repo:

```bash
git -C <primary> fetch origin <source_branch>
git -C <primary> worktree add <primary>.<slug> <source_branch>
```

With no local branch, `worktree add` creates one tracking
`origin/<source_branch>`.

When the branch is checked out in the primary checkout itself, stop and ask.

`cd` into the worktree, then `git fetch origin <source_branch>`. Local `HEAD`
must equal `MR_SHA`:

- `HEAD` is an ancestor of `MR_SHA` →
  `git merge --ff-only origin/<source_branch>`.
- Otherwise the two have diverged: show
  `git log --oneline --left-right HEAD...origin/<source_branch>` and ask which
  side to keep.

Done when the worktree is clean and `git rev-parse HEAD` equals `MR_SHA`.

## Step 3 — Rebase

Follow Steps 1–4 of `~/.agents/skills/rebase/SKILL.md` with
`origin/<target_branch>`. Two rules replace its conflict handling:

- **Manifest** (`package.json`, `pyproject.toml`, ...): keep the target's
  version bumps and the MR's own added or changed dependencies. When both sides
  changed the same dependency, keep the higher version and name it in the
  report.
- **Anything else**: `git rebase --abort` and go to the report with each file,
  the upstream commits on it
  (`git log --oneline MR_SHA..origin/<target_branch> -- <file>`), and the MR
  commit that touched it.

The global `merge=lockfile` driver (`~/.gitattributes-global`) resolves every
lockfile to the target's copy without stopping, and mergiraf resolves some code
conflicts structurally (`INFO Mergiraf: Solved ...`). So the lock is stale after
every rebase, and each mergiraf-solved file goes in the report for review.

Done when `git merge-base --is-ancestor origin/<target_branch> HEAD` exits 0.

## Step 4 — Regenerate and verify

Run the lock command of each lockfile's package manager in the lockfile's
directory (`pnpm install`, `uv lock`, ...). When pnpm rejects a version younger
than `minimumReleaseAge`, keep the older pin in the manifest and name it in the
report. A changed lockfile is folded into the commit that changed the manifest:
`git commit --amend` on a one-commit branch, otherwise a commit of its own.

Run the repo's checks: the verification commands its `AGENTS.md` or `CLAUDE.md`
names, else the lint, typecheck and test scripts of its `package.json`,
`Makefile` or `pyproject.toml`. A failure the target's bumps caused gets a
mechanical fix folded in the same way; anything larger goes to the report
unpushed.

Done when the lock command leaves the tree clean and every check exits 0.

## Step 5 — Push

`git push --force-with-lease=<source_branch>:<MR_SHA> origin <source_branch>`. A
rejected lease means someone pushed meanwhile: report it and stop.

Then read the MR's pipeline for the new `HEAD`:
`glab api "projects/:fullpath/merge_requests/<iid>/pipelines" | jq '.[0] | {sha, status, web_url}'`
(it can take a few seconds to appear). Report its current status; wait for it
only when the user asks.

## Report

- MR link; `MR_SHA` → new `HEAD`; upstream commits picked up
- Manifest resolutions, held-back pins, and mergiraf-solved files
- Checks run and their results
- Pipeline status and link, or why nothing was pushed
- Stopped runs: the conflicting files with both sides' commits
- Recovery: `git reset --hard <MR_SHA>`
