# Terminal-Based AI Development Environment Guide

A keyboard-driven, Vim-native development environment optimized for AI agent workflows, managed declaratively through Nix.

> **macOS note:** Throughout this guide, `Alt` means the **Option** key. Ghostty is configured with `macos-option-as-alt = true`, so pressing Option sends Alt to all programs inside the terminal.

## Architecture Overview

```
AeroSpace (tiling window manager)
  └── Ghostty (terminal emulator)
        └── tmux session
              └── tmux window (per worktree, created by `wm add` / `wm open`)
                    ├── Claude Code (AI agent CLI)
                    └── Shell (zsh + starship + atuin; run nvim + claudecode.nvim here)
```

workmux gives each agent a **window** inside the session you are already in, and
you manage it from the dashboard (`Ctrl+b g`) or the `wm` CLI.

## Tools Reference

| Tool | Purpose | Config Location |
|------|---------|-----------------|
| AeroSpace | Tiling window manager (macOS) | `home/file/aerospace/aerospace.toml` |
| Finicky | Default browser handler: work links (ADO, FundGuard, Slack, Datadog) open in the FundGuard Chrome profile | `home/file/finicky/finicky.js` (cask `finicky`) |
| Ghostty | GPU-accelerated terminal | `home/darwin.nix` (programs.ghostty) |
| tmux | Terminal multiplexer (stock keybinds + 5 plugins) | `home/shared.nix` (programs.tmux) |
| workmux | Worktree + tmux window per agent | Homebrew `workmux`; `home/programs/workmux/` |
| review-inbox | One drafting review conversation per Slack-requested PR, fed by requests and fix follow-ups | `home/programs/review-inbox/` |
| sprint-board | My work items in the team's current ADO sprint | `home/programs/sprint-board/` |
| Neovim | Editor | `home/programs/neovim/` |
| Claude Code | AI agent CLI | `home/shared.nix` (home.packages; settings via programs.claude-code) |
| ctx | Per-thread work item / PR / pinned links | `home/file/ctx/ctx.sh` |
| Starship | Shell prompt | `home/shared.nix` (programs.starship) |
| Atuin | Shell history with fuzzy search | `home/shared.nix` (programs.atuin) |
| lazygit | Git TUI | `home/shared.nix` (programs.lazygit) |
| yazi | File manager TUI | `home/shared.nix` (programs.yazi) |
| btop | System monitor TUI | `home/shared.nix` (programs.btop) |
| lazydocker | Docker TUI | `home/shared.nix` (home.packages) |
| Catppuccin Mocha | Color theme (all tools) | `home/shared.nix` (catppuccin module) |
| Fira Code Nerd Font | Primary font | `home/shared.nix` (home.packages) |

## Getting Started

### 1. Apply the Configuration

After cloning this repository:

```bash
cd /Volumes/Development/github.com/srachamim/etc-nixos.git/main
sudo darwin-rebuild switch --flake .#macbook   # first time only
switch   # afterwards: applies this checkout, no sudo password
```

### 2. Open Ghostty

Run `tmux attach` to rejoin the running server, or `tmux` to start it.

### 3. Create Your First Agent Window

From inside tmux, in a repository:

```bash
wm add feature/12345-my-feature
```

This creates the worktree and a tmux window with Claude and a shell. Move between
windows with `Ctrl+b n` / `Ctrl+b p` or the dashboard (`Ctrl+b g`).

## Daily Workflows

### Single-window vim + Claude Code

1. `wm add <branch>` (or `wm open <branch>` for an existing worktree)
2. Split panes with stock tmux (`Ctrl+b %`, `Ctrl+b "`) — Claude, nvim, shell
3. Edit in nvim; send selections with `<leader>as` (see claudecode.nvim below)
4. `Ctrl+b d` to detach; `tmux attach` reattaches

### Parallel agents with workmux

Each task gets a worktree and a tmux **window** in the current session, so you
start it from inside tmux:

```bash
wm add feature/12345-my-feature     # worktree at ../feature-12345-my-feature, claude + shell
wm add fix-flaky-login -p "Fix the flaky login test"
wm list                             # worktrees, agent state
wm merge                            # from inside the worktree: merge, then clean up
wm rm fix-flaky-login               # drop without merging
```

- Worktrees land next to `main` (`worktree_dir: ".."`); workmux turns the
  branch's slashes into dashes.
- Tabs show the agent state: working (peach), waiting for input (yellow), done
  (green). Claude Code reports it through hooks in `~/.claude/settings.json`.
- Claude gets upstream's skills: `/workmux`, `/worktree` (fan out tasks),
  `/coordinator` (spawn, monitor and merge agents), `/merge`, `/rebase`,
  `/open-pr`. They are fetched on `switch` from the release that matches the
  installed binary.
- Known quirk: workmux names the project after the main worktree's directory,
  so the dashboard labels every repo `main`.

### ADO-driven work (skills + workmux)

Use **`/checkout-worktree-g <id> [starting-ref]`** inside tmux when you need Azure
DevOps work-item metadata, branch naming (`feature/<id>-<slug>`), and activation. It
creates the worktree per **worktree-layout-g** (`<root>/feature/<id>-<slug>`),
triages and activates the item in the invoking session, then runs
`wm open <branch>` as its last step, which switches you to the new window.

Use **`/close-worktree-g`** after merge for ADO verification and cleanup. Its last
step runs `wm remove -f <branch>`, which removes the worktree, its window and the
local branch, so no window is left behind. Run from inside that window, it closes
its own session.

### Current sprint (sprint-board)

`Ctrl+b b` (or `sprint-board`) opens an fzf popup over the work items assigned
to you in the team's current iteration (`programs.sprint-board.team`, default
`Carbon`), in the order work flows (`programs.sprint-board.stateOrder`: New, ReOpened,
Active, Code Review, Stabilizing, Triaged, Blocked, …, Resolved, Deployed,
Closed), then by priority, then oldest first; states keep ADO's colours. The status line shows the sprint, the days left, how many
items are resolved or done, and how many nothing blocks you on (`▶ N
unblocked`). The tmux status bar shows the same count (`▶ 6 sprint`, nothing
at 0; click it to open the board), and a sound plays when it changes: Ping when
an item becomes workable, Bottle when one stops. While a tmux server runs, the
status bar rebuilds rows older than 10 minutes (review-inbox's poll interval) in the background
(`programs.sprint-board.statusRefresh`), so the count stays current with the
board closed. NEXT says what an item waits for, with `▶` when it's on you:
`▶ triage` (New, ReOpened), `▶ ready` (proposed, every predecessor done),
`▶ unblocked` (Blocked, but every predecessor is done: update its state),
`▶ fix PR` (a reviewer rejected or waits for you), `▶ fix build` (the PR's build failed), `▶ doing` (in progress,
nothing open before it), else `⏳ review` (an active PR waits for reviewers)
or `⏸ #<id>` (a predecessor still open; `⏸ blocked` for Blocked with no
links). Columns: state, NEXT, ID, priority (P1 red, P2 yellow), type, title, remaining hours,
a green branch mark when `repoPath` has a worktree on the item's branch (any
`<prefix>/<id>-<slug>`),
the PR (an active one first; `+N` for more): `●` active or `○` draft, required
approvals (`2/4`; `↩` a reviewer waits for the author, `✗` rejected) and the
latest `gated-common` build on its merge ref (`⟳` running, `✔`, `✘` failed,
`◑` partly, `⊘` canceled; `programs.sprint-board.buildPipeline`), or
`✓ merged`, and the agent working on the item
(`working`, `waiting`, `done` or `open`). The preview shows work hours, parent,
tags, predecessors (green when done), children, the worktree's branch and path, linked PRs with approvals, votes and build, the description, the
acceptance criteria and the agent's last lines. Keys are the review history's: `j`/`k`, `g`/`G`,
`^d`/`^u`, `/` search, `v` preview, `r` refresh, `q` quit; `enter` jumps to the
item's agent (else opens the work item), `o` opens the work item, `p` its PR.
`a` starts an agent: a window `wi-<id>` in the current session running
`/deliver-feature-g <id>` (`/fix-bug-g` for bugs and escaped defects) in
`programs.sprint-board.repoPath`; the skill then opens the item's worktree
window, which `enter` and `a` prefer from then on. `t` picks one of the item's type's states and sets it
(ADO's refusal, such as a field the state requires, stays on screen until a
key). `e` asks for the remaining and completed hours (`enter` on an empty
answer keeps the value). It opens on the last rows and refreshes on open and
every 30s while open; while closed, only the status bar refreshes it (above).

### Pull-based PR reviews (review-inbox)

`review-inbox poll` keeps one Claude conversation per PR, named `review-<PR id>`
in a window of the same name in the `reviews` tmux session, and feeds it
`/prepare-review-g`. Before opening one it looks for a conversation already
reviewing the PR (a running one named `review-<PR id>`, or a transcript from the
last `followUpDays` with that name or a review command on the PR or its Slack
link), such as one you started yourself, and adopts it instead of duplicating it.
A re-review request for such a PR is then typed into the adopted conversation.


- **Review requests**: Slack DMs and mentions from the last `maxAgeDays` that
  link an active ADO PR still waiting for your vote; and PR links posted by
  others in `channels.names` (#help-cinfra, #team-cinfra, #team-carbon,
  #full-stack, #help-full-stack) when the PR requires `channels.requiredTeam` (Reviewers - CInfra)
  and no other member approved for the team yet. In the threads of PR posts
  from the last `followUpDays`, whatever team the PR requires, a reply that
  mentions you asks for your review, and the poster's reply after yours
  ("please review again") asks for a re-review. PRs that didn't reach you
  through Slack (plain ADO reviewer assignments) are ignored, and so are PRs
  someone in `skipReviewedBy` (Gilad Dayagi) already started reviewing (voted on,
  commented on or merged), unless you voted or commented on them first: once you're involved, the PR stays yours.
- **Cleanup**: each poll and each list refresh close the windows of PRs that
  need nothing more from you: ignored (`x`), merged, abandoned, or handled by
  someone in `skipReviewedBy` before you got involved; a handled one is also
  ignored, so it stays gone if that reviewer's vote resets. It closes every window of such a
  PR, including duplicates. Their conversations stay on disk; `review-inbox open <id>`
  resumes one.
- **Fixes addressed**: Slack DMs and mentions that link a PR and say it was
  fixed, addressed or is ready for re-review; and the thread author's reply after
  your last reply in a review thread (started within `followUpDays`, 30), once the PR has a
  push or a comment by its author after your reply (a bare "Thanks" waits for
  one; later polls check it again). The prompt is typed
  into the pane running the PR's conversation, wherever it is, once it's idle
  (deferred to a later poll while it's busy), or resumes the conversation in a
  new window when nothing runs it, so `/review-pr-fixes-g` runs where the first
  review ran.

Slack-sourced prompts carry the message link, so the review reads the thread.
`:eyes:` goes on the request when you start on it (your first
`/triage-finding-g` or `/draft-review-g`), not when the agent reviews, and
`/submit-review-g <verdict>` posts at once: the draft you saw is the approval. Slack search needs the `search:read` scope on
`SLACK_MCP_XOXP_TOKEN` for DMs and mentions. Without it, review-inbox reads
your DM with each author of an active PR (created in the last `maxAgeDays`, or
naming you as reviewer) instead; that misses group DMs, mentions and requests
from someone other than the author. The channel scan and thread replies read
history and work without it. At most `maxOpen` (3) conversations review at
a time: one running a review step (`/prepare-review-g`, `/review-pr-g`,
`/review-pr-fixes-g`), not one waiting for your triage. When a review finishes
and PRs are queued, a Claude Code Stop hook (`review-inbox stopped`) polls at
once, so the next one starts without waiting for the schedule.

The windows (`maxAgeDays`, `followUpDays`) count back from each source's last
successful poll, not from now, so requests sent while no poll ran (Mac asleep,
no tmux server) are picked up by the next one; a gap counts for 30 days at
most. A source that fails keeps its old start time
(`~/.local/state/review-inbox/sources/<name>.last`).

The agent stops with the raw findings. Jump to the window (from `Ctrl+b v` or
`workmux dashboard`), review the PR yourself, add your notes with
`/triage-finding-g <note>`, then run `/draft-review-g` and
`/submit-review-g approve|comment|suggest|reject`. Close the window when you're
done; a later follow-up resumes the conversation.

- A launchd agent polls at login, after `switch`, and every `interval` seconds
  (default 600) while a tmux server runs; it logs to `~/Library/Logs/review-inbox.log`.
- `review-inbox poll --dry-run` lists what the next poll would do
  (`new`, which opens or adopts, and `follow`, which sends or resumes).
- `Ctrl+b v` opens the review history TUI: the poller's status (up since, last
  poll, next poll, how many are reviewing), then every PR from Slack you still
  have to take care of (not merged, abandoned or handled by `skipReviewedBy`),
  oldest Slack ask first (ASKED: the request, or the latest re-review ask, which
  moves a PR down), with target branch, work items,
  author, review rounds, status and agent state. STATUS is the last stage the review reached (AGENT shows whether
  its conversation is working on the next): `noted` (queued or opened, nothing
  to do yet), `reviewing`, `reviewed` (your turn: triage and/or draft),
  `drafting…`, `drafted` (your turn: `/submit-review-g`), `submitting…`,
  `confirm submit` (your turn: the submit waits for your yes), then your verdict (`approved`,
  `approved w/ sugg`, `commented`, `waiting author`, `rejected`). A fixes
  round (any review step after the first: `/prepare-review-g` runs
  `/review-pr-fixes-g` then) shows `re-reviewing`, then `drafted`: it drafts the
  follow-up without waiting for your triage (`re-reviewed` when a re-review ran
  without drafting; one whose draft has nothing to post keeps showing your
  last verdict, not yours to act on).
  `needs input` (permission prompt) and `failed` (claude exited) override
  them. A `▶` and a highlighted STATUS mark the PRs waiting for you
  (`reviewed`, `re-reviewed`, `drafted`, `confirm submit`, `needs input`, `failed`, with the
  agent not working), and the status line counts them (`▶ 2 need you`). The tmux status bar shows
  the same count (`▶ 2 reviews`, nothing at 0; click it to open the list), and a sound plays when it
  changes: Glass when a PR starts waiting for you, Pop when one stops. The preview shows reviewers'
  votes, author pushes, round times and the agent's last lines. Keys are
  vim-style: `j`/`k` move, `g`/`G` top and bottom, `^d`/`^u` half a page, `/`
  searches (`enter` keeps the filter, `esc` drops it; `esc` again quits), `q`
  quits. `enter` jumps to the pane running the PR's conversation (resuming a
  closed one), `o`/`w`/`s` open the PR, work item and Slack link, `p` polls now
  (the status line shows `polling…`, and new windows appear as soon as it ends,
  with `reviewing…` while their agent works), `a` turns the search line into a
  `Slack link:` prompt (`enter` adds it in the background, `esc` cancels; the
  status line shows `adding…`, then `added <id>` or why it failed) and reviews
  the PRs it links to now (see `review-inbox add`), `r` refreshes, `x` ignores the PR
  (e.g. someone else already reviewed it: its window closes, it leaves the list,
  and later requests and follow-ups for it are skipped; the conversation is kept)
  and `v` moves the preview (bottom, right, hidden). It opens on the last rows at once and
  refreshes them in the background (about 6s; the status line says
  `refreshing…`, else `rows from HH:MM`), then every 30s. Each poll and each
  finished turn of a review conversation also rebuild them while it's closed,
  so it opens on current statuses.
- `review-inbox open <id>` jumps to a PR's window the same way.
- `review-inbox add <Slack message link>` reviews the PRs the message links to
  at once, for a request the poll missed or one you want ahead of the queue.
  A thread reply without a PR link uses its thread's first message. A PR
  without a conversation gets a new `review-<id>` window; one with a
  conversation gets a re-review, typed into it (or deferred while it's busy).
  Adding a link again acts again, for every PR it links to.
  It skips the reviewing limit and the Slack sources' filters, unignores the
  PR, and lists it like any Slack request (source `slack-link`; pending links
  in `manual.tsv`). An added PR is pinned (`pinned.tsv`): nothing prunes it
  automatically, even when someone in `skipReviewedBy` handles it or it was
  already merged; it leaves when it merges or is abandoned after you added it,
  or when you ignore it (`x`).
- `review-inbox ignore <id>` / `unignore <id>` does the same as `x` / undoes it
  (`~/.local/state/review-inbox/ignored.tsv`).
- `review-inbox list` shows the PRs with a conversation and their session IDs
  (`~/.local/state/review-inbox/prs.tsv`; handled events in `events.tsv`).

### Per-thread context (files, diffs, panes, pages)

A **thread** is one worktree: one branch, one work item, one PR, one workmux window.
Files, diffs and panes are already grouped by it — two additions group the *pages*.

**Read pages without a browser.** PR threads, work item fields and build logs reach
the agent pane through the Azure DevOps MCP server and the skills that wrap it
(`/review-pr-g`, `/trace-pr-comments-g`, **work-item-context-g**). Text browsers
cannot render ADO's authenticated SPA pages — don't reach for one.

**Bind the browser to the thread with AeroSpace.** Give each active thread a letter
workspace (`A`–`Z`, already persistent in `aerospace.toml`) holding its Ghostty
window and its Chrome window. AeroSpace places a new window in the focused
workspace, so opening Chrome from inside the thread's terminal lands it beside that
terminal. `Alt+<letter>` then switches the whole thread — terminal and pages — at
once. No AeroSpace config change is needed.

**Open the thread's pages with `ctx`.** The work item comes from the branch name
(`feature/12345-slug` → 12345) and the PR from `az repos pr list`, so a fresh
worktree needs no setup.

| Command | Action |
|---------|--------|
| `ctx` | Open work item, PR and pinned links as one browser window in this workspace |
| `ctx wi` / `ctx pr` | Open just the work item / pull request |
| `ctx ls` | List this thread's links |
| `ctx add <name> <url>` | Pin a non-derivable link (dashboard, test run) to this thread |
| `ctx rm <name>` | Unpin a link |

Pinned links live in the worktree's git directory, so they are removed with the
worktree. Set `CTX_BROWSER` to use a browser other than Google Chrome.

## Keybinding Philosophy (default-first)

**Principle:** Use each tool's **stock, documented keybindings**. Customize only when two layers would bind the same key to different actions. Cosmetic config (themes, fonts) is fine; keybind overrides are not.

### Layer ownership

| Layer | Modifier / pattern | Owns |
|-------|-------------------|------|
| AeroSpace | `Alt+*` | macOS window/workspace tiling |
| Ghostty | (none for splits) | Terminal rendering; passes keys through |
| tmux | `Ctrl+b` prefix, then key | Pane/window/session management |
| workmux dashboard | `Ctrl+b g`, then its keys | Agent overview (popup) |
| review-inbox history | `Ctrl+b v`, then its keys | PR review history (popup) |
| sprint-board | `Ctrl+b b`, then its keys | My current ADO sprint (popup) |
| Neovim | `<leader>*`, `gd`, `Ctrl+w h/j/k/l` | Editor, LSP, Telescope |
| Claude Code | `/commands`, vim mode in input | Agent chat |
| TUIs (lazygit, fzf, atuin) | Each app's defaults | Git, search, history |

### Why prefix discipline works

tmux only acts **after** the `Ctrl+b` prefix. Bare `Ctrl+h/j/k/l` reach Neovim for split navigation. Bare `Ctrl+n/p` reach Telescope in pickers. No bridge plugin required.

**Cross-pane (nvim → adjacent tmux pane):** `Ctrl+b` then `h/j/k/l` (bound in `home/shared.nix`; stock tmux only binds the arrow keys).

### Navigation flow

```
Keypress
  ├── Alt held?        → AeroSpace (workspaces, windows)
  ├── Ctrl+b prefix?   → tmux (panes, windows, detach)
  └── otherwise        → focused app (nvim, Claude, lazygit, shell, …)
```

## Keybinding Reference

### tmux (prefix `Ctrl+b`)

| Keys | Action |
|------|--------|
| `Ctrl+b d` | Detach from session |
| `Ctrl+b %` | Split vertical (in the current pane's directory) |
| `Ctrl+b "` | Split horizontal (in the current pane's directory) |
| `Ctrl+b h/j/k/l` | Move between panes (repeatable; `l` replaces stock last-window) |
| `Ctrl+b H/J/K/L` | Resize pane by 5 cells (repeatable; `L` replaces stock last-session) |
| `Ctrl+b c` | New window (in the current pane's directory) |
| `Ctrl+b n` / `Ctrl+b p` | Next / previous window |
| `Ctrl+b [` | Copy mode (scroll); `q` to exit |
| `Ctrl+b r` | Reload tmux config (replaces stock refresh-client) |

Plugin and tool bindings. Every one lands on a key stock tmux leaves unbound, so the
default-first principle above still holds — `l`, `L` and `r` remain the only shadowed
keys.

| Keys | Plugin | Action |
|------|--------|--------|
| `Ctrl+b Tab` | extrakto | Fuzzy-grab paths, URLs and quoted strings from the pane |
| `Ctrl+b F` | tmux-fzf | Fuzzy switch session / window / pane |
| `Ctrl+b u` | fzf-tmux-url | Pick a URL from the scrollback and open it |
| `Ctrl+b y` | yank | Copy the command line to the system clipboard |
| `Ctrl+b Y` | yank | Copy it and paste it into the pane |
| `y` (copy mode) | yank | Copy the selection to the system clipboard |
| `Ctrl+b Ctrl+s` | resurrect | Save the session layout |
| `Ctrl+b Ctrl+r` | resurrect | Restore the saved layout |
| `Ctrl+b g` | workmux | Dashboard popup (all agents, diffs, jump to one) |
| `Ctrl+b v` | review-inbox | Review history popup (poller status, every reviewed PR, jump to its agent) |
| `Ctrl+b b` | sprint-board | Current sprint popup (my work items, their PRs and children) |
| `Ctrl+b a` | workmux | Jump to the agent that finished or waits for input; repeat to cycle |
| `Ctrl+b A` | workmux | Toggle between the current and the previous agent |
| `Ctrl+b Ctrl+t` | workmux | Toggle the agent status sidebar |

`Ctrl+b Tab` is the one to learn first: it lifts file paths straight out of an
agent's output without touching the mouse.

Sessions survive a restart. tmux-continuum saves every 10 minutes and restores
the last save when the tmux server starts, so the first `tmux` after a reboot
brings back every session, window and pane. If it comes up empty anyway, press
`Ctrl+b Ctrl+r` before the next autosave replaces `last` with the empty state;
older saves stay in `~/.local/share/tmux/resurrect/`. Afterwards use `tmux attach`: a bare
`tmux` adds an empty, numbered session. Saves leave out numbered sessions that
hold one window of only shells (and the workmux sidebar), unless a client is
attached, so those don't come back after a restart. Panes that ran
Claude Code reopen with their own conversation: each save also records which
session every Claude pane runs (`claude-sessions.tsv` next to the saves), and
the restore resumes it, falling back to `claude --continue`. If the workmux
sidebar was on, a resurrect hook replaces the restored sidebar shells with a
fresh sidebar. Don't also run
`wm resurrect`: the windows are already open. `Ctrl+b Ctrl+s` saves on demand,
e.g. right before a reboot.

### Mouse

Mouse mode is on. Dragging selects into the tmux buffer and scrolling enters copy
mode. Hold `Option` (or `Shift`) to fall back to Ghostty's own selection when you
want to copy across panes.

### Neovim — Navigation (Telescope)

| Key | Action |
|-----|--------|
| `<leader>p` | Find files |
| `<leader>g` | Live grep (ripgrep) |
| `<leader>b` | Switch buffer |
| `<leader>h` | Recent files |
| `<leader>T` | Tags |
| `<leader>t` | Buffer tags |
| `<leader>d` | Diagnostics list |
| `<leader>s` | Document symbols |

Inside Telescope: `Ctrl+j/k`, `Ctrl+n/p`, `Enter`, `Ctrl+x/v`, `Esc` — all stock; tmux does not intercept bare Ctrl keys.

### Neovim — LSP

| Key | Action |
|-----|--------|
| `gd` | Go to definition |
| `gy` | Go to type definition |
| `gi` | Go to implementation |
| `gr` | Show references |
| `K` | Hover documentation |
| `<leader>rn` | Rename symbol |
| `<leader>ca` | Code action |
| `<leader>f` | Format |
| `[g` / `]g` | Previous/next diagnostic |
| `<leader>e` | Line diagnostics |
| `<leader>q` | Diagnostics to location list |

### Neovim — Claude Code (claudecode.nvim)

| Key | Action |
|-----|--------|
| `<leader>as` | Send visual selection to Claude |
| `<leader>ab` | Add current buffer to Claude context |
| `<leader>aa` | Accept Claude's proposed diff |
| `<leader>ad` | Deny Claude's proposed diff |

Claude runs in its own tmux pane; the plugin opens no split. Run `/ide`
in Claude and pick Neovim (again after restarting either side). Once
connected, Claude sees the current selection automatically, and
`<leader>as` adds it to the prompt as an `@file#Lx-y` mention.

Edits that Claude asks permission for open as a diff in nvim: accept with
`<leader>aa` or `:w`, deny with `<leader>ad` or by closing it. Edits that
are already allowed (auto-accept or auto mode) apply without a diff; review
those afterwards with `/diff` or `<leader>gd`. `Shift+Tab` cycles the
permission mode.

### Neovim — Git

| Key | Action |
|-----|--------|
| `<leader>lg` | Open LazyGit |
| `<leader>gd` | Open diff view |
| `<leader>gh` | File history |
| `<leader>gc` | Close diff view |

### Neovim — Utility

| Key | Action |
|-----|--------|
| `<leader>yp` | Yank `filepath:line` (normal) or range (visual) |
| `<leader>l` | Clear search highlight + redraw |

### AeroSpace

See `home/file/aerospace/aerospace.toml` — `Alt+h/j/k/l` focus, `Alt+1–9` workspaces, `Alt+Shift+…` move windows.

## Claude Code

### Vim mode

Press `Esc` in the input for normal mode; standard Vim motions edit your prompt. Toggle with `/vim`.

### Key commands

| Command | Action |
|---------|--------|
| `/help` | Show all commands |
| `/compact` | Summarize conversation |
| `/clear` | Clear history |
| `/model` | Switch model |
| `/resume` | Resume prior conversation (`wm open -c` resumes in a worktree window) |
| `/cost` | Token usage |

### Skills and MCP

- Skills: `~/.claude/skills/` (deployed from `home/file/agents/skills/`). workmux's
  six skills land there too; they are fetched on `switch` from the release that
  matches the installed binary, not kept in this repo.
- Settings: `~/.claude/settings.json` is a read-only symlink built by
  `programs.claude-code`. The base keys live in `home/file/claude/settings.json`,
  and modules add their own, such as the workmux status hooks in
  `home/programs/workmux/`. Changes made at runtime with `/config` or `/hooks` do
  not persist.
- Global instructions: `~/.claude/CLAUDE.md`
- MCP: merged into `~/.claude.json`, `~/.cursor/mcp.json`, `~/.gemini/settings.json`, `~/.gemini/config/mcp_config.json` (Antigravity), and `~/.codex/config.toml` on `switch` (Azure DevOps, fundguard, Slack). Use **fundguard** for Datadog and Currents; disable the Cursor **azure** and **datadog** marketplace plugins if they reappear.
- Subagents, hooks, output styles: authored once under `home/file/agents/` and rendered by `home/programs/agents/` into `~/.claude/agents/`, `~/.claude/output-styles/` and the `hooks` key of `~/.claude/settings.json`, plus each other agent's native equivalent. Run `/agents` or `/output-style` to see them.

### Multi-agent via workmux

Each agent gets a worktree and a window in the current session. Monitor them from
the dashboard (`Ctrl+b g`) or the status icons on the tabs. Inside Claude,
`/worktree` fans tasks out to new worktrees and `/coordinator` spawns, monitors
and merges them. See [Parallel agents with workmux](#parallel-agents-with-workmux).

## TUI Tools

### lazygit

Launch: `lazygit` or `<leader>lg`. Navigation: `h/j/k/l`, `Enter`, `Space`, `c`.

### yazi

Launch: `y` or `yazi`. Navigation: `h/j/k/l`, `Enter`, `q`, `Space`, `d`, `r`, `p`, `y`.

### btop / lazydocker

Launch: `btop` / `lazydocker` in shell.

## Atuin (Shell History)

| Key | Action |
|-----|--------|
| `Ctrl+r` | Fuzzy search all history |
| `Up arrow` | Search current session |

## Theming

All tools use **Catppuccin Mocha**: Ghostty, Neovim, tmux (via catppuccin home-manager module), Starship, bat, fzf, lsd, workmux.

Flavor lives in three places, because two of them sit outside the catppuccin
home-manager module: `home/shared.nix` (`catppuccin.flavor`, which drives every
Nix-managed tool including Ghostty), `home/programs/neovim/init.lua`
(`flavour` plus the `colorscheme` call), and `home/file/agents/settings.json`
(`workbench.colorTheme`, for Cursor/VS Code). Change all three together.

workmux has no Catppuccin scheme, so `home/programs/workmux/` builds its
dashboard colours and status icons from the catppuccin module's palette
(`catppuccin.flavor` and `catppuccin.accent`). It needs no separate change.

Do **not** set `programs.ghostty.settings.theme` — the catppuccin module already
emits it from `flavor`, and a second definition silently shadows it.

Font: **Fira Code Nerd Font Mono** in Ghostty (`home/darwin.nix`).

The tmux status line sits at the **top** so it never stacks against lualine at the
bottom of a Neovim pane, and its background is transparent to match Neovim's
`transparent_background`. Window tabs use the same rounded pills as the session and
status modules; the number turns mauve on the current window, so the tab carries
no extra current/last icon. Left shows the session, right shows the working
directory and a 24-hour clock.

tmux declares Ghostty's capabilities explicitly (`terminal-features`): truecolor,
undercurl for LSP diagnostics, synchronized output, OSC 8 hyperlinks, OSC 52
clipboard and CSI-u extended keys. `allow-passthrough` is on, so yazi's image
preview works inside tmux.

## Applying Changes

```bash
switch
```

Rebuilds and activates all configs atomically.

## Troubleshooting

### tmux

- **Pane nav:** confirm `Ctrl+b` prefix before `h/j/k/l`.
- **tmux change didn't take effect:** a running tmux server loads its config only at server start. `Ctrl+b r` re-sources it, which covers `set -g` options and keybindings. Changes to `default-terminal` or to the plugin list need a full `tmux kill-server` (this drops running sessions — let agents finish first).
- **Window orphaned:** `wm close <name>` closes it and keeps the worktree; `wm rm <name>` removes both.

### workmux

- **`workmux: not installed — run switch`:** the profile wrapper found no
  Homebrew binary. Run `switch`; Homebrew installs and upgrades `workmux` on every
  run.
- **No `/workmux` or `/worktree` skill:** skills are fetched after the binary
  exists, so the first `switch` that installs workmux may have skipped them. Run
  `switch` again (it needs network access to GitHub).
- **No status icon on the tab:** the icon comes from the catppuccin window text.
  Run `Ctrl+b r` to re-source tmux, then start a new `claude` session so it picks
  up the hooks.
- **Hooks drifted from upstream:** run `workmux setup --hooks` in a terminal. It
  reports "update available" if upstream changed them. Decline the write and
  update `home/programs/workmux/default.nix` instead.
- **No `wm <Tab>` completion:** Homebrew completions load from
  `/opt/homebrew/share/zsh/site-functions`; open a new shell after `switch`.

### ctx

- **`origin is not an Azure DevOps remote`:** links are derived from `origin`; ADO SSH and HTTPS remotes are supported.
- **`branch … carries no work item id`:** name branches `feature/<id>-<slug>` per **worktree-layout-g**, or pin the link with `ctx add`.
- **`no active pull request`:** the PR is not open yet, or `az` is not signed in — run `az login`.

### Neovim ↔ Claude Code

`claudecode.nvim` starts a WebSocket server when nvim opens and writes a
lock file to `~/.claude/ide/`. Claude does not attach on its own: run
`/ide` and pick Neovim. Claude's working directory must be inside nvim's.
After restarting nvim, run `/ide` again.

### Neovim LSP

Language servers must be in `$PATH`. TypeScript: `volta install typescript-language-server`. Nix: `nil`. Bash: `bash-language-server`.

### Crossing nvim → tmux pane

Use `Ctrl+b h/j/k/l` (bound in `home/shared.nix`) or `Ctrl+b` plus an arrow key. No bridge plugin — `vim-tmux-navigator` stays deliberately unadopted, because binding bare `Ctrl+h/j/k/l` would take those keys away from the focused app. Revisit only if prefix discipline proves too slow in daily use.

### Theme inconsistencies

Run `switch` to re-apply Catppuccin across all supported programs.
