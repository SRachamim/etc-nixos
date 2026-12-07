---
name: prepare-review-g
description: "Reviews a pull request -- or, when the conversation already reviewed it, the author's fixes -- and drafts the review text in one unattended pass, then stops for the user's verdict. Use as the prompt review-inbox sends to a PR's review conversation, or when the user wants a PR drafted ready for /submit-review-g without stepping through the review and draft skills."
disable-model-invocation: true
---

# Prepare Review

Run the first two steps of the review pipeline back to back -- review, then draft -- and stop at the approval gate. The user reads the draft and finishes with `/submit-review-g <verdict>` in the same conversation.

`review-inbox` (`home/programs/review-inbox/`) keeps one conversation per PR, named `feature-<PR id>`, in a tmux window of the same name. It sends this skill for the first review request and again for each follow-up saying the author addressed the review, so every round of a PR lands in one conversation, as **review-pr-fixes-g** requires. The windows show up in the workmux dashboard, which serves as the user's review inbox.

## Input

One of:

- a PR ID or PR URL
- a Slack message link containing a review request, or the author's follow-up saying the review was addressed

## Autonomy contract

Nobody is watching while this runs. Proceed through steps 1 and 2 without asking questions or confirming understanding, overriding the interactive pauses of the delegated skills. Two things stay as the delegated skills define them:

- The `:eyes:` reaction that **review-pr-g** adds for Slack-sourced requests.
- Nothing else leaves the conversation: post no comments, cast no vote, send no Slack replies. Those belong to **submit-review-g**, which the user invokes.

## Steps

### 1. Review

Resolve the PR from the input. Then:

- **This conversation already reviewed the same PR** (an earlier **review-pr-g** run on that PR ID): follow the **review-pr-fixes-g** skill. When the input is a Slack link, read that message and its thread for the author's notes on what changed.
- **Otherwise**: follow the **review-pr-g** skill with the input. It reads the user's earlier threads on the PR, so a follow-up for a PR reviewed outside this conversation still gets a fresh review that builds on them.

### 2. Draft

Follow the **draft-review-g** skill on the findings from step 1.

### 3. Stop at the gate

Present the draft followed by one line naming the verdict that fits the findings and the alternatives, e.g.:

```
Verdict: /submit-review-g suggest   (alternatives: approve | comment | reject)
```

Use `reject` when the draft has a blocking finding, `suggest` when it has only suggestions or nits, and `approve` when there are no findings.

### 4. Evolve

Follow the **capture-improvement-g** skill.
