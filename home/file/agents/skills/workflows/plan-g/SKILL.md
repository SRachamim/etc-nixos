---
name: plan-g
description: Produces a proposed sequence of commits to ship work in a single PR, including behaviour-preserving refactoring commits when needed. Extracts structured requirements (FR/NFR/AC) for traceability regardless of input type. Use when planning a feature, bug fix, or task from a ticket, textual description, or tech design.
disable-model-invocation: true
---

# Plan

Observe the given input and produce a proposed sequence of commits to ship in a single PR. When the codebase needs structural preparation, the plan includes behaviour-preserving refactoring commits before feature commits, ordered so that each commit is independently valid.

Fowler's two-hats rule says to alternate between restructuring and adding behaviour -- never both at once. This command produces a single plan that may contain both kinds of commit, with refactorings preceding the feature work they enable.

## Input

Accept **any** of the following:

1. **Ticket reference** -- an Azure DevOps work item ID (e.g. `12345`) or full URL. Fetch it via MCP and extract title, type, description, acceptance criteria, state, assignee, iteration, children, linked PRs/commits, and comments.
2. **Textual description** -- a plain-language description of the feature, bug, or task (e.g. "separate the pricing logic from the order module so we can reuse it in the subscription flow"). Treat the text as the authoritative specification.
3. **Tech design or plan** -- a document, plan output, or inline specification describing the desired architecture.
4. **Context inference** -- if no explicit input is provided, follow the **resolve-current-work-item-g** skill to derive the ticket from the current branch or ADO association. If resolved, treat it as a ticket reference and proceed with step 1.

When multiple inputs are provided, they supplement each other. When both a ticket and additional text are provided, the text supplements the ticket -- it does not replace it.

## Steps

### 0. Enter Plan mode

Require **Plan** mode following the **mode-gate-g** skill. The planning phase (steps 1--9) is read-only analysis and design -- Plan mode keeps the focus on discussion rather than edits. The user will switch back to Agent mode when they approve and want implementation to begin.

### 1. Clarify the goal

> **Orchestrated mode**: when this skill is called from an orchestrating skill (e.g. **deliver-feature-g**) that has already resolved the work item and provided full context, skip interactive confirmation of understanding. Do not ask clarifying questions -- infer all context from the work item and any supplementary text the orchestrator provided. Proceed directly with the gathered context.

- **If ticket**: apply the **work-item-context-g** skill to gather the full picture -- the work item itself, its relations, linked PRs, hyperlinks, and comments. Use the skill's structured summary as the authoritative context for the rest of the plan.
  - **Successor awareness**: identify successor work items -- items whose Predecessor link points to this item, i.e. work blocked on the current item's completion. For each successor, fetch its description and acceptance criteria (batch-fetch via `search_workitem` if not already retrieved). Note what each successor expects the current item to deliver: interfaces, modules, data shapes, or capabilities it will build upon. Treat these expectations as additional constraints on the target state.
- **If text or design**: restate the target state or requirement in your own words. When running standalone (not orchestrated), confirm understanding before proceeding. In orchestrated mode, proceed directly.
- Identify what the code should look like after the change -- which modules exist, how responsibilities are distributed, what types and interfaces are in play.
- Identify the **invariants** (what must remain true) and the **degrees of freedom** (what can vary).

### 2. Extract requirements

Apply the **extract-requirements-g** skill to produce structured requirements (FR/NFR/AC/C/A/OS). The input varies by source:

- **Ticket**: pass the work-item-context-g output from step 1.
- **Text or design doc**: pass the goal statement and any specification text from step 1.

The extracted requirements feed into:

- Step 3 (prior art research -- requirements inform what patterns to search for).
- Step 6 (commit planning -- **verification-strategy-g** maps requirements to verification levels; commits get a Traceability column).
- Step 8 (plan output -- includes a Requirements section and open questions appear in Notes).

### 3. Research prior art

Apply the **prior-art-research-g** skill. Search the internet for established patterns and approaches that address the problem domain, with a preference for functional and DDD solutions. Summarize relevant findings and note which patterns are worth adopting. These findings inform how the codebase is examined in the next step and which design-lens principles matter most.

### 4. Understand the codebase

#### Parallel exploration

Follow the **parallel exploration** procedure in the **context-engineering-g** skill. Typical questions:

- What modules and files own this responsibility today?
- What types, interfaces, or contracts define the boundary?
- What tests cover the affected area?
- What upstream/downstream consumers depend on this code?
- What extension points exist that the change should leverage?

Synthesise the results into one mental model of the current state, the gap, and the extension points.

If parallel execution is unavailable, proceed sequentially with the guidance below.

#### Sequential fallback

Based on the goal, search the codebase for relevant code:

- Locate files, modules, and functions in the affected area.
- Read key files to understand the current implementation.
- Identify the boundaries of the change: which modules, layers, or services are affected.
- Map existing **extension points** -- tagged unions, generic dispatch sites, combinator interfaces, layered data -- that the change should leverage rather than bypass.
- Identify the **gap** between the current structure and the target state.

Spend enough time here to form a concrete mental model. Don't guess -- read the code.

### 5. Apply the design lenses

Apply the **design-lenses-g** skill using the **planning framing** for all three lenses (refactoring, flexibility, architecture). Not every principle will be relevant to every change.

When this step reveals multiple viable paths with no clear winner under the priority ladder, suggest invoking `/compare-approaches-g` to explore candidates in parallel before proceeding to step 6.

### 6. Draft the plan

Design a sequence of **steps** to ship the change. Most steps are commits; some may be non-commit actions (e.g. creating a follow-up task for TODO comments). Don't add work-item state transitions as steps, because **submit-feature-g** and PR auto-complete own them. Every step will become a TODO item during implementation (step 10).

Design commits following the **commit-conventions-g** skill. Documentation updates must be included in the same commit that introduces the code change making them stale -- never in a separate follow-up commit. For restructuring commits, each commit applies one refactoring and must leave the codebase compiling and tests passing.

Order commits so that earlier refactorings enable later ones. Test-addition commits go first.

When designing test or verification commits, apply the **verification-strategy-g** skill to determine which levels each requirement needs. Use the FR/NFR/AC IDs from step 2 to map each requirement to its verification levels. Assign the minimum set of levels that together achieve 100% confidence, and only include levels the workspace supports.

Before planning any test or verification commit, read the testing rule of each domain the change touches (found through the domain's `AGENTS.md` or rules index, e.g. fgrepo `client/.cursor/rules/project/client-testing-standards.mdc`). Where it excludes a kind of change from tests (configuration, schema, declarative code), plan no test for that change and say so in the Notes. Sibling test files are not evidence of the current standard.

When choosing between alternative approaches or orderings, apply the **decision-priorities-g** skill to select the stronger option.

For each step, specify **summary fields** and **detail fields**.

Present the summary fields as a table row -- these columns contain only short values:

| Field | Description |
|-------|-------------|
| **#** | Sequence number |
| **Type** | `commit` or `action` |
| **Title** | Commit message following the project's conventions (per workspace rules), or short description (for actions) |
| **Key Files** | Files expected to be touched (commits only; `--` for actions) |
| **Traceability** | Which FR/NFR/AC/C IDs from step 2 this commit addresses (`--` for actions) |

Present the detail fields as a `#### Step N` section below the table -- these contain prose that would be unreadable inside table cells:

- **Description** (unnamed opening paragraph) -- what the change does and why.
- **Technique** -- which catalog refactoring technique it applies. Omit when not applicable.
- **Flexibility** -- which design-lens principle(s) this step honours and how. Omit when not applicable.
- **Validation** -- how to verify this step is correct (per workspace rules and project tooling).

### 7. Validate against successors

When successor work items were identified in step 1, verify that the planned design accommodates their needs:

- For each successor, check that the plan's target state provides the interfaces, modules, data shapes, or capabilities the successor expects.
- If the plan introduces an abstraction or API boundary, confirm the successor's requirements can be met through that boundary without requiring further restructuring.
- If a gap is found, either adjust the plan to close it (e.g. widen an interface, add an extension point) or note it explicitly in the plan's Notes section as a known limitation.

Skip this step when no successor work items exist or when the input was not a ticket.

### 8. Present the plan

Apply the **objective-communication-g** skill to all plan text -- summaries, design-lens commentary, notes, and step detail prose.

#### Materialize as a Cursor plan

If the agent has access to a plan-creation tool (e.g. Cursor's `CreatePlan`), use it to materialize the plan as a reviewable, editable artifact rather than outputting it only in the chat thread. Pass:

- **name**: the plan title (e.g. "Add subscription pricing support").
- **overview**: the Summary section (1--2 sentences).
- **plan**: the full plan body below (from "## Plan:" through "### Notes").
- **todos**: one todo per Implementation Step row, with content set to the step's Title prefixed by its Type in brackets (e.g. `[commit] feat: add subscription pricing support`).

If no plan-creation tool is available, fall back to outputting the plan as markdown directly in the thread.

#### Plan format

Whether materialized or output as text, the plan content follows this structure:

```
## Plan: <Title>

**Source**: <ticket link, design reference, or "textual description"> | **Type**: <type> | **State**: <state or "n/a">

### Summary

<1–3 sentence summary of what needs to happen and why>

### Requirements

| ID | Category | Requirement |
|----|----------|-------------|
| FR-1 | Functional | ... |
| NFR-1 | Non-functional | ... |
| AC-1 | Acceptance | ... |
| C-1 | Constraint | ... |

### Target State

<Include when restructuring is involved. Description of the desired structure after the restructuring commits are applied.>

### Design Lens

<Which 2–3 principles matter most for this change and why>

### Implementation Steps

| # | Type | Title | Key Files | Traceability |
|---|------|-------|-----------|--------------|
| 1 | commit | `test: add missing tests for pricing module` | `tests/...` | AC-1 |
| 2 | commit | `refactor: extract pricing into dedicated module` | `src/...` | -- |
| 3 | commit | `feat: add subscription pricing support` | `src/...` | FR-1, FR-2 |
| 4 | action | Create task for TODO comments | -- | -- |

#### Step 1 -- `test: add missing tests for pricing module`

Add unit tests covering the current pricing calculation paths to lock in
behaviour before refactoring.

**Validation**: `pnpm test -- --filter @org/pricing` passes; coverage report
shows new lines covered.

#### Step 2 -- `refactor: extract pricing into dedicated module`

Move pricing functions from `order.ts` into a new `pricing/` module.
Re-export from the original location to avoid breaking consumers.

**Technique**: Extract Module
**Flexibility**: Additive -- new module, no import changes in consumers.
**Validation**: `pnpm build && pnpm test` passes; no import changes in
consumer modules.

#### Step 3 -- `feat: add subscription pricing support`

Implement `calculateSubscriptionPrice` in the new pricing module.

**Flexibility**: Postel's law -- wider input types accepted.
**Validation**: New unit tests pass; `pnpm test:types` clean.

#### Step 4 -- Create task for TODO comments

Create an ADO task for the three TODO comments introduced in step 3.

**Validation**: Task exists in ADO.

### Notes

<Any risks, open questions, or alternatives worth mentioning. Open questions from requirements extraction (step 2) appear here.>
```

### 9. Iterate

Wait for approval, modifications, or questions before implementing.

### 10. Implement the plan

Once the user approves, implement the plan **in the exact sequence presented**. Build the TODO list and execute each item following the **plan-execution-g** skill.

### 11. Evolve

Follow the **capture-improvement-g** skill.
