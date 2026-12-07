# review-inbox: open one review agent window per new review request.
#
# Sources (REVIEW_INBOX_SOURCES, "name=command" lines) print
# <prId> TAB <prUrl> TAB <slackLink>. The inbox merges them, keeps the
# Slack link when any source has one, drops PRs already opened, and opens
# up to REVIEW_INBOX_MAX_OPEN `pr-<id>` windows in REVIEW_INBOX_SESSION.
# Each window runs /prepare-review-g; workmux dashboard lists them.

state_dir=${XDG_STATE_HOME:-$HOME/.local/state}/review-inbox
seen=$state_dir/seen.tsv # prId TAB source TAB epoch TAB prompt argument
session=$REVIEW_INBOX_SESSION

usage() {
  cat <<USAGE
Usage: review-inbox <command>

  poll [--dry-run]  Open review windows for new requests (--dry-run: list them)
  list              Show the review requests opened so far
USAGE
}

log() { printf '%s review-inbox: %s\n' "$(date '+%F %T')" "$*" >&2; }

# All sources' lines with the source name appended. A failing source is
# logged and skipped so the others still feed the inbox.
collect() {
  local name cmd
  while IFS='=' read -r name cmd; do
    [ -n "$name" ] || continue
    if ! "$cmd" | awk -v src="$name" -F'\t' -v OFS='\t' 'NF >= 2 { print $1, $2, $3, src }'; then
      log "source $name failed"
    fi
  done <<<"$REVIEW_INBOX_SOURCES"
}

# One line per PR, newest first, preferring a line with a Slack link,
# without PRs already in the seen file.
candidates() {
  collect |
    sort -t$'\t' -k1,1n -k3,3r |
    awk -F'\t' '!dup[$1]++' |
    awk -F'\t' -v seen="$seen" '
      BEGIN { while ((getline line < seen) > 0) { split(line, f, "\t"); opened[f[1]] } }
      !($1 in opened)' |
    sort -t$'\t' -k1,1nr
}

open_windows() {
  tmux list-windows -t "=$session" -F '#W' 2>/dev/null | grep -c '^pr-' || true
}

poll() {
  local dry_run=${1:-}
  mkdir -p "$state_dir"
  touch "$seen"

  if [ "$dry_run" = --dry-run ]; then
    candidates
    return
  fi

  if ! tmux info >/dev/null 2>&1; then
    log "no tmux server running; skipping poll"
    return
  fi
  tmux has-session -t "=$session" 2>/dev/null ||
    tmux new-session -d -s "$session" -n inbox -c "$REVIEW_INBOX_REPO"

  local slots=$((REVIEW_INBOX_MAX_OPEN - $(open_windows)))
  local id url slack src arg
  while IFS=$'\t' read -r id url slack src; do
    [ "$slots" -gt 0 ] || break
    arg=${slack:-$url}
    tmux new-window -d -t "=$session:" -n "pr-$id" -c "$REVIEW_INBOX_REPO" \
      "exec claude '/prepare-review-g $arg'"
    printf '%s\t%s\t%s\t%s\n' "$id" "$src" "$(date +%s)" "$arg" >>"$seen"
    log "opened pr-$id from $src"
    slots=$((slots - 1))
  done < <(candidates)
}

list() {
  [ -s "$seen" ] || return 0
  local id src epoch arg
  while IFS=$'\t' read -r id src epoch arg; do
    printf '%s\t%s\t%s\t%s\n' "$(date -d "@$epoch" '+%F %R')" "$id" "$src" "$arg"
  done <"$seen"
}

case ${1:-} in
  poll) poll "${2:-}" ;;
  list) list ;;
  *) usage; exit 2 ;;
esac
