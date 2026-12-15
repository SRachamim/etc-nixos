---
name: prepare-review-g
description: "Reviews a pull request in one unattended pass and stops for the user's manual triage -- or, when the conversation already reviewed it, re-reviews the author's fixes and drafts the follow-up straight away, ready for /submit-review-g. Use as the prompt review-inbox sends to a PR's review conversation, or when the user wants a PR's raw findings ready for /triage-finding-g and /draft-review-g."
disable-model-invocation: true
---

# Prepare Review

Run the review step of the review pipeline unattended and stop with the raw findings. The user then reviews the PR themselves, adds their own notes with `/triage-finding-g <note>`, and continues with `/draft-review-g` and `/submit-review-g <verdict>` in the same conversation.

A re-review of the author's fixes goes one step further: it drafts the follow-up too and stops for `/submit-review-g`. The user already triaged the first round; a fixes round mostly checks that round's threads, so waiting for triage only delays it.

`review-inbox` (`home/programs/review-inbox/`) keeps one conversation per PR, named `review-<PR id>`, in a tmux window of the same name. It sends this skill for the first review request and again for each follow-up saying the author addressed the review, so every round of a PR lands in one conversation, as **review-pr-fixes-g** requires. The windows show up in the workmux dashboard and the review-inbox history TUI, which derives each PR's status from the last review command in its conversation.

## Input

One of:

- a PR ID or PR URL
- a Slack message link containing a review request, or the author's follow-up saying the review was addressed

## Autonomy contract

Nobody is watching while this runs. Proceed through step 1 without asking questions or confirming understanding, overriding the interactive pauses of the delegated skills. Two things stay as the delegated skills define them:

- Slack signals run as usual. Pass a Slack link input to **review-pr-g** or **review-pr-fixes-g** unchanged, so the review is Slack-originated: the user's first **triage-finding-g** or **draft-review-g** reacts `:eyes:` on the request (not this unattended run), and **submit-review-g** later adds its verdict reaction and thread reply on every round. Don't skip or defer them.
- Nothing else leaves the conversation during this skill: post no comments, cast no vote, send no Slack replies. Those belong to **submit-review-g**, which the user invokes.

On a first review, don't draft the review text: the user triages first. On a re-review, draft it (step 2), still without posting.

## Steps

### 1. Review

Resolve the PR from the input. Then:

- **This conversation already reviewed the same PR** (an earlier **review-pr-g** run on that PR ID): follow the **review-pr-fixes-g** skill. When the input is a Slack link, read that message and its thread for the author's notes on what changed.
- **Otherwise**: follow the **review-pr-g** skill with the input. It reads the user's earlier threads on the PR, so a follow-up for a PR reviewed outside this conversation still gets a fresh review that builds on them.

### 2. Draft a re-review

**Re-review** (step 1 followed **review-pr-fixes-g**): follow the **draft-review-g** skill on the findings, without asking anything. Skip its `:eyes:` reaction: the user hasn't started on this round. Present the draft, then one line with the next steps:

```
Next: check the draft, add notes with /triage-finding-g <note> and /draft-review-g again if needed, then /submit-review-g <verdict>.
```

When the draft has nothing to post (no thread status changes, replies or new threads, e.g. the author pushed nothing and answered nothing), end with this line instead, so review-inbox doesn't list the round as waiting for the user:

```
Nothing to submit this round: <reason>.
```

Then go to step 4.

### 3. Stop for manual triage

**First review** (step 1 followed **review-pr-g**): present the raw findings from step 1, then one line with the next steps:

```
Next: review the PR yourself, add notes with /triage-finding-g <note>, then /draft-review-g and /submit-review-g <verdict>.
```

### 4. Evolve

Follow the **capture-improvement-g** skill.
