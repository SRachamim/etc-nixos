# review-inbox: one review conversation per PR, fed by review requests and
# by "fixes addressed" follow-ups.
#
# Sources (REVIEW_INBOX_SOURCES, "name=command" lines) print
#   <prId> TAB <prUrl> TAB <slackLink> TAB <kind> TAB <eventKey>
# where kind is `review` (a new request) or `fixes` (the author addressed
# an earlier review) and eventKey identifies the event across polls.
#
# Each PR gets one Claude conversation, its session ID kept in prs.tsv.
# Before opening one, the poll looks for a conversation that already
# reviews the PR (named `review-<id>`, or one that ran a review command
# on it), such as one the user started, and adopts it instead. Otherwise
# it opens a tmux window `review-<id>` in REVIEW_INBOX_SESSION running a
# session of that name. A fixes event goes to the same conversation:
# typed into its pane when it runs idle anywhere, deferred while it's busy,
# or resumed in a new window when no process runs it. At most
# REVIEW_INBOX_MAX_OPEN conversations are reviewing at once; the rest wait,
# and a review that finishes polls again (the `stopped` Claude Code hook).
# Every prompt is /prepare-review-g; workmux dashboard lists the windows.
# `add <Slack link>` feeds the PRs one message links to straight in
# (source `slack-link`), past the reviewing limit and the Slack sources'
# filters, and polls at once.
# Windows of PRs that need nothing more from the user (merged, abandoned,
# or handled by someone in skipReviewedBy before the user got involved)
# are closed at the start of each poll.

state_dir=${XDG_STATE_HOME:-$HOME/.local/state}/review-inbox
prs=$state_dir/prs.tsv       # prId TAB sessionId TAB source TAB epoch TAB slackLink-or-url
events=$state_dir/events.tsv # prId TAB eventKey TAB epoch TAB action (new/adopt/send/resume/mark)
polls=$state_dir/polls.tsv   # start TAB end TAB trigger TAB opened TAB followedUp TAB result
lock=$state_dir/polling      # PID of the running poll
queue=$state_dir/queue.tsv   # prId TAB prompt argument TAB source: waiting for a free window (last poll)
addressed=$state_dir/addressed.tsv # prId TAB slack link TAB source TAB epoch TAB reviewer: handled by someone else
ignored=$state_dir/ignored.tsv     # prId TAB epoch: PRs the user chose to ignore
pinned=$state_dir/pinned.tsv       # prId TAB epoch: PRs the user added; never pruned automatically
manual=$state_dir/manual.tsv       # source lines from `add`, until a poll acts on them
session=$REVIEW_INBOX_SESSION
export REVIEW_INBOX_STATE_DIR=$state_dir

usage() {
  cat <<USAGE
Usage: review-inbox <command>

  poll [--dry-run]  Open or feed review conversations (--dry-run: list the actions)
  list              Show the PRs with a review conversation
  open <prId>       Focus the PR's window, resuming its conversation if it was closed
  ignore <prId>     Stop handling the PR: close its window, hide it, skip its events
  unignore <prId>   Handle the PR again from the next poll
  add <slackLink>   Review the PRs a Slack message links to now
  prune <prId> <reason>  Close a finished PR's windows ("handled by <name>" also ignores it)
  history           Browse the review history (TUI)
  stopped           Claude Code Stop hook: poll when a review ends and PRs wait
USAGE
}

log() { printf '%s review-inbox: %s\n' "$(date '+%F %T')" "$*" >&2; }

# All sources' lines with the source name appended. A failing source is
# logged and skipped so the others still feed the inbox. Each source
# looks back from its last successful poll (REVIEW_INBOX_SINCE, minus 10
# minutes for Slack's indexing lag); a poll that ends well records its
# start for the sources that succeeded (sources/<name>.last).
collect() {
  local name cmd last
  while IFS='=' read -r name cmd; do
    [ -n "$name" ] || continue
    last=$state_dir/sources/$name
    if REVIEW_INBOX_SINCE=$([ ! -s "$last.last" ] || echo $(($(cat "$last.last") - 600))) \
      "$cmd" | awk -v src="$name" -F'\t' -v OFS='\t' '
        NF >= 2 { print $1, $2, $3, ($4 == "" ? "review" : $4), ($5 == "" ? src : $5), src }'; then
      [ "$poll_start" = 0 ] || { mkdir -p "${last%/*}"; echo "$poll_start" >"$last.pending"; }
    else
      log "source $name failed"
    fi
  done <<<"$REVIEW_INBOX_SOURCES"
  if [ -s "$manual" ]; then
    awk -F'\t' -v OFS='\t' '{ print $1, $2, $3, $4, $5, "slack-link" }' "$manual"
  fi
}

# Turn source lines into actions, oldest PR first (no empty fields: bash
# `read` with a tab IFS merges consecutive tabs):
#   <action> TAB <prId> TAB <arg> TAB <eventKey> TAB <source> TAB <sessionId>
# action: `new` (open or adopt a review), `follow` (feed a fixes event to
# the PR's conversation). Fixes for a PR without a conversation become a
# new review; review-pr-g reads the user's earlier ADO threads anyway.
# One action per PR per poll; its other unhandled fixes events become
# `mark` (recorded as handled, so a round isn't followed up twice).
plan() {
  collect |
    sort -t$'\t' -k1,1n -k4,4r -k3,3r |
    awk -F'\t' -v OFS='\t' -v prs="$prs" -v events="$events" -v ignored="$ignored" '
      BEGIN {
        while ((getline line < ignored) > 0) { split(line, f, "\t"); skip[f[1]] }
        while ((getline line < prs) > 0) { split(line, f, "\t"); sid[f[1]] = f[2] }
        while ((getline line < events) > 0) { split(line, f, "\t"); done[f[1] SUBSEP f[2]] }
      }
      ($1 in skip) { next }
      ($1 in acted) {
        if ($4 == "fixes" && !(($1 SUBSEP $5) in done)) print "mark", $1, "-", $5, $6, "-"
        next
      }
      $4 == "fixes" && (($1 SUBSEP $5) in done) { next }
      $4 == "review" && ($1 in sid) { next }
      $4 == "addressed" { if (!($1 in sid)) print "addressed", $1, ($3 != "" ? $3 : $2), $5, $6, "-"; acted[$1]; next }
      {
        arg = ($3 != "" ? $3 : $2)
        # renew: a re-review of an untracked PR, whose conversation may
        # exist already (one the user started).
        print ($1 in sid ? "follow" : ($4 == "fixes" ? "renew" : "new")), $1, arg, $5, $6, ($1 in sid ? sid[$1] : "-")
        acted[$1]
      }'
}

uuid() {
  local h
  h=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
  printf '%s-%s-4%s-%x%s-%s\n' "${h:0:8}" "${h:8:4}" "${h:13:3}" \
    $(((16#${h:16:1} & 3) | 8)) "${h:17:3}" "${h:20:12}"
}

# A window whose claude fails stays open with the exit status, instead of
# vanishing before anyone sees why.
keep_on_failure() {
  # shellcheck disable=SC2016 # expands in the window's shell, not here
  printf '%s || { s=$?; printf "\\nclaude exited with status %%s. Press Enter to close.\\n" "$s"; read -r _; }' "$1"
}

# tmux gives a new pane the PATH of the client that asked for it, ignoring
# `new-window -e PATH=`, so run that client with the user's PATH rather
# than this script's (launchd's lacks ~/.local/bin, where claude lives).
spawn_window() {
  local tmux_bin
  tmux_bin=$(command -v tmux)
  PATH=$REVIEW_INBOX_WINDOW_PATH "$tmux_bin" new-window -d -t "=$session:" -n "$1" \
    -c "${3:-$REVIEW_INBOX_REPO}" "$(keep_on_failure "$2")"
}

window_id() {
  tmux list-windows -t "=$session" -F '#{window_id} #W' | awk -v n="review-$1" '$2 == n { print $1; exit }'
}

# Close every review-<prId> window: a restore or a resume can leave more
# than one.
close_windows() {
  local wid
  for wid in $(tmux list-windows -t "=$session" -F '#{window_id} #W' 2>/dev/null |
    awk -v n="review-$1" '$2 == n { print $1 }'); do
    tmux kill-window -t "$wid"
  done
}

# Every real poll leaves one polls.tsv row, even when it fails midway; the
# history TUI reads it for the poller's status. result: ok, skipped (no
# tmux server) or exit-<code>.
poll_start=0 poll_trigger=${REVIEW_INBOX_TRIGGER:-manual} poll_opened=0 poll_followed=0 poll_result=
record_poll() {
  local code=$1
  rm -f "$lock"
  [ -n "$poll_result" ] || poll_result=$([ "$code" = 0 ] && echo ok || echo "exit-$code")
  local f
  for f in "$state_dir"/sources/*.pending; do
    [ -e "$f" ] || continue
    if [ "$code" = 0 ]; then mv "$f" "${f%.pending}.last"; else rm -f "$f"; fi
  done
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$poll_start" "$(date +%s)" "$poll_trigger" \
    "$poll_opened" "$poll_followed" "$poll_result" >>"$polls"
  [ "$poll_result" = skipped ] || refresh_rows
}

# Rebuild the history TUI's rows in the background, so it opens on
# current statuses rather than those of its last refresh (which only runs
# while it is open). review-inbox-history comes from the user's PATH: the
# history package depends on this one, so it can't be pinned here.
refresh_rows() {
  command -v review-inbox-history >/dev/null || return 0
  (review-inbox-history rows >/dev/null 2>&1 &) </dev/null >/dev/null 2>&1
}

poll() {
  local dry_run=${1:-}
  mkdir -p "$state_dir"
  touch "$prs" "$events" "$addressed" "$ignored"

  if [ "$dry_run" = --dry-run ]; then
    plan
    return
  fi

  # A scheduled and a manual poll at once would open the same PRs twice.
  if [ -s "$lock" ] && kill -0 "$(cat "$lock")" 2>/dev/null; then
    log "another poll is running (PID $(cat "$lock")); skipping"
    return
  fi
  echo $$ >"$lock"

  poll_start=$(date +%s)
  [ "${XPC_SERVICE_NAME:-}" != "$REVIEW_INBOX_LABEL" ] || poll_trigger=launchd
  trap 'record_poll $?' EXIT

  if ! tmux info >/dev/null 2>&1; then
    log "no tmux server running; skipping poll"
    poll_result=skipped
    return
  fi
  tmux has-session -t "=$session" 2>/dev/null ||
    tmux new-session -d -s "$session" -n inbox -c "$REVIEW_INBOX_REPO"
  close_finished

  # Reviews running at once, not windows: one waiting for your triage
  # doesn't hold a slot.
  local slots=$((REVIEW_INBOX_MAX_OPEN - $(reviewing_count "$prs")))
  : >"$queue.tmp"
  local action id arg key src sid name prompt now live pane status
  while IFS=$'\t' read -r action id arg key src sid; do
    name=review-$id
    prompt="/prepare-review-g $arg"
    now=$(date +%s)
    # A re-review of a conversation started elsewhere: track it, then
    # follow up in it, since adopting alone would drop the request.
    if [ "$action" = renew ]; then
      action=new
      sid=$(find_conversation "$id" "$arg")
      if [ -n "$sid" ]; then
        printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$sid" "$src" "$now" "$arg" >>"$prs"
        log "adopt $name from $src to re-review it"
        action=follow
      fi
    fi
    case $action in
      mark) ;;
      addressed)
        if ! awk -F'\t' -v id="$id" '$1 == id { found = 1 } END { exit !found }' "$addressed"; then
          printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$arg" "$src" "$now" "$key" >>"$addressed"
          log "skip $id: addressed by $key"
        fi
        continue
        ;;
      new)
        # Started elsewhere (e.g. by the user): track it, don't duplicate it.
        sid=$(find_conversation "$id" "$arg")
        if [ -n "$sid" ]; then
          action=adopt
          printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$sid" "$src" "$now" "$arg" >>"$prs"
        elif [ "$slots" -le 0 ] && [ "$src" != slack-link ]; then
          printf '%s\t%s\t%s\n' "$id" "$arg" "$src" >>"$queue.tmp"
          continue
        else
          sid=$(uuid)
          printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$sid" "$src" "$now" "$arg" >>"$prs"
          spawn_window "$name" "claude --session-id $sid --name $name '$prompt'"
          poll_opened=$((poll_opened + 1))
          slots=$((slots - 1))
        fi
        ;;
      follow)
        # Never a second process on a running session: type into its pane,
        # and only when it's idle, so nothing lands mid-turn or mid-typing.
        live=$(live_pane "$sid")
        if [ -n "$live" ]; then
          IFS=$'\t' read -r pane status <<<"$live"
          if [ "$status" != idle ] || [ "$pane" = - ]; then
            log "defer $name: its conversation is $status"
            continue
          fi
          action=send
          tmux send-keys -t "$pane" -l "$prompt"
          tmux send-keys -t "$pane" Enter
        elif [ "$slots" -le 0 ] && [ "$src" != slack-link ]; then
          printf '%s\t%s\t%s\n' "$id" "$arg" "$src" >>"$queue.tmp"
          continue
        else
          action=resume
          spawn_window "$name" "claude --resume $sid '$prompt'" "$(session_cwd "$sid")"
          slots=$((slots - 1))
        fi
        poll_followed=$((poll_followed + 1))
        ;;
    esac
    printf '%s\t%s\t%s\t%s\n' "$id" "$key" "$now" "$action" >>"$events"
    [ "$action" = mark ] || log "$action $name from $src ($key)"
  done < <(plan)
  mv "$queue.tmp" "$queue"
  # Added links stay until acted on: a follow-up waits while its
  # conversation is busy.
  if [ -s "$manual" ]; then
    awk -F'\t' 'FILENAME == ARGV[1] { done[$1 SUBSEP $2]; next }
      FILENAME == ARGV[2] { tracked[$1]; next }
      !(($1 SUBSEP $5) in done) && !($4 == "review" && ($1 in tracked))' \
      "$events" "$prs" "$manual" >"$manual.tmp" && mv "$manual.tmp" "$manual"
  fi
}

# Text of the Slack message <ts> in <channel>, in thread <thread> (its own
# ts when not a reply).
slack_text() {
  local api=conversations.history args=()
  [ "$3" = "$2" ] || { api=conversations.replies; args=(--data-urlencode "ts=$3" --data-urlencode "oldest=$2"); }
  curl -fsS --max-time 30 -H "Authorization: Bearer ${SLACK_MCP_XOXP_TOKEN:?SLACK_MCP_XOXP_TOKEN is not set (expected in ~/.secrets)}" \
    -G "https://slack.com/api/$api" --data-urlencode "channel=$1" "${args[@]}" \
    --data-urlencode "latest=$2" --data-urlencode inclusive=true --data-urlencode limit=1 |
    jq -er --arg ts "$2" 'if .ok then [.messages[]? | select(.ts == $ts) | .text] | first else error(.error) end'
}

# Review the PRs a Slack message links to, now: a new review for a PR
# without a conversation, a follow-up (re-review) for one with. It skips
# the Slack sources' filters (the user asked for it) and the reviewing
# limit, unignores the PR, pins it (pinned.tsv: no automatic pruning,
# such as "handled by" someone else, until you ignore it or it merges),
# and polls only the added links.
add_link() {
  local link=$1 channel ts thread text id url kind n=0
  if [[ ! $link =~ /archives/([A-Z0-9]+)/p([0-9]{10})([0-9]{6}) ]]; then
    echo "review-inbox: not a Slack message link: $link" >&2
    return 2
  fi
  channel=${BASH_REMATCH[1]}
  ts=${BASH_REMATCH[2]}.${BASH_REMATCH[3]}
  thread=$ts
  [[ ! $link =~ thread_ts=([0-9.]+) ]] || thread=${BASH_REMATCH[1]}
  if [ -z "${SLACK_MCP_XOXP_TOKEN:-}" ] && [ -r "$HOME/.secrets" ]; then
    set +u
    # shellcheck source=/dev/null
    source "$HOME/.secrets"
    set -u
  fi
  # A thread reply ("fixed, please review again") often links no PR: its
  # thread's first message does.
  text=$(slack_text "$channel" "$ts" "$thread") || {
    echo "review-inbox: can't read the Slack message $link" >&2
    return 1
  }
  if ! grep -q 'pullrequest/[0-9]' <<<"$text" && [ "$thread" != "$ts" ]; then
    text+=$'\n'$(slack_text "$channel" "$thread" "$thread") || true
  fi
  mkdir -p "$state_dir"
  touch "$prs" "$manual"
  while read -r id url; do
    [ -n "$id" ] || continue
    kind=review
    ! awk -F'\t' -v id="$id" '$1 == id { found = 1 } END { exit !found }' "$prs" || kind=fixes
    # Its own event key, so adding a link already acted on (say, a
    # re-review adopted without a follow-up) acts again.
    awk -F'\t' -v id="$id" -v l="$link" '$1 == id && $3 == l { found = 1 } END { exit !found }' "$manual" ||
      printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$url" "$link" "$kind" "$link#added-$(date +%s)" >>"$manual"
    unignore_pr "$id" >/dev/null 2>&1
    awk -F'\t' -v id="$id" '$1 == id { found = 1 } END { exit !found }' "$pinned" 2>/dev/null ||
      printf '%s\t%s\n' "$id" "$(date +%s)" >>"$pinned"
    log "added $id ($kind) from $link"
    n=$((n + 1))
  done < <(grep -oE 'https://dev\.azure\.com/[^|>]+/pullrequest/[0-9]+' <<<"$text" |
    sed -E 's|.*/pullrequest/([0-9]+)$|\1 &|' | sort -u -k1,1)
  if [ "$n" = 0 ]; then
    echo "review-inbox: the message links no pull request: $link" >&2
    return 1
  fi
  # A running poll would make this one skip; wait for it (it may act on
  # the link itself).
  local tries=0
  while [ -s "$lock" ] && kill -0 "$(cat "$lock")" 2>/dev/null && [ "$tries" -lt 120 ]; do
    sleep 1
    tries=$((tries + 1))
  done
  # Globals, not a prefix assignment: record_poll runs from the EXIT trap,
  # after poll returns.
  REVIEW_INBOX_SOURCES="" poll_trigger=add
  poll
}

# Focus the pane running the PR's conversation, wherever it is; reopen it
# with claude --resume in a new window when no process runs it.
open_pr() {
  local id=$1 sid pane
  sid=$(awk -F'\t' -v id="$id" '$1 == id { print $2; exit }' "$prs" 2>/dev/null)
  if [ -z "$sid" ]; then
    echo "review-inbox: no review conversation for PR $id" >&2
    return 1
  fi
  pane=$(live_pane "$sid" | cut -f1)
  if [ -z "$pane" ] || [ "$pane" = - ]; then
    tmux has-session -t "=$session" 2>/dev/null ||
      tmux new-session -d -s "$session" -n inbox -c "$REVIEW_INBOX_REPO"
    spawn_window "review-$id" "claude --resume $sid" "$(session_cwd "$sid")"
    pane=$(window_id "$id")
  fi
  tmux switch-client -t "$pane"
}

# Prune PR <id>, which needs nothing more from the user for <reason>:
# "handled by <name>" (see handled_by_other) ignores it, so a later
# request or a vote reset doesn't bring it back; "PR completed" / "PR
# abandoned" just goes. Either way its windows close; the conversation
# stays on disk (`review-inbox open <id>` resumes it). Quiet when there
# is nothing to do: the history TUI calls it on every refresh.
prune_pr() {
  local id=$1 reason=$2 pin closed
  mkdir -p "$state_dir"
  touch "$ignored" "$pinned"
  # A PR the user added (add) stays, whoever handles it; it goes only if
  # it was merged or abandoned after it was added.
  pin=$(awk -F'\t' -v id="$id" '$1 == id { e = $2 } END { print e }' "$pinned")
  if [ -n "$pin" ]; then
    [[ $reason == "PR "* ]] || return 0
    closed=$(ado "https://dev.azure.com/$REVIEW_INBOX_ADO_ORG/_apis/git/pullrequests/$id?api-version=7.1" |
      jq -r '.closedDate // "" | sub("\\.[0-9]+"; "") | if . == "" then 0 else fromdateiso8601 end') || return 0
    [ "$closed" -gt "$pin" ] || return 0
  fi
  if [[ $reason == "handled by "* ]] &&
    ! awk -F'\t' -v id="$id" '$1 == id { found = 1 } END { exit !found }' "$ignored"; then
    printf '%s\t%s\n' "$id" "$(date +%s)" >>"$ignored"
    log "ignored $id: $reason"
  fi
  if [ -n "$(window_id "$id" 2>/dev/null)" ]; then
    close_windows "$id"
    log "closed review-$id: $reason"
  fi
}

# Prune the PRs with a review window that need nothing more from the
# user: ignored, merged, abandoned, or handled by someone in
# skipReviewedBy while the user isn't involved.
close_finished() {
  local name id pr status reason
  touch "$ignored"
  tmux list-windows -t "=$session" -F '#W' 2>/dev/null | grep '^review-' | sort -u |
    while read -r name; do
      id=${name#review-}
      if awk -F'\t' -v id="$id" '$1 == id { found = 1 } END { exit !found }' "$ignored"; then
        prune_pr "$id" ignored
        continue
      fi
      pr=$(ado "https://dev.azure.com/$REVIEW_INBOX_ADO_ORG/_apis/git/pullrequests/$id?api-version=7.1") || continue
      status=$(jq -r .status <<<"$pr")
      case $status in
        completed | abandoned) reason="PR $status" ;;
        *)
          reason=$(handled_by_other <<<"$pr")
          [ -n "$reason" ] || continue
          reason="handled by $reason"
          ;;
      esac
      prune_pr "$id" "$reason"
    done || true
}

# Claude Code Stop hook (session JSON on stdin), run after every turn of
# every session: when a review conversation just finished a review step
# and PRs wait in the queue, poll so the next review starts now rather
# than at the next scheduled poll. The delay lets the session register as
# idle first, so it doesn't count as still reviewing.
stopped() {
  local sid
  sid=$(jq -r '.session_id // empty' 2>/dev/null || true)
  [ -n "$sid" ] || return 0
  awk -F'\t' -v s="$sid" '$2 == s { found = 1 } END { exit !found }' "$prs" 2>/dev/null || return 0
  # Any turn of a PR conversation can change its status (triaged, drafted,
  # submitted).
  refresh_rows
  [ -s "$queue" ] || return 0
  is_reviewing_command "$(last_command "$sid" | cut -f1)" || return 0
  log "review $sid finished; polling for the next queued PR"
  (sleep 10; REVIEW_INBOX_TRIGGER=review-done exec "$0" poll) </dev/null >>"$HOME/Library/Logs/review-inbox.log" 2>&1 &
}

# Ignore a PR (e.g. someone else already reviewed it): close its review
# window, drop it from the queue and record it, so the history TUI hides
# it and polls skip its requests and follow-ups. The conversation stays on
# disk; `unignore` undoes it.
ignore_pr() {
  local id=$1
  mkdir -p "$state_dir"
  touch "$ignored"
  awk -F'\t' -v id="$id" '$1 == id { found = 1 } END { exit !found }' "$ignored" ||
    printf '%s\t%s\n' "$id" "$(date +%s)" >>"$ignored"
  if [ -f "$queue" ]; then
    # Not $queue.tmp: a running poll writes that one.
    awk -F'\t' -v id="$id" '$1 != id' "$queue" >"$queue.ignore" && mv "$queue.ignore" "$queue"
  fi
  # Ignoring wins over adding.
  if [ -f "$pinned" ]; then
    awk -F'\t' -v id="$id" '$1 != id' "$pinned" >"$pinned.tmp" && mv "$pinned.tmp" "$pinned"
  fi
  close_windows "$id"
  log "ignored $id"
}

unignore_pr() {
  [ -f "$ignored" ] || return 0
  awk -F'\t' -v id="$1" '$1 != id' "$ignored" >"$ignored.tmp" && mv "$ignored.tmp" "$ignored"
  log "unignored $1"
}

list() {
  [ -s "$prs" ] || return 0
  local id sid src epoch arg
  while IFS=$'\t' read -r id sid src epoch arg; do
    printf '%s\treview-%s\t%s\t%s\t%s\n' "$(date -d "@$epoch" '+%F %R')" "$id" "$src" "$sid" "$arg"
  done <"$prs"
}

case ${1:-} in
  poll) poll "${2:-}" ;;
  list) list ;;
  open) open_pr "${2:?usage: review-inbox open <prId>}" ;;
  ignore) ignore_pr "${2:?usage: review-inbox ignore <prId>}" ;;
  prune) prune_pr "${2:?usage: review-inbox prune <prId> <reason>}" "${3:?usage: review-inbox prune <prId> <reason>}" ;;
  add) add_link "${2:?usage: review-inbox add <slackLink>}" ;;
  unignore) unignore_pr "${2:?usage: review-inbox unignore <prId>}" ;;
  history) shift; exec review-inbox-history "$@" ;;
  stopped) stopped ;;
  *) usage; exit 2 ;;
esac
