---
name: prune-merged-g
description: Removes local worktrees and branches that have already been merged into the default branch. Use when cleaning up merged feature branches and their associated worktrees.
disable-model-invocation: true
---

# Prune Merged

Remove all local worktrees and branches that have already been merged into the default branch.

Follow the **worktree-layout-g** skill for all path and naming conventions.

## Steps

### 1. Resolve the repository root and default branch

- Run `git worktree list` to identify the **main worktree** path (`<root-repo>`).
- Determine the default branch from the remote: `git symbolic-ref refs/remotes/origin/HEAD`.
- Fetch latest remote state with `git fetch --prune` so merge status is accurate.
- All merge comparisons below use the remote-tracking ref `origin/<default-branch>`, never the local default branch (which may be arbitrarily behind).

### 2. List merged branches

Before comparing, ensure `git fetch --prune` has completed in this run (re-run it if step 1 was skipped or failed) so `origin/<default-branch>` is current.

Collect all local `feature/*` branches (per the worktree-layout skill naming convention). Exclude the default branch itself.

For each feature branch:

1. **Fast-forward to remote** -- if the branch has a remote tracking branch, fast-forward it so the local ref is up-to-date: `git fetch origin feature/<id>:feature/<id>` (this is safe for branches not currently checked out; for checked-out worktrees use `git -C <worktree> merge --ff-only`).
2. **Compare by patch content** -- use `git cherry origin/<default-branch> feature/<id>` to check whether the branch's patches are already applied to the default branch. A branch is considered merged if `git cherry` produces no output or only lines starting with `-` (already upstream). If any line starts with `+`, the branch has unapplied patches and should be kept.
3. **Check for a release target** -- if step 2 found `+` lines, the branch may be a release port. Pick the `origin/release/*` ref with the fewest `git rev-list --count origin/release/<x>..<branch>` commits. If that count is lower than `git rev-list --count origin/<default-branch>..<branch>`, re-run `git cherry` against that release ref. A branch is merged if either comparison has no `+` lines.

Record the ref the branch merged into as its **merge target** (`origin/<default-branch>` unless the release comparison decided it). Steps 6 and 8 compare against the merge target.

### 3. Identify associated worktrees

For each merged branch, check whether a corresponding worktree exists at `<root-repo>/feature/<id>` (via `git worktree list`).

For each such worktree, run `git -C <worktree> status --porcelain`. If it produces output, mark the item `merged (uncommitted changes)` in the summary table (step 7), exclude it from removal by default, and list the dirty files so the user can decide.

### 4. Detect orphaned worktree directories

List all directories under `<root-repo>/feature/`. For each directory, check whether:
- A matching local branch (`feature/<dirname>`) exists, OR
- A registered worktree points to that path (via `git worktree list`).

Directories with neither are **orphaned**. Include them in the summary table (step 7) with status `orphaned directory`.

### 5. Detect unrecognized local branches

List all local branches and exclude the expected set:
- The default branch
- `latest-stable`, `main`, `master`
- `release/*` and `feature/*` branches

Any remaining branches are **unrecognized** -- likely leftover from ad-hoc PR checkouts or experiments. Include them in the summary table (step 7) with their last commit subject + age as description. Run the step 2 comparison (including the release target check) on each: status `merged` when it passes, otherwise `stale (unrecognized)`.

For each unrecognized branch, check `git worktree list --porcelain` for a worktree that has it checked out. Record that path in the Worktree column and run the step 3 dirty check on it.

### 6. Gather branch descriptions

For each merged branch, resolve a short description using the first source that yields a meaningful result:

1. **Work item title** -- if the `<id>` is numeric and Azure DevOps MCP tools are available, fetch the work item title.
2. **Last commit subject** -- `git log -1 --format="%s" feature/<id>`. Skip if the subject is unhelpful (e.g., "wip", "fix", a single word with no context).
3. **Diff-stat summary** -- `git diff --stat $(git merge-base <merge-target> feature/<id>) feature/<id>`. Condense the output into a compact area-of-change description (e.g., "4 files in `src/auth/`, `src/api/`").
4. **"(no description)"** -- if no source yields a result (e.g., empty branch with no unique commits).

Truncate descriptions to ~60 characters for table readability.

### 7. Present the plan

Show the user a summary table of what will be removed:

```
| Item              | Description                          | Worktree                    | Status              |
|-------------------|--------------------------------------|-----------------------------|---------------------|
| feature/123       | Add user authentication flow         | <root-repo>/feature/123     | merged              |
| feature/456       | fix: resolve null pointer in parser  | (none)                      | merged              |
| feature/789       | 4 files in src/auth/, src/api/       | <root-repo>/feature/789     | merged              |
| feature/321       | Refresh filters on as-of change      | <root-repo>/feature/321     | merged (uncommitted changes) |
| (dir) 116816      | --                                   | <root-repo>/feature/116816  | orphaned directory  |
| feature/654       | Port fix to 26_4                     | (none)                      | merged (release/production_2026/26_4) |
| pr-125102-merge   | Merge PR 125102 (3 months ago)       | (none)                      | stale (unrecognized)|
| user/135011/fix   | Fix exposure rounding (2 weeks ago)  | <root-repo>/user/135011/fix | merged              |
```

When the merge target isn't the default branch, name it in the Status column.

**Wait for user confirmation before proceeding.** If the user declines, stop.

### 8. Remove worktrees, branches, and orphaned directories

For each confirmed item, follow the worktree-layout skill cleanup order:

1. **Merged branches with worktrees** -- remove the worktree first: `git worktree remove "<root-repo>/feature/<id>"`, then delete the branch: `git branch -d "feature/<id>"`.
2. **Merged branches without worktrees** -- delete the branch: `git branch -d "feature/<id>"`.
3. **Orphaned directories** -- remove directly: `rm -rf "<root-repo>/feature/<dirname>"`.
4. **Unrecognized branches** -- if step 5 found a worktree for the branch, remove it first (`git worktree remove "<path>"`), then remove its empty parent directories up to `<root-repo>`. Then delete the branch: `git branch -d "<branch-name>"`. If `-d` fails because the branch was never merged into the default branch (e.g., squash-merged via PR), fall back to `-D` after confirming with the user.

Use `-d` (not `-D`) so git refuses if the branch has unmerged changes.

If `-d` refuses a branch that step 2 classified as merged, the PR was squash- or rebase-merged: its patches reached the default branch under different hashes, which `-d`'s ancestry check does not see. Re-run `git cherry <merge-target> <branch>` immediately before deleting. If no line starts with `+`, record the branch tip SHA (`git rev-parse <branch>`) and delete it with `git branch -D`. Otherwise keep the branch and report it as not removed.

If the current working directory is inside a worktree being removed, switch to the main worktree first.

### 9. Prune stale worktree entries

Run `git worktree prune` to clean up any stale tracking entries (e.g., worktrees whose directories were previously deleted outside of git).

### 10. Confirm completion

Print a summary of what was cleaned up:

- Number of worktrees removed
- Number of branches deleted, with the tip SHA of each branch deleted with `-D` (restore with `git branch <branch> <sha>`)
- Number of orphaned directories removed
- Number of unrecognized branches deleted
- Number of stale worktree entries pruned
- Any items that could not be removed (and why)

### 11. Evolve

Follow the **capture-improvement-g** skill.
