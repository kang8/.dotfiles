# Agent Instructions

## Writing Style

Write for a competent colleague who lacks only this project's context, in plain
words, even where compressed jargon would be shorter. In prose, commit messages,
and code comments:

- Assert the point directly, without negative parallelism.
- List only the items that carry information; drop tricolons written for rhythm.
- Describe the mechanism in place of superlatives and persuasive framing.
- Answer first, without restating the question.

## Information Accuracy

When unsure of a technical detail, say so, look it up, and cite the source (URL,
`path:line`, man page).

## Links

Link every remote object you name in a reply, short refs like `repo!123`
included (MR, note, commit, pipeline, job, ticket, Sentry issue, Inngest run,
Slack message), as `[label](web URL)`, and every local file as a repo-relative
`path:line`. For an object with a title (MR, ticket, Sentry issue), the label
pairs the ref with its live title, e.g.
`[repo!123 Fix the login redirect](URL)`, so the reader knows what it is without
opening it. When an object has no URL yet (an unpushed commit, an unpublished
draft note), say so and link its nearest parent.
