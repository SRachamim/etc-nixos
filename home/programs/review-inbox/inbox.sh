# review-inbox: one review conversation per PR, fed by review requests and
# by "fixes addressed" follow-ups.
#
# Sources (REVIEW_INBOX_SOURCES, "name=command" lines) print
#   <prId> TAB <prUrl> TAB <slackLink> TAB <kind> TAB <eventKey>
# where kind is `review` (a new request) or `fixes` (the author addressed
# an earlier review) and eventKey identifies the event across polls.
#
# Each PR gets a tmux window `review-<id>` in REVIEW_INBOX_SESSION running
# a Claude session named `review-<id>` with a session ID kept in prs.tsv.
# A fixes event goes to the same conversation: typed into the open window,
# or resumed in a new window when it was closed. At most
# REVIEW_INBOX_MAX_OPEN windows are open; the rest wait for a later poll.
# Every prompt is /prepare-review-g; workmux dashboard lists the windows.
# Windows of merged or abandoned PRs are closed at the start of each poll.

state_dir=${XDG_STATE_HOME:-$HOME/.local/state}/review-inbox
prs=$state_dir/prs.tsv       # prId TAB sessionId TAB source TAB epoch TAB slackLink-or-url
events=$state_dir/events.tsv # prId TAB eventKey TAB epoch TAB action (new/send/resume/mark)
polls=$state_dir/polls.tsv   # start TAB end TAB trigger TAB opened TAB followedUp TAB result
lock=$state_dir/polling      # PID of the running poll
queue=$state_dir/queue.tsv   # prId TAB prompt argument TAB source: waiting for a free window (last poll)
addressed=$state_dir/addressed.tsv # prId TAB slack link TAB source TAB epoch TAB reviewer: handled by someone else
session=$REVIEW_INBOX_SESSION
export REVIEW_INBOX_STATE_DIR=$state_dir

usage() {
  cat <<USAGE
Usage: review-inbox <command>

  poll [--dry-run]  Open or feed review conversations (--dry-run: list the actions)
  list              Show the PRs with a review conversation
  open <prId>       Focus the PR's window, resuming its conversation if it was closed
  history           Browse the review history (TUI)
USAGE
}

log() { printf '%s review-inbox: %s\n' "$(date '+%F %T')" "$*" >&2; }

# All sources' lines with the source name appended. A failing source is
# logged and skipped so the others still feed the inbox.
collect() {
  local name cmd
  while IFS='=' read -r name cmd; do
    [ -n "$name" ] || continue
    if ! "$cmd" | awk -v src="$name" -F'\t' -v OFS='\t' '
        NF >= 2 { print $1, $2, $3, ($4 == "" ? "review" : $4), ($5 == "" ? src : $5), src }'; then
      log "source $name failed"
    fi
  done <<<"$REVIEW_INBOX_SOURCES"
}

# Turn source lines into actions, oldest PR first (no empty fields: bash
# `read` with a tab IFS merges consecutive tabs):
#   <action> TAB <prId> TAB <arg> TAB <eventKey> TAB <source> TAB <sessionId>
# action: `new` (open a review), `send` / `resume` (feed a fixes event to
# the PR's conversation). Fixes for a PR without a conversation become a
# new review; review-pr-g reads the user's earlier ADO threads anyway.
# One action per PR per poll; its other unhandled fixes events become
# `mark` (recorded as handled, so a round isn't followed up twice).
plan() {
  local windows
  windows=$(tmux list-windows -t "=$session" -F '#W' 2>/dev/null || true)
  collect |
    sort -t$'\t' -k1,1n -k4,4r -k3,3r |
    WINDOWS=$windows awk -F'\t' -v OFS='\t' -v prs="$prs" -v events="$events" '
      BEGIN {
        while ((getline line < prs) > 0) { split(line, f, "\t"); sid[f[1]] = f[2] }
        while ((getline line < events) > 0) { split(line, f, "\t"); done[f[1] SUBSEP f[2]] }
        n = split(ENVIRON["WINDOWS"], w, "\n"); for (i = 1; i <= n; i++) open[w[i]]
      }
      ($1 in acted) {
        if ($4 == "fixes" && !(($1 SUBSEP $5) in done)) print "mark", $1, "-", $5, $6, "-"
        next
      }
      $4 == "fixes" && (($1 SUBSEP $5) in done) { next }
      $4 == "review" && ($1 in sid) { next }
      $4 == "addressed" { if (!($1 in sid)) print "addressed", $1, ($3 != "" ? $3 : $2), $5, $6, "-"; acted[$1]; next }
      {
        arg = ($3 != "" ? $3 : $2)
        if (!($1 in sid)) action = "new"
        else if (("review-" $1) in open) action = "send"
        else action = "resume"
        print action, $1, arg, $5, $6, ($1 in sid ? sid[$1] : "-")
        acted[$1]
      }'
}

uuid() {
  local h
  h=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
  printf '%s-%s-4%s-%x%s-%s\n' "${h:0:8}" "${h:8:4}" "${h:13:3}" \
    $(((16#${h:16:1} & 3) | 8)) "${h:17:3}" "${h:20:12}"
}

open_windows() {
  tmux list-windows -t "=$session" -F '#W' 2>/dev/null | grep -c '^review-' || true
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
    -c "$REVIEW_INBOX_REPO" "$(keep_on_failure "$2")"
}

window_id() {
  tmux list-windows -t "=$session" -F '#{window_id} #W' | awk -v n="review-$1" '$2 == n { print $1; exit }'
}

# Every real poll leaves one polls.tsv row, even when it fails midway; the
# history TUI reads it for the poller's status. result: ok, skipped (no
# tmux server) or exit-<code>.
poll_start=0 poll_trigger=manual poll_opened=0 poll_followed=0 poll_result=
record_poll() {
  local code=$1
  rm -f "$lock"
  [ -n "$poll_result" ] || poll_result=$([ "$code" = 0 ] && echo ok || echo "exit-$code")
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$poll_start" "$(date +%s)" "$poll_trigger" \
    "$poll_opened" "$poll_followed" "$poll_result" >>"$polls"
}

poll() {
  local dry_run=${1:-}
  mkdir -p "$state_dir"
  touch "$prs" "$events" "$addressed"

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

  local slots=$((REVIEW_INBOX_MAX_OPEN - $(open_windows)))
  : >"$queue.tmp"
  local action id arg key src sid name prompt now
  while IFS=$'\t' read -r action id arg key src sid; do
    name=review-$id
    prompt="/prepare-review-g $arg"
    now=$(date +%s)
    case $action in
      mark) ;;
      addressed)
        if ! awk -F'\t' -v id="$id" '$1 == id { found = 1 } END { exit !found }' "$addressed"; then
          printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$arg" "$src" "$now" "$key" >>"$addressed"
          log "skip $id: addressed by $key"
        fi
        continue
        ;;
      send)
        tmux send-keys -t "$(window_id "$id")" -l "$prompt"
        tmux send-keys -t "$(window_id "$id")" Enter
        poll_followed=$((poll_followed + 1))
        ;;
      resume | new)
        if [ "$slots" -le 0 ]; then
          printf '%s\t%s\t%s\n' "$id" "$arg" "$src" >>"$queue.tmp"
          continue
        fi
        if [ "$action" = new ]; then
          sid=$(uuid)
          printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$sid" "$src" "$now" "$arg" >>"$prs"
          spawn_window "$name" "claude --session-id $sid --name $name '$prompt'"
          poll_opened=$((poll_opened + 1))
        else
          spawn_window "$name" "claude --resume $sid '$prompt'"
          poll_followed=$((poll_followed + 1))
        fi
        slots=$((slots - 1))
        ;;
    esac
    printf '%s\t%s\t%s\t%s\n' "$id" "$key" "$now" "$action" >>"$events"
    [ "$action" = mark ] || log "$action $name from $src ($key)"
  done < <(plan)
  mv "$queue.tmp" "$queue"
}

# Focus the PR's window from the current tmux client; reopen the
# conversation with claude --resume when its window was closed.
open_pr() {
  local id=$1 sid wid
  sid=$(awk -F'\t' -v id="$id" '$1 == id { print $2; exit }' "$prs" 2>/dev/null)
  if [ -z "$sid" ]; then
    echo "review-inbox: no review conversation for PR $id" >&2
    return 1
  fi
  tmux has-session -t "=$session" 2>/dev/null ||
    tmux new-session -d -s "$session" -n inbox -c "$REVIEW_INBOX_REPO"
  wid=$(window_id "$id")
  if [ -z "$wid" ]; then
    spawn_window "review-$id" "claude --resume $sid"
    wid=$(window_id "$id")
  fi
  tmux switch-client -t "$wid"
}

# Close the windows of PRs that were merged or abandoned. Their
# conversations stay on disk: `review-inbox open <id>` resumes one.
close_finished() {
  local name id wid status
  set +u
  source ~/.secrets 2>/dev/null || true
  set -u
  [ -n "${ADO_PAT:-}" ] || return 0
  tmux list-windows -t "=$session" -F '#W' 2>/dev/null | grep '^review-' |
    while read -r name; do
      id=${name#review-}
      status=$(curl -fsS -H "Authorization: Basic $(printf ':%s' "$ADO_PAT" | base64 -w 0)" \
        "https://dev.azure.com/$REVIEW_INBOX_ADO_ORG/_apis/git/pullrequests/$id?api-version=7.1" |
        jq -r .status) || continue
      case $status in
        completed | abandoned)
          wid=$(window_id "$id")
          [ -z "$wid" ] || tmux kill-window -t "$wid"
          log "closed $name: PR $status"
          ;;
      esac
    done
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
  history) shift; exec review-inbox-history "$@" ;;
  *) usage; exit 2 ;;
esac
