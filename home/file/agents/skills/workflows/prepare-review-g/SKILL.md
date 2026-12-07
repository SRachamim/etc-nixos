---
name: prepare-review-g
description: "Reviews a pull request and drafts the review text in one unattended pass, then stops for the user's verdict. Use as the entry prompt of a review window opened by review-inbox, or when the user wants a PR drafted ready for /submit-review-g without stepping through /review-pr-g and /draft-review-g."
disable-model-invocation: true
---

# Prepare Review

Run the first two steps of the review pipeline back to back -- review, then draft -- and stop at the approval gate. The user reads the draft and finishes with `/submit-review-g <verdict>` in the same conversation.

`review-inbox` (`home/programs/review-inbox/`) opens a tmux window per incoming review request with this skill as its prompt. The window shows up in the workmux dashboard, which serves as the user's review inbox.

## Input

One of:

- a PR ID or PR URL
- a Slack message link containing a review request

## Autonomy contract

Nobody is watching while this runs. Proceed through steps 1 and 2 without asking questions or confirming understanding, overriding the interactive pauses of the delegated skills. Two things stay as the delegated skills define them:

- The `:eyes:` reaction that **review-pr-g** adds for Slack-sourced requests.
- Nothing else leaves the conversation: post no comments, cast no vote, send no Slack replies. Those belong to **submit-review-g**, which the user invokes.

## Steps

### 1. Review

Follow the **review-pr-g** skill with the input.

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
