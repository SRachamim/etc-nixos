---
name: weigh-feedback-g
description: >-
  Evaluates received PR feedback against governing standards and produces a
  structured reaction plan with per-comment verdicts. Use when processing PR
  review comments as the PR author.
disable-model-invocation: true
---

# Weigh Feedback

Evaluate received PR feedback and act on it. Loads the **feedback-evaluation-g** framework for independent evaluation of each comment, then executes approved actions.

## Steps

### 0. Mode gate

Require **Plan** mode following the **mode-gate-g** skill. Steps 1--3 are read-only deliberation: no code changes, PR replies, or Slack messages until the reaction plan is approved. Switch to **Agent** mode for execution (steps 4--5).

### 1. Gather context

Identify the PR from explicit input, the current branch, or conversation context. List all active, unresolved comment threads.

**Check PR approval status**: fetch the PR details via `repo_get_pull_request_by_id` and inspect reviewer vote data. Determine whether **all required reviewers** have cast an approval vote (10 = approve, 5 = approve with suggestions). Record the result as `fully-approved` or `pending`. This status gates notification actions in steps 4 and 5.

### 2. Evaluate

Apply the **feedback-evaluation-g** skill to evaluate each comment thread independently. For each comment, produce a verdict using the evaluation protocol and decision categories defined in that skill.

### 3. Present reaction plan

After evaluating all comments, produce a structured reaction plan:

| Comment | Verdict | Governing standard | Proposed action |
|---------|---------|-------------------|-----------------|
| File path + line, first sentence (truncated) | One of the five verdicts | Skill/rule name + relevant section (or "general principles") | Code change summary, full draft reply text (composed per **delivered-text-g** stack, in a fenced code block), or question to ask |

Present the full reaction plan to the user. The user may:

- Approve all
- Approve selectively
- Override specific verdicts
- Request re-evaluation of specific comments

Do not proceed to execution until the user approves.

### 4. Execute

After approval, switch to **Agent** mode and execute:

**PR thread replies**: **skip posting PR thread replies when the PR is fully approved.** The fixes speak for themselves -- the reviewer already approved and doesn't need per-thread acknowledgments. Code changes (below) are still executed; only the reply-posting ceremony is silenced.

When the PR is not fully approved, post a reply for each approved comment. Follow the **delivered-text-g** skill for tone and formatting (text type: "PR review reply"). Structure by verdict:

- **Agree-fix / Partial** -- acknowledge the concern, reference the fix or alternative approach.
- **Disagree** -- state the governing standard, explain the reasoning concisely, propose keeping the current approach.
- **Need-context** -- ask the targeted question.
- **Agree-defer** -- acknowledge validity, explain why it's deferred, and what the user will decide.

**Code changes**: for "Agree-fix" and "Partial" verdicts, make the changes. Follow **commit-conventions-g** for commit structure.

### 5. Push and notify

Delegate to **commit-and-push-g** to push the committed changes.

Before deciding on any Slack message, identify the PR's Slack thread (see **Thread identification** below) and read it. Note any reviewer message that asks the author for a decision or reports an action the author must undo (e.g. cancelled auto-complete), and check the PR state for that action.

**Skip the Slack "Updated -- ready for re-review" notification when the PR is fully approved and no reviewer in the thread is waiting on the author.** The PR already meets its merge policy; there is no re-review needed. When a reviewer is waiting, reply in the thread with what was done or decided instead of "ready for re-review" -- no `@mention`, and present it to the user for approval before posting. Either way, still push the code changes via **commit-and-push-g**.

Only after the push succeeds, when the PR is not fully approved, and when at least one reviewer who left feedback has written in the PR's Slack thread, post a Slack thread reply. If none of them has written there, skip it: the PR thread replies already notify them. Identify the reviewers from the PR's comment threads or votes.

**Thread identification**: from conversation context, a preceding `/submit-feature-g` invocation, or the PR's linked Slack thread. If no thread is identifiable, skip the Slack reply and note this to the user.

**Thread reply**: follow the **delivered-text-g** skill (text type: "Slack message"). The **communication-templates-g** Slack Review Thread Reply author template (section 11) applies ("Updated -- ready for re-review"). Apply the thread reply rule from that template: no `@mention` -- the reviewers who wrote in the thread follow it. Present the Slack reply to the user for approval before posting, per **external-communications-g**.

### 6. Evolve

Follow the **capture-improvement-g** skill.
