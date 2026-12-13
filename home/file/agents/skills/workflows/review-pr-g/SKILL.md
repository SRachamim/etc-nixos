---
name: review-pr-g
description: "Performs a structured code review on a pull request and presents raw findings. Use when given a PR ID, inferred from the current branch, or extracted from a Slack message. Follow up with /triage-finding-g, /draft-review-g, and /submit-review-g to compose and post."
disable-model-invocation: true
---

# Review PR

Given a PR ID (or inferred from the current branch or a Slack message), perform a structured code review and present raw findings. This is the first step of the review pipeline -- follow up with `/triage-finding-g` (optional, per manual note), `/draft-review-g`, and `/submit-review-g` to compose and post the review.

## Repository-specific scope

Some repositories require reviewing only a subset of changed files. When the PR belongs to a scoped repository, **ignore** all files outside the listed paths -- do not read, evaluate, or comment on them.

| Repository | Included paths | Excluded (examples) |
|---|---|---|
| `fgrepo` | `client/` | `devops/`, `automation/`, `backend/`, and anything else outside `client/` |

## Diff scope

**Only files present in the PR's git diff are in scope for review.** Do not treat open editor tabs, recently viewed files, IDE-attached context, or any other workspace state as part of the PR. The git commands in step 2 are the sole authority on which files and commits belong to the PR.

## Conversation title

The conversation is titled `review-<work item id>`, per the Workflow titles section of the **conversation-naming-g** skill. In Claude Code the `name-review-session` hook sets it when the prompt passes a PR ID or URL. When the PR comes from a Slack message or the branch, or the agent has no such hook, rename the conversation after step 2 if the agent can; otherwise skip.

## Slack reaction signals

When the PR was resolved from a Slack message, react to tell the requester the user is on it. The reaction appears as the user's own (the Slack token is a user token) and requires no additional approval -- the user opted in by invoking the workflow with a Slack link.

| Moment | Reaction | When it fires |
|--------|----------|---------------|
| User starts on the review | `eyes` | The user's first `/triage-finding-g` or `/draft-review-g` in the conversation -- not during this skill. The agent's raw review isn't the user's attention yet: review-inbox runs it unattended, often hours before the user looks. |

The reacting skill uses the `channel_id` and message timestamp parsed in step 2. Treat `already_reacted` errors as idempotent success.

Post-review Slack signals (`:speech_balloon:`, thread replies, etc.) are handled by `/submit-review-g`.

## Steps

### 1. Resolve the PR

Determine the PR using one of the following, in priority order:

1. **Explicit argument** -- the user provided a PR ID directly.
2. **Slack message** -- the user shared a Slack message containing a review request. Extract the PR link or ID from the message.
3. **Branch name** -- find the active PR whose source branch matches the current branch.

If none yields a PR, ask the user and stop.

### 2. Gather context

- Fetch the PR details (source and target branches) via `repo_get_pull_request_by_id`. PR title and description are fetched for navigation only -- they are not review inputs (see the **code-review-g** skill's Review Inputs section).
- Fetch the user's existing threads on the PR (`repo_list_pull_request_threads`, filtered to the user's email). When the description or replies say content moved to or from sibling PRs, fetch the user's threads there too. For each resolved thread, check on the source branch that the fix landed, and report it in a thread-by-thread table. Brief the reviewers with resolved decisions as settled context, and drop findings that only reverse one unless new evidence contradicts it -- flag any kept reversal for the user. Only the user's own resolved threads are settled. A thread from another reviewer that the author closed or declined is context, not a decision: pass on the author's reasoning and have the reviewers check it against the rules again.
- **If the PR was resolved from a Slack message** (step 1, option 2):
  - Parse the Slack link to extract `channel_id` and `thread_ts` (insert dot before last 6 digits of the `p`-prefixed timestamp).
  - Don't react yet: `eyes` waits for the user's first triage or draft (see **Slack reaction signals**).
  - Call `conversations_replies` with the extracted `channel_id` and `thread_ts` to retrieve the full thread.
  - If there are no thread replies, call `conversations_history` scoped around the timestamp to capture surrounding messages for context.
  - Scan the thread/surrounding messages for:
    - **Reviewer notes** -- specific areas to focus on, known concerns, or questions.
    - **Urgency signals** -- time pressure, blocking status, or deployment deadlines.
    - **Related links** -- additional PRs, work items, or documents referenced in the conversation.
  - Incorporate any findings into the review scope -- e.g. if the requester asks "please check the error handling in X", prioritise that area during steps 4-5.
- Verify the current workspace is the PR's repository. If not, stop and ask the user to switch.
- Run `git fetch origin` to ensure remote refs are current.
- List PR commits: `git log --oneline origin/<target>..origin/<source>` (two-dot -- commits reachable from source but not target).
- List changed files: `git diff --name-only origin/<target>...origin/<source>` (three-dot merge-base syntax -- only changes introduced by the source branch).
- These commands are the sole authority on the PR's scope (see **Diff scope** above).
- Fetch the PR's latest policy builds (fgrepo: `get_build_for_pr`, then `analyze_build_failures` with `includeLogTail` for a failed build). Map compile, lint, and test errors in in-scope files onto the diff and pass them to the reviewer subagents as verified evidence. Cite the build ID in any finding they back.

### 3. Read the diff

- If the repository has a scope filter (see **Repository-specific scope** above), discard changed files outside the included paths before proceeding.
- When the agent can spawn subagents, step 5 delegates line-level reading. Here, read only what step 4 needs: the commit messages, `git diff --stat origin/<target>...origin/<source>`, and the hunks behind any design question. Otherwise read the whole diff:
  - Read each PR commit individually using `git show <sha>` for a commit-by-commit view.
  - Alternatively, read the full PR diff using `git diff origin/<target>...origin/<source>` when a holistic view is more useful.
  - For each changed file, read surrounding context beyond the diff hunks from the PR revision (`git show origin/<source>:<path>`), not the working tree -- the local checkout may be on a different revision. When the ref is in a shell variable, write `"${ref}:<path>"` -- zsh reads `$ref:c...` as a history modifier.

### 4. Evaluate design

Skip this step entirely when:

- The PR is trivial -- a single commit touching one module with no restructuring, no design decisions, and no new file, type, or abstraction (script, tool, helper).

Even when the rest of this step is skipped, run **Check for existing solutions** for every new type, interface, or abstraction the PR adds -- one new type is enough to trigger it.
- An approved tech-design plan already exists for this work and is visible in the commit history or a preceding `/review-plan` outcome. If the design was already reviewed and accepted, the PR review focuses on implementation correctness (step 5) rather than re-evaluating architecture.

Apply the full design evaluation when the code (as read in step 3) exhibits architectural significance -- any of the following hold:

- Introduces new architectural patterns, abstractions, or data flows not already present in the codebase.
- Deviates from established codebase conventions (non-standard approaches to a problem the codebase already solves elsewhere).
- Makes design decisions that set precedent -- future code will likely follow the pattern introduced here.
- Changes how components interact, introduces new integration points, or reshapes domain boundaries.

Supporting quantitative signals (not sufficient on their own, but reinforce the assessment):

- The PR contains 3 or more commits.
- Changes span 2 or more modules or packages.
- Commits include restructuring (refactor-prefixed messages, large file moves or renames).

#### Reconstruct the implicit plan

From the commit sequence, infer:

- The **goal** -- what the PR is trying to achieve.
- The **target state** -- what the codebase should look like after the PR lands.
- The **ordering strategy** -- are refactorings separated from behaviour changes? Are tests added before the code they protect?
- The **design decisions** -- what alternatives were implicitly rejected by the chosen approach.
- The **defect behind a guard** -- when the PR adds a preventive constraint (type rule, lint, validation) rather than a fix, trace the runtime consumer that produces the defect. Check that the guard covers every input path that reaches it, keys on a named set rather than one literal, and exposes no unchecked route to call sites.

#### Check for existing solutions

When the PR introduces a new abstraction (component, hook, utility, module, service, type, or interface), search the codebase for existing abstractions that address the same problem. Treat as new abstractions too: a styled element that rebuilds a control another component provides, a styled element that declares layout (`display: flex`, `gap`, alignment) a layout primitive already provides (fgrepo client/: `components/Layout`), and a style override that reaches into another component's internals (`${Other} button`) -- for an override, ask whether the target component should own a variant. Look for:

- Same domain concept under a different name.
- Same type shape -- for a new type or interface, exported or module-private, an inline object type in a generic bound or parameter annotation (`<F extends { readonly fieldId: string }>`), or a `Pick`/`Omit` projection in a type alias or signature (a finding on its own, per **code-review-g** Convention compliance), grep its field names (e.g. `added` + `removed`) across the repository, starting with sibling files. A type with `loading`/`error`/data fields is remote-data state: look for the codebase's ADT for it (e.g. `DatumEither`) before accepting separate booleans.
- Renamed composition -- a new type alias that only names a composition of library types (e.g. `Option<Zipper<A>>`) adds a name, not a concept. Ask to drop it, or to name it after its parts the way fp-ts does (`OptionZipper`, like `TaskEither`) in the inner type's existing extension module (e.g. `@fg/util/Zipper`).
- Same structural pattern applied to a related use case (e.g. collapsing header vs. collapsing footer).
- Utility functions or hooks that already encapsulate the logic being re-implemented.

If a match exists, evaluate whether the PR should **reuse** the existing abstraction, **compose** with it, or **generalize** it into a shared solution. A new abstraction that reimplements logic already present elsewhere is a design finding (severity: Suggestion or Blocking depending on the degree of duplication). Also consider dropping the requirement that motivated the new code -- a one-line option change can make a new script unnecessary.

When the PR adds an operation to an existing entity or module (a mutation, endpoint, or repository method), compare it with the sibling operations (create, update). Check that it goes through the same layers (repository, ACL, error mapping) and sits in the same file slot. An operation that skips a layer its siblings use, or sits in its own file, is a design finding.

#### Research prior art

Apply the **prior-art-research-g** skill to check whether established patterns or approaches exist for the problem domain the PR addresses. Compare the PR's approach against known patterns from the FP, DDD, and software design literature. Note whether the PR aligns with, adapts, or departs from established solutions.

When the PR changes how a third-party library or tool is configured or used (cache policies, framework options, client setup, CLI flags), the library's own docs come first: check whether the change is the documented fix for the diagnosed problem, and confirm the behaviour it relies on in the version the repo pins (lockfile, `node_modules` source).

When the PR removes, forks, or ports a dependency or external tool and reimplements what it did -- an entry leaves a `package.json`, a script stops calling it (including `npx` calls), or the PR adds a replacement whose switch-over comes later -- run **prior-art-research-g** on the replacement before accepting it: an upstream patch or option (find out who maintains it and whether they are reachable, e.g. a current or former colleague in git history), maintained alternatives, a thin wrapper or memo around the old dependency, and how other tools avoid the work (e.g. sampling). Read the removed package's locked source to see what the rewrite actually changes, and weigh the in-house code's size against the best alternative.

#### Apply the design lenses

Apply the **design-lenses-g** skill using the **review framing** for all three lenses (refactoring, flexibility, architecture). Apply the **decision-priorities-g** skill to check whether the chosen approach respects the priority ordering (correctness > changeability > DX, governed by simplicity).

#### Gap analysis

- **Missing steps** -- work the PR implies but doesn't include (e.g. a migration, a config change, an export update).
- **Unacknowledged risks** -- breaking changes, performance implications, or edge cases the commits don't account for.

### 5. Evaluate code

When the agent can spawn subagents, delegate the line-level evaluation so the diff stays out of the main context:

- Spawn the **reviewer** subagent with the target and source refs, the commit list, the in-scope file list, and the standards listed below. For more than about 15 files, spawn one reviewer per module or package, each with its own files. The brief must:
  - **Forbid checkout** -- no `git checkout`/`git switch` in the workspace. Reviewers read branch files with `git show <source-ref>:<path>`, writing `"${ref}:<path>"` when the ref is in a shell variable (zsh reads `$ref:c...` as a history modifier).
  - **Require the standards in full** -- the reviewer reads every listed standard completely before evaluating and ends its report with a "Standards read" list. A standard it skipped is reported as a gap, not judged from a summary.
  - **Pass the user's review preferences verbatim** -- quote them from memory word for word. A paraphrase drops their scope (e.g. "all new specs") and the reviewer softens the fix.
  - **Name the placement sweep** -- check every new type, function, or constant -- exported or module-private -- against the module placement rule in **code-review-g** Convention compliance, including those added to files that predate the PR:
    - **Primary type** -- take it from inputs, outputs, and the domain of a returned function: a function from flags to `Endomorphism<ReadonlyArray<T>>` belongs with `T`. A new named type is its own primary type: when the PR adds a type together with functions that take or return it, the target is the type's own module (fgrepo client/: Function Placement step 4), even when the host file is a valid home for its other functions. A function whose input and output is a shared type (`ConnectionInput → ConnectionInput`) but which hard-codes the caller's policy (a field name, a filter value) is still a function on that type: its generic part, with the policy as parameters, goes to the type's module, and only the policy stays by the caller.
    - **Target** -- run the rule's search for an existing module of the primary type (fgrepo client/: Function Placement step 2) and name it. When both a lib and an app module exist for the type, name the lib module for a helper that uses no app types (e.g. a `number → number` helper goes to `@fg/util/number`). When a helper builds a value of a lib type by hand (e.g. `FunctionalAccess`), search that type's module for a constructor it re-implements (`fromEntries`, `of`, `singleton`). For a pure function inside a component directory, also walk the directory-level ladder (fgrepo client/: `component-directory` § Pure function placement) and name the level that fits, or state that none does. A constant or predicate that names a subset of another type's values (`ReadonlyArray<AggType>`) goes to that type's module (fgrepo client/: client-module-anatomy Derived Subsets). A constant that only re-annotates `identity` or another library function is a finding: use the library function.
    - **Host file** -- the current host never settles placement. A host that predates the PR, that matches a banned pattern (`*-helpers.ts`, `utils.ts`), or that already holds a function on the same input type is never a reason to lower severity or to propose a new file. A type in a grab-bag (fgrepo client/: a component directory's `types.ts`, `confTypes.ts`) passes only when it is a props interface shared by several components; any other type (a callback bundle, a value shape) gets its own PascalCase module, and functions over it move there too -- the size of the move is never a reason to keep them in a feature file. Cite a sibling type already extracted from the same grab-bag (fgrepo client/: `global/DeleteMode.ts`).
    - **File name** -- check every new file's name against the rule's File Naming (fgrepo client/: a file that exports an interface or type is PascalCase and named after it); a kebab-case sibling is not precedent.
  - **Name the spec-tree sweep** -- for every added or modified spec file, list the `describe`/`it` tree of each new block and count its setup (`jest.mock(` calls, `jest.fn` spies, hand-written stand-ins for a capability such as a repository env or a `{ mutate }` client, providers, `render`/`renderHook`, fake timers, and `unsafeCoerce`/`as` casts that build an argument), then check both against the repo's testing-standards rule and the Test coverage dimension of **code-review-g** -- heavy setup to reach a small rule is a finding, also when the PR only adds an assertion to a spec that predates it. A cast that builds an argument is Blocking when the repo's testing-standards rule bans it: ask to narrow the subject's parameter to the fields it reads and build the value from the type's existing arbitrary, never a typed stand-in. A mocked internal module (e.g. a logger) or capability means the code under test isn't pure: open the spec finding with that, before any structure points, and name the pure function to extract and test without mocks -- a value built from injected functions (handlers, callbacks) counts as pure, so a call-order rule is never a reason to conclude nothing can be extracted. When the subject is only wiring, ask to delete the spec. A spec whose subject is a thin call into a library (one `cache.evict`) or that hand-builds the library's internal shapes (`__typename` records, cache entries) tests the framework: ask to delete it -- a falsifiable assertion does not make it a test of our logic. For every hand-built domain value -- object literals, and values built with the type's `zero`/`of` constructor in specs and `*.fixture.ts` -- name the type's existing arbitrary or codec as the Test coverage dimension directs. Give each spec a Test Structure verdict against the rule (fgrepo client/: one root `describe`, a namespace import with nested describes named `Alias.functionName`, `it` titles starting with "should", one scenario per `it`), and list a clean spec as clean. Report all Test Structure violations as one finding that lists each spec and names the lint enforcement (e.g. `jest/valid-title` with `mustMatch`), never as scattered nits. Give it its own F-number even when the same spec already has a setup or cast finding -- never fold the structure list into another finding's text. Every spec, not a sample.
  - **Name the signature sweep** -- for every new or changed predicate, guard, or `is*` function, check its declared type against the repo's refinement rules (fgrepo client/: functional-programming § Predicate and refinement). A boolean check whose body narrows (`instanceof`, a tag comparison, a codec `.is`) but is typed `Predicate` is a finding, and so is one that replaces an inline check that narrowed.
  - **Name the naming sweep** -- check the name of every new exported function or combinator against the naming conventions in the loaded rules and **functional-typescript-g** (fp-ts: `map`/`flatMap`/`contramap` by what the function does to its input or output, effect suffixes such as `TaskEither`). A function that maps a repository's input through a TaskEither and binds nothing is a `contramap*`, not a `flatMap*`.
  - **Name the styling sweep** -- for every new `styled.*` declaration, compare its CSS declarations with the layout primitives (fgrepo client/: `components/Layout`, per the `layout-primitives` rule) and with existing styled elements and components of the same role (grep the declarations). Report each match as a reuse finding, and give menu or list rows to the component that owns the list. Then run the repo's CSS checklist (fgrepo client/: the `css-axioms` quick checklist) on every added declaration and name each failed item in the finding (a physical property such as `width`/`height`, `px` spacing, a selector into another component). Also flag any hunk that removes a layout-primitive usage (`Layout.*`) and adds a styled element in its place.
  - **Name the effect sweep** -- for every added `useEffect`/`useLayoutEffect`, apply the repo's effect rule (fgrepo client/: `minimize-use-effect` Decision Test; it has no `globs`, so load it by description). An effect that dispatches or sets state from a prop is the "adjust state on prop change" anti-pattern even when lint stays silent (the lint plugin does not flag `dispatch`). Trace what the copied state does on the prop's next change: a stale mode surviving navigation is a correctness finding.
  - **Mark compile claims** -- a claim that code fails to type-check, lint, or test is verified only when a policy build from step 2 shows the error at that line; otherwise the reviewer labels it unverified.
  - **Trace lifecycle claims to the root** -- before claiming component state survives (or is lost on) a navigation or prop change, walk the ancestors from the route element up to the app root for anything that unmounts children: a wrapper rendering a fallback while it resets (fgrepo client/: `containers/App/WithRouteApolloClient.tsx` renders `<Loading />` on every pathname change), a `key` derived from the location, a Suspense boundary, an auth or feature gate. Cite the ancestor checked, or label the claim unverified and ask for an E2E that starts from the exact state.
- For fgrepo PRs with changed files under `client/`, also spawn the **quality-reviewer** subagent with an isolation brief as defined by the **client-quality-focus-g** skill.
- Merge the returned findings, drop duplicates, and check each against the diff hunk it cites before carrying it into step 6. Re-run any check a reviewer reports as skipped (at minimum the commit-message rules) before merging its findings. A finding that asks to use a token, helper, or convention must quote the governing rule's text that requires it for that exact case (e.g. the property a style token is used on) -- drop it when the rule scopes it elsewhere. Then check each finding's proposed fix:
  - When the fix patches the author's approach, check whether the tool or library has a standard idiom that removes the problem (flag precedence, a built-in option) and propose that instead.
  - When the fix moves or extracts code into another file, check the target against the placement rule (fgrepo client/: the `client-module-anatomy` Function Placement procedure). Drop the suggestion if no valid home exists.
  - When the fix includes a code sketch, check it against the real types on the source branch (return types, non-empty arrays, overloads) and the repo's ESLint config for the file's path. Drop or rework a finding whose only fix doesn't type-check or lint. A sketch that narrows a type uses an interface the wider type `extends`, or a plain typed prop -- never `Pick`/`Omit` (see **code-review-g** Convention compliance).

Otherwise, evaluate inline and run the same sweeps: list every added declaration (`git diff origin/<target>...origin/<source> | grep '^+export'`, plus new module-private ones) and check each against the placement rule, check the `describe`/`it` tree of every added or modified spec, check the declared type of every new or changed predicate, check the name of every new exported function against the loaded naming conventions, compare every new `styled.*` declaration with the layout primitives and same-role styled elements and run the CSS checklist on its declarations, and check every added effect against the effect rule. Either way, the standards are the same: apply the **code-review-g** skill for general review standards.

Additionally:

- Apply the **functional-typescript-g** skill if the PR contains TypeScript files.
- Apply the **commit-conventions-g** skill to evaluate commit structure and hygiene.
- **Load relevant workspace rules**: the target repository may define conditional workspace rules (rules scoped to specific file patterns or content domains) that don't auto-load during review -- the agent reads diffs via git commands rather than opening files through the editor, so path-based triggers may not fire. Match mechanically, not by recall: for every conditional rule in the scoped domain (e.g. `.cursor/rules/**/*.mdc`), read its `globs` frontmatter, test it against the in-scope changed files, and read every rule that matches in full before evaluating. A partial read (one section) misses the rest of the rule, e.g. the naming section of a style rule. Also load rules whose description matches content in the diff (e.g. CSS rules for stylesheet changes, React hook rules for hook changes). Pass the loaded rules to the reviewer subagents and list them in the raw review header. Always-applied rules are already in context.
- **fgrepo client/ quality gate**: When the PR belongs to fgrepo and includes changed files under `client/`, read the repo-level `client-code-quality-gate` skill (`client/.agents/skills/client-code-quality-gate/SKILL.md`) and apply its verification checks (Sections A--C) to each changed client/ file during code evaluation. Quality gate checks are conditional on each check's "When to run" trigger -- skip checks whose trigger does not apply. Map quality gate severity to review findings: `blocking` items become blocking review findings, `warning` items become suggestions. A single check can bundle sub-conditions of different gravity -- map on the sub-condition that actually failed, not the check's headline severity. When the mapped severity differs from the headline, state the deviation and its reasoning in the finding so the severity is reproducible. This loading is mandatory -- do not rely on path-based auto-discovery.

### 6. Present raw findings

Output the review results directly in the conversation using the structured template below. Do not use `CreatePlan`, plan tools, or external documents -- the output must be inline markdown in the chat so downstream skills (`/triage-finding-g`, `/draft-review-g`) can read it from conversation context.

Use a lightweight internal format -- no **delivered-text-g** composition, no fenced code blocks of literal post text.

#### Output template

```
## Raw Review: [PR #<id>](<ADO PR URL>)

**Repository**: <name> (repo ID: <id>)
**Branches**: `<source>` → `<target>`
**Commits**: <count> (<first-sha>..<last-sha>)
**Changed files**: <count>
**Slack-originated**: yes (channel: <id>, ts: <ts>) / no
**Rules loaded**: <conditional rules matched in step 5, or "none">
**Sweeps run**: placement <n declarations>, spec-tree <n spec files>, signature <n predicates>, styling <n styled declarations>, effect <n effects>

### Design Evaluation

> Present only when step 4 applied. Omit this entire section for trivial PRs.

**Goal**: <reconstructed goal from the commit sequence>
**Target state**: <what the codebase should look like after the PR lands>
**Commit strategy**: <ordering assessment -- refactorings separated? tests first?>
**Design decisions**: <what was chosen and what was implicitly rejected>

Design findings (if any):
- <design-level concerns, gap analysis results, prior-art observations>

### Findings

#### F1 [Blocking] `src/path/to/file.ts` L42-48

<What the problem is. Why it matters. The concrete alternative --
how to solve it differently.>

#### F2 [Suggestion] `src/path/to/other.ts` L15

<What the problem is. Why it matters. The concrete alternative.>

#### F3 [Nit] `src/path/to/another.ts` L100-105

<What the problem is. The concrete alternative.>

### Summary

| Severity | Count |
|----------|-------|
| Blocking | N |
| Suggestion | N |
| Nit | N |

**Verdict indicator**: request-changes / comment-only / clean
**Next**: `/triage-finding-g` (if you have manual notes) → `/draft-review-g` → `/submit-review-g`
```

#### Template rules

- **PR link** in the `## Raw Review` heading must be a clickable markdown link to the ADO PR page. This is the first thing the user sees -- it lets them open the PR in parallel while reading the review output.
- **Finding headings** use the format `#### F<n> [Severity] \`file/path\` L<start>-<end>` (or `L<line>` for single-line findings). The range must be postable as-is by `/submit-review-g`: the file is in the PR diff, and both `<start>` and `<end>` are non-blank lines in the source-branch file (a blank line yields an empty selection in ADO -- move to the nearest non-blank line in the hunk). When the issue lives in a file outside the diff, anchor on the in-diff line that causes or mirrors it and name the outside file in the body. The `F<n>` identifier is stable -- `/triage-finding-g` references findings by this ID.
- **Severity** is one of `Blocking`, `Suggestion`, or `Nit` per the **code-review-g** skill.
- **Issue description** (the body under each finding heading) must include: what the problem is, why it matters, and the concrete alternative. This is the raw judgment -- `/draft-review-g` transforms it into delivered text.
- **Sweeps run** counts what each step 5 sweep covered. A sweep with n > 0 that did not run means the raw review is incomplete: run it before presenting, never note it as skipped.
- **Design Evaluation** section appears only when step 4 ran. When omitted, the `### Findings` section follows directly after the header.
- **Verdict indicator**: `request-changes` when any finding is Blocking, `comment-only` when all findings are Suggestion or Nit, `clean` when there are zero findings.
- **Verification**: count listed findings against issues identified in steps 4--5. If any issue lacks a corresponding `F<n>` entry, add it now.

This output becomes the input for `/triage-finding-g` (if the user has manual notes) or `/draft-review-g` (if not).

### 7. Evolve

Follow the **capture-improvement-g** skill.
