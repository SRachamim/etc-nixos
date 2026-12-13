---
name: prepare-review-g
description: "Reviews a pull request -- or, when the conversation already reviewed it, the author's fixes -- in one unattended pass, then stops for the user's manual triage. Use as the prompt review-inbox sends to a PR's review conversation, or when the user wants a PR's raw findings ready for /triage-finding-g and /draft-review-g."
disable-model-invocation: true
---

# Prepare Review

Run the review step of the review pipeline unattended and stop with the raw findings. The user then reviews the PR themselves, adds their own notes with `/triage-finding-g <note>`, and continues with `/draft-review-g` and `/submit-review-g <verdict>` in the same conversation.

`review-inbox` (`home/programs/review-inbox/`) keeps one conversation per PR, named `review-<PR id>`, in a tmux window of the same name. It sends this skill for the first review request and again for each follow-up saying the author addressed the review, so every round of a PR lands in one conversation, as **review-pr-fixes-g** requires. The windows show up in the workmux dashboard and the review-inbox history TUI, which derives each PR's status from the last review command in its conversation.

## Input

One of:

- a PR ID or PR URL
- a Slack message link containing a review request, or the author's follow-up saying the review was addressed

## Autonomy contract

Nobody is watching while this runs. Proceed through step 1 without asking questions or confirming understanding, overriding the interactive pauses of the delegated skills. Two things stay as the delegated skills define them:

- Slack signals run as usual. Pass a Slack link input to **review-pr-g** or **review-pr-fixes-g** unchanged, so the review is Slack-originated: the user's first **triage-finding-g** or **draft-review-g** reacts `:eyes:` on the request (not this unattended run), and **submit-review-g** later adds its verdict reaction and thread reply on every round. Don't skip or defer them.
- Nothing else leaves the conversation during this skill: post no comments, cast no vote, send no Slack replies. Those belong to **submit-review-g**, which the user invokes.

Don't draft the review text: the user triages first.

## Steps

### 1. Review

Resolve the PR from the input. Then:

- **This conversation already reviewed the same PR** (an earlier **review-pr-g** run on that PR ID): follow the **review-pr-fixes-g** skill. When the input is a Slack link, read that message and its thread for the author's notes on what changed.
- **Otherwise**: follow the **review-pr-g** skill with the input. It reads the user's earlier threads on the PR, so a follow-up for a PR reviewed outside this conversation still gets a fresh review that builds on them.

### 2. Stop for manual triage

Present the raw findings from step 1, then one line with the next steps:

```
Next: review the PR yourself, add notes with /triage-finding-g <note>, then /draft-review-g and /submit-review-g <verdict>.
```

### 3. Evolve

Follow the **capture-improvement-g** skill.
