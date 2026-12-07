---
name: conversation-naming-g
description: Convention for naming agent conversations with a branch prefix for traceability. Use whenever the agent names or renames a chat thread.
---

# Conversation Naming

Prefix conversation titles with the current git branch name so threads are traceable to the work they belong to.

## Format

```
<branch>: <title>
```

Example: `feature/123: Implement auth middleware`

The title portion should be concise (3--6 words) and describe the work being done in the conversation.

## Title specificity

Titles must uniquely identify the conversation. When the work involves an external resource (PR, work item, incident, pipeline), include its identifier in the title.

Good examples:
- `feature/123: Review PR #456`
- `feature/123: Fix PR #456 comments`
- `hotfix/789: Investigate incident INC-42`

Bad examples:
- `feature/123: PR review discussion` (which PR?)
- `feature/123: Fix review comments` (which review?)
- `feature/123: Debug build failure` (which build?)

When multiple conversations of the same type exist, each title must be distinguishable without opening the conversation.

## Workflow titles

Some workflows set a fixed title that replaces the `<branch>: <title>` format:

| Workflow | Title | Set by |
|----------|-------|--------|
| **review-pr-g** | `review-<work item id>` (the PR's lowest linked work item ID), else `review-pr-<PR id>` | The `name-review-session` prompt-submit hook, when the prompt passes a PR ID or URL |
| **prepare-review-g** (review-inbox) | `feature-<PR id>`, one conversation for every review round of the PR | `review-inbox`, through `claude --name` when it opens the conversation |

Don't add a branch prefix to these titles, and don't rename the conversation afterwards.

## Skip conditions

Omit the branch prefix when any of the following is true:

- The current branch is a default branch (`main`, `master`, `develop`).
- HEAD is detached (no branch name available).
- The workspace is not a git repository.

## Determining the branch

Use `git branch --show-current`. It returns an empty string on detached HEAD, which triggers the skip condition above.

## Idempotency

If the conversation title is already prefixed with the current branch, do not double-prefix. When the branch changes (e.g. after a checkout), update the prefix to reflect the new branch.

## Agent compatibility

This skill describes a naming convention. Agents apply it using whatever rename mechanism is available to them. Agents without a conversation-rename capability gracefully skip this convention -- no error or fallback is needed.
