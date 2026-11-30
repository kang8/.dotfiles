---
name: gitlab-mr-create
description: Open a GitLab MR for the current branch. Use in place of a bare `glab mr create`, including after pushing a branch that has no MR and when a prompt dictates the command or `--draft`.
---

You are opening the GitLab MR for the current branch. Every MR leaves here
assigned to the user and carrying the **base flags**; flags a prompt dictates
(`--draft`, `--reviewer`, `--label`) go on top of them.

## Step 1 — Check the branch

Run in parallel:

- `git rev-parse --abbrev-ref HEAD` and `git rev-parse HEAD`
- `git ls-remote --exit-code origin <branch>`
- `glab mr list --source-branch <branch> -F json | jq '[.[] | {iid, web_url, assignees: [.assignees[].username]}]'`
- `glab api user | jq -r .username`

Branch missing on the remote → ask before pushing. An open MR already exists →
`glab mr update <iid> --assignee <username>` if its `assignees` is empty, and
skip Step 2.

Done when the branch is on the remote and you hold the username and either an
iid or the knowledge that there is none.

## Step 2 — Open the MR

The target is the project's default branch
(`glab api projects/:fullpath | jq -r .default_branch`), unless the user named
another or the branch is stacked on another MR's branch.

The base flags:

```bash
glab mr create --target-branch <target> --title "$(git log -1 --format=%s)" \
  --assignee <username> --remove-source-branch --yes
```

"Another open merge request already exists" means one appeared since Step 1:
take the iid from that error and handle it as Step 1's existing MR.

Done when
`glab mr view <iid> -F json | jq '{target_branch, sha, assignees: [.assignees[].username]}'`
shows the intended target, `sha` equal to local `HEAD`, and the username in
`assignees`.

## Step 3 — Write the description

Follow Steps 2–5 of `~/.agents/skills/gitlab-mr-description/SKILL.md` against
`HEAD`. A repo instruction or memory that sets the description's language or
template takes precedence over that file's default.

With reviewers set, start watching the MR yourself: invoke the `loop` skill with
`5m /mr-watch <MR URL>`. No reviewers → no watch.
