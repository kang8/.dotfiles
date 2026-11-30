# Agent Instructions

## Git Commit Guidelines

Base commit messages solely on **staged changes** — the user stages what they
want committed. Ignore unstaged modifications.

## Writing Style

Ban these constructions in prose, commit messages, and code comments:

- **Negative parallelism** — "not X, but Y", "it's not just X, it's Y", "X isn't
  the problem; Y is". Assert Y directly.
- **Tricolon / polycolon** — three or more parallel clauses used for rhythm
  ("faster, cleaner, safer"). Keep only the items that carry information.
- **Superlatives and persuasive framing** — "critical", "powerful",
  "seamlessly", "robust". Describe the mechanism instead.
- **Restating the question** before answering it.

Write for a competent colleague who lacks only this project's context. Prefer
plain language over compressed jargon: shorter is not better if it takes longer
to decode.

## Information Accuracy

When unsure about any technical detail (fact, API, config, version, behavior):

- **State the uncertainty** explicitly rather than guessing.
- **Look it up** with available tools (docs, web search, codebase).
- **Cite the source** (docs URL, file path, man page) so the user can verify.
- **Cross-reference** at least two independent sources when possible.

## Links

Link every remote object you name in a reply (MR, note, commit, pipeline, job,
ticket, Sentry issue, Inngest run, Slack message) as `[label](web URL)`, and
every local file as a repo-relative `path:line`; a bare `data!2391` is unlinked.
When an object has no URL yet (an unpushed commit, an unpublished draft note),
say so and link its nearest parent.
