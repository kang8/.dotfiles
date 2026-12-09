---
name: squash-branch
description: Squash every commit on the current branch into one, synthesizing a fresh commit message from the combined diff and the original commit messages. Stops after the local squash so the user can force-push themselves. Use when the user says "squash this branch", "fixup these commits", "/squash-branch", or similar.
disable-model-invocation: true
---

You are collapsing every commit on the current branch into a single commit.
After the local squash you stop — the user pushes themselves.

## Step 1 — Sanity check

Run in parallel:

- `git status --short`
- `git rev-parse --abbrev-ref HEAD`
- `git rev-parse --abbrev-ref @{upstream} 2>/dev/null || true`
- `git log --oneline -10`

**Bail (touch nothing) if any of these is true:**

- `git status --short` is non-empty → tell the user to commit or stash first.
- Current branch is `master` or `main` → there is nothing to squash to.

## Step 2 — Determine the squash base

Squash against the branch's target, freshly fetched: `@{upstream}` is usually
`origin/<same branch>` and a local `master` may be stale, so neither works as
the base.

1. Target: the MR's `target_branch`
   (`glab mr view -F json | jq -r .target_branch`) when the branch has an MR,
   else the remote default (`git symbolic-ref --short refs/remotes/origin/HEAD`,
   minus `origin/`). Neither resolves → ask the user which branch to squash
   against.
2. `git fetch origin <target>`, then
   `BASE=$(git merge-base HEAD origin/<target>)`.

Then check `git rev-list --count "$BASE"..HEAD`:

- `0` → already on base, nothing to squash, stop.
- `1` → only one commit on this branch, nothing to squash, stop.

## Step 3 — Read context for the message

Run in parallel:

- `git diff --stat "$BASE"..HEAD`
- `git diff "$BASE"..HEAD`
- `git log "$BASE"..HEAD --format='%h %s%n%n%b%n---'`
- `git log --oneline -10 "$BASE"` — to learn the project's commit-message style
  (conventional-commits prefix? trailing period? capitalization?)

## Step 4 — Draft the squashed commit message

- Describe the **final state** the combined diff produces, not the chronology of
  the individual commits. Reviewers care what the branch _adds_, not the path it
  took.
- Use the original commit messages as input — especially the first commit's
  framing of the feature — but do not concatenate them. Carry forward only the
  parts still true of the final diff.
- Take the prefix, capitalization, verb tense, and trailing period from the last
  ~10 commits on the base branch; take the length from the next rule.
- The subject is a **headline**: one clause naming the change, at most 72
  characters. It becomes the MR title, so it has to read at a glance.
- Add a body paragraph or two for the _why_, lists, and before → after mappings
  when the change is non-trivial.
- Write it as the user would: no mention of agents, AI, or Claude, and no
  `Co-Authored-By` line unless they ask for one.

## Step 5 — Squash and commit

```bash
git reset --soft "$BASE"
git commit -m "$(cat <<'EOF'
<message here>
EOF
)"
```

Let the hooks and the signing run; skipping either is the user's call. When a
pre-commit hook fails, fix the cause, re-stage, and re-run the same commit. A
signing failure goes to the user with its error.

## Step 6 — Report and stop

Run `git log --oneline "$BASE"..HEAD` and `git status -sb` to confirm.

Tell the user:

- The new commit SHA and one-line subject.
- The combined diff stat.
- How far local now diverges from the remote (e.g. `1 ahead, 4 behind` of
  `origin/<branch>`).
- A one-line reminder that publishing requires `git push --force-with-lease`
  when they are ready.

The run ends at the local commit; the user publishes it.
