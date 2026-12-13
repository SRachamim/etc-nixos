---
name: draft-review-g
description: "Compose the final delivered text for all consolidated review findings and present the complete review output, ready for posting via /submit-review-g. Reads raw findings from the conversation (output of /review-pr-g, /review-pr-fixes-g, or /triage-finding-g). Use after the review and optional triage steps, before /submit-review-g."
disable-model-invocation: true
---

# Draft Review

Compose the final delivered text for all consolidated findings and present the complete review output, ready for posting.

This skill absorbs the drafting work that was previously in `/review-pr-g` (steps 6--7) and `/review-pr-fixes-g` (steps 7--8). The heavy **delivered-text-g** composition happens here, not during the review itself -- saving time when the agent and user are working in parallel.

## Steps

### 1. Load delivered-text stack

Load **delivered-text-g** and follow its routing table for text type "PR review comment." Load all applicable layers before composing any text.

### 2. Read raw findings from context

Collect the authoritative findings list from the conversation:

- If `/triage-finding-g` was invoked one or more times, the most recent findings list (after all triage decisions) is authoritative.
- Otherwise, the raw findings output from `/review-pr-g` or `/review-pr-fixes-g` is authoritative.

When the review is Slack-originated (the review skill's input was a Slack link) and no earlier `/triage-finding-g` or `/draft-review-g` in the conversation reacted, react `eyes` on that Slack message now (`reactions_add` with its channel and timestamp; `already_reacted` counts as success), per the **review-pr-g** Slack reaction signals: the user starts on the review with this draft.

If a `/review-pr-g` or `/review-pr-fixes-g` is still in progress (e.g. reviewer subagents running), queue the draft and run it right after the raw review and any queued triage decisions are presented -- don't stop. If no review has started and the conversation contains no raw findings from a preceding review skill, tell the user and stop.

### 3. Compose comment text

For each finding, compose the literal ADO comment text:

- Follow the **communication-templates-g** PR Review Comment template (Brief / Standard / Thorough tiers based on the depth the issue needs).
- Internally classify each finding per the **code-review-g** skill (Blocking / Suggestion / Nit) for verdict logic, but do not include severity labels in the comment text.
- Each comment must include the specific file path and line range.
- When a comment includes a code sketch, check every identifier, literal, and function signature in it against the real types on the source branch (read the type definitions or the call's overloads). Change any sketch that wouldn't type-check before presenting it. Also check it against the lint-enforced bans the loaded rules name (e.g. fgrepo client/: hand-written `x is T` predicates under `no-restricted-syntax`) and against the repo's ESLint config for the sketched file's path (e.g. fgrepo client/: `functional/immutable-data` bans property assignment outside classes), and change any sketch that would fail lint. A sketch that needs a mutation the config bans (a DOM or canvas setter) must say so and name the approved exception, not leave the author to add a suppression. When the sketch is a spec, also check its `describe`/`it` tree and imports against the repo's testing-standards rule, as the Test coverage dimension of **code-review-g** does for reviewed specs.
- Inline code that itself contains a backtick (template literals) must use a longer delimiter (``` `` ... `` ```) or a fenced block -- a single-backtick span ends at the first inner backtick and breaks the rendering in ADO.
- When a comment states how a tool, script, config, or CI step behaves (what a test command checks, what a tsconfig includes), read the script or config on the source branch and confirm the claim before presenting it. A subagent report is not verification.
- When a comment cites a count or other quantitative evidence (files matching a pattern, call sites, occurrences), re-run the exact search on the source branch before presenting it, and state in the comment what the count covers (e.g. "declare a `*Props` type next to React code"). Check the search tool's regex dialect: `git grep -P` for `\b` and other Perl escapes. A number carried over from the raw review is not verification.
- Do not include praise -- every comment must be actionable.

### 4. Compose review summary

Produce an overall summary:

- **Verdict**: request changes (one or more blocking findings) or comment-only (no blocking findings).
- **Design evaluation highlights** (when the preceding review included a design evaluation): the reconstructed plan (goal, approach, commit strategy) and design-level findings.
- **Findings count by internal severity**: N blocking, N suggestions, N nits.

### 5. Compose follow-up actions (when preceded by `/review-pr-fixes-g`)

When the preceding review was a follow-up (`/review-pr-fixes-g`), also compose thread resolution actions:

- **Threads to resolve** (`Fixed`): list thread IDs. No reply needed -- the status change is sufficient.
- **Threads to reactivate** (`Active`): compose the follow-up reply text for each, explaining what's still missing. Present each reply in a fenced code block. **When the PR is fully approved** (see `PR approval status` in the `/review-pr-fixes-g` output), skip composing follow-up reply text -- list the thread and its target status only. The status change communicates the resolution; reply text adds noise on an already-approved PR.
- **Threads unchanged**: list thread IDs. No action needed.

### 6. Compose Slack actions (when the review was Slack-originated)

**Skip this step when the PR is fully approved** (see `PR approval status` in the `/review-pr-fixes-g` output). The author already has the green light; a Slack ping for fix verification adds friction without value.

When the original `/review-pr-g` was triggered from a Slack message, compose Slack actions for **every** review round -- including follow-up reviews preceded by `/review-pr-fixes-g`. Do not skip because a previous round already posted a reaction or reply.

Compose:

- **Reaction**: the emoji to add (`:speech_balloon:` for comment/suggest, `:leftwards_arrow_with_hook:` for reject, `:white_check_mark:` for approve). The exact reaction depends on the anticipated verdict from step 4 -- present the default and note that `/submit-review-g` will use the actual verdict keyword.
- **Thread reply**: follow the **delivered-text-g** skill (text type: "Slack message"). The **communication-templates-g** Slack Review Thread Reply template (section 11) applies -- select the "initial review" or "follow-up review" variant based on whether the preceding review was `/review-pr-g` or `/review-pr-fixes-g`. For `reject` verdicts, include the one-line summary of blocking issues. Present the draft reply text. A comment-only verdict maps to two submit keywords with different replies -- present both, labelled (`comment` -> "Reviewed", `suggest` -> "Reviewed -- LGTM with suggestions"), so `/submit-review-g` posts the one matching the keyword it receives.

### 7. Present the complete review

Show everything to the user:

- The overall summary and verdict from step 4.
- Every finding with its literal post text in a fenced code block. Before each post text block, include the relevant diff hunk (with `diff` syntax highlighting) so the user has inline context for the approval decision. The diff hunk is for the user's benefit in the chat -- it is not part of the posted comment text.
- Thread resolution actions (if follow-up review, from step 5).
- Slack actions (if Slack-originated, from step 6).

This is the single approval gate for the review content. The user can request edits to any finding's text before proceeding to `/submit-review-g`.

**Wait for user approval** before the user proceeds to `/submit-review-g`. The approval covers the review content. The posting action and vote are confirmed separately in `/submit-review-g`.

### 8. Evolve

Follow the **capture-improvement-g** skill.
