# review-inbox history: an fzf TUI over the PRs review-inbox reviewed.
#
#   review-inbox-history            the TUI (tmux: prefix v)
#   review-inbox-history rows       one line per PR (cached for the next start)
#   review-inbox-history header     the poller's status line
#   review-inbox-history preview <prId>
#   review-inbox-history focus <prId> <prUrl>
#
# Rows are the PRs review-inbox opened from a Slack request or follow-up
# (prs.tsv), newest first; ADO supplies their details. Row fields (tab-separated): prId, PR URL, work item URLs (space-separated),
# Slack link or "-", then the visible columns.

state_dir=${XDG_STATE_HOME:-$HOME/.local/state}/review-inbox
prs=$state_dir/prs.tsv
events=$state_dir/events.tsv
polls=$state_dir/polls.tsv
cache=$state_dir/history.tsv
self=$0
org=$REVIEW_INBOX_ADO_ORG
project=$REVIEW_INBOX_ADO_PROJECT

ado() {
  set +u
  source ~/.secrets 2>/dev/null || true
  set -u
  curl -fsS -H "Authorization: Basic $(printf ':%s' "${ADO_PAT:?ADO_PAT is not set (expected in ~/.secrets)}" | base64 -w 0)" "$1"
}

ado_me() {
  local file=$state_dir/ado-me
  [ -s "$file" ] || ado "https://dev.azure.com/$org/_apis/connectionData" | jq -r .authenticatedUser.id >"$file"
  cat "$file"
}

ago() {
  local s=$1
  if [ "$s" -lt 60 ]; then echo "${s}s"
  elif [ "$s" -lt 3600 ]; then echo "$((s / 60))m"
  else echo "$((s / 3600))h$(printf '%02d' $((s % 3600 / 60)))m"; fi
}

# ● polling every 10m · up since 16:41 (2h04m) · last 18:41 ✓ opened 1 · next in 6m · 3/3 windows
header() {
  local now loaded state="" interval=$REVIEW_INBOX_INTERVAL
  now=$(date +%s)
  if loaded=$(launchctl print "gui/$(id -u)/$REVIEW_INBOX_LABEL" 2>/dev/null); then
    grep -q '^[[:space:]]*state = running' <<<"$loaded" && state=" · polling…"
    if [ -z "$state" ] && [ -s "$state_dir/polling" ] && kill -0 "$(cat "$state_dir/polling")" 2>/dev/null; then
      state=" · polling…"
    fi
    printf '\033[32m●\033[0m polling every %s%s' "$(ago "$interval")" "$state"
  else
    printf '\033[31m○\033[0m poller not loaded'
  fi

  if [ -s "$polls" ]; then
    awk -F'\t' -v now="$now" -v interval="$interval" '
      { start[NR] = $1; trig[NR] = $3; opened[NR] = $4; followed[NR] = $5; result[NR] = $6 }
      END {
        # Up since: the oldest launchd poll in the trailing run with gaps <= 2 intervals.
        since = 0; prev = 0
        for (i = NR; i >= 1; i--) {
          if (trig[i] != "launchd") continue
          if (prev && prev - start[i] > 2 * interval) break
          if (!prev && now - start[i] > 2 * interval) break
          since = start[i]; prev = start[i]
          if (!last_launchd) last_launchd = start[i]
        }
        if (since) printf " · up since %s (%s)", strftime("%H:%M", since), dur(now - since)
        mark = result[NR] == "ok" ? "\033[32m✓\033[0m" : result[NR] == "skipped" ? "\033[33m–\033[0m skipped" : "\033[31m✗\033[0m " result[NR]
        printf " · last %s %s", strftime("%H:%M", start[NR]), mark
        if (opened[NR]) printf " opened %d", opened[NR]
        if (followed[NR]) printf " followed up %d", followed[NR]
        if (last_launchd) {
          left = last_launchd + interval - now
          printf " · next %s", (left > 0 ? "in " dur(left) : "due")
        }
      }
      function dur(s) { return s < 3600 ? int(s / 60) "m" : int(s / 3600) "h" sprintf("%02d", int(s % 3600 / 60)) "m" }
    ' "$polls"
  else
    printf ' · no polls yet'
  fi

  local open
  open=$(tmux list-windows -t "=$REVIEW_INBOX_SESSION" -F '#W' 2>/dev/null | grep -c '^feature-' || true)
  printf ' · %s/%s windows\n' "$open" "$REVIEW_INBOX_MAX_OPEN"
  printf '\033[2m%-11s  %-6s  %-48s  %-18s  %-14s  %-16s  %-6s  %-17s  %s\033[0m\n' \
    OPENED PR TITLE TARGET "WORK ITEMS" AUTHOR ROUNDS STATUS AGENT
}

# Internal: one PR's JSON (for PRs review-inbox opened but ADO's reviewer
# query misses, e.g. team-only requests).
pr_json() { ado "https://dev.azure.com/$org/_apis/git/pullrequests/$1?api-version=7.1"; }

# Internal: <prId> TAB <comma-separated work item ids>
pr_workitems() {
  local ids
  ids=$(ado "https://dev.azure.com/$org/$project/_apis/git/repositories/$1/pullRequests/$2/workitems?api-version=7.1" |
    jq -r '[.value[].id] | join(",")' 2>/dev/null) 2>/dev/null || ids=""
  printf '%s\t%s\n' "$2" "$ids"
}

rows() {
  local me tmp
  me=$(ado_me)
  tmp=$(mktemp -d)
  touch "$prs" "$events"

  # Only PRs that reached the user through Slack; ADO is just the detail source.
  awk -F'\t' '$3 ~ /^slack/ { print $1 }' "$prs" | sort -u |
    xargs -r -P8 -n1 "$self" _pr | jq -s . >"$tmp/all.json"

  jq -r '.[] | "\(.repository.id) \(.pullRequestId)"' "$tmp/all.json" |
    xargs -r -P8 -n2 "$self" _wi >"$tmp/wi.tsv"

  tmux list-windows -t "=$REVIEW_INBOX_SESSION" -F '#W	#{@workmux_status}' 2>/dev/null >"$tmp/windows.tsv" || true

  jq -r -n \
    --arg me "$me" --arg org "$org" \
    --slurpfile all "$tmp/all.json" \
    --rawfile prs "$prs" --rawfile events "$events" \
    --rawfile wi "$tmp/wi.tsv" --rawfile windows "$tmp/windows.tsv" '
    def lines($s): $s | split("\n") | map(select(length > 0) | split("\t"));
    def pad($n): if length > $n then .[0:$n - 1] + "…" else . + (" " * ($n - length)) end;
    def link($url; $text): "\u001b]8;;\($url)\u001b\\\($text)\u001b]8;;\u001b\\";
    def color($c): "\u001b[\($c)m\(.)\u001b[0m";
    (lines($prs) | map({key: .[0], value: {epoch: (.[3] | tonumber), arg: .[4]}}) | from_entries) as $tracked
    | (lines($events) | map(select((.[3] // "") != "mark")) | group_by(.[0])
       | map({key: .[0][0], value: length}) | from_entries) as $rounds
    | (lines($wi) | map({key: .[0], value: ((.[1] // "") | split(",") | map(select(length > 0)))}) | from_entries) as $wis
    | (lines($windows) | map({key: .[0], value: (.[1] // "")}) | from_entries) as $agents
    | $all[0][]
    | (.pullRequestId | tostring) as $id
    | ([.reviewers[]? | select(.id == $me) | .vote] | first // 0) as $vote
    | "https://dev.azure.com/\($org)/\(.repository.project.name)/_git/\(.repository.name)/pullrequest/\($id)" as $url
    | ($wis[$id] // []) as $items
    | ($tracked[$id].epoch // (.creationDate | sub("\\.[0-9]+"; "") | fromdateiso8601)) as $when
    | (if $agents["feature-\($id)"] then
         ($agents["feature-\($id)"] | gsub("#\\[[^]]*\\]"; "")) as $g
         | {"󰔠": "󰔠 working", "󰀪": "󰀪 waiting", "󰄴": "󰄴 done"}[$g] // (if $g == "" then "open" else $g end)
       elif $tracked[$id] then "closed" else "–" end) as $agent
    | (if .status == "completed" then ("merged" | pad(17) | color("35"))
       elif .status == "abandoned" then ("abandoned" | pad(17) | color("90"))
       elif ($agent | test("working|waiting|open")) then ("reviewing…" | pad(17) | color("33;1"))
       elif $vote == 10 then ("approved" | pad(17) | color("32"))
       elif $vote == 5 then ("approved, sugg." | pad(17) | color("32"))
       elif $vote == -5 then ("waiting author" | pad(17) | color("33"))
       elif $vote == -10 then ("rejected" | pad(17) | color("31"))
       elif .isDraft then ("draft" | pad(17) | color("90"))
       else ("to review" | pad(17) | color("36")) end) as $status
    | [ $when, $id, $url,
        ($items | map("https://dev.azure.com/\($org)/_workitems/edit/\(.)") | join(" ") | if . == "" then "-" else . end),
        (($tracked[$id].arg // "") | if test("slack\\.com") then . else "-" end),
        ([ ($when | strflocaltime("%m-%d %H:%M") | pad(11)),
        link($url; $id | pad(6)),
        (.title | pad(48)),
        (.targetRefName | sub("^refs/heads/"; "") | pad(18)),
        (if ($items | length) == 0 then ("–" | pad(14))
         else ($items | map(link("https://dev.azure.com/\($org)/_workitems/edit/\(.)"; .)) | join(",")) + (" " * ([14 - ($items | join(",") | length), 0] | max)) end),
        ((.createdBy.displayName | split(" ") | if length > 1 then "\(.[0]) \(.[-1][0:1])." else .[0] end) | pad(16)),
        (($rounds[$id] // 0) | if . == 0 then "–" else tostring end | pad(6)),
        $status,
        $agent ] | join("  ")) ]
    | map(tostring) | join("\t")' |
    sort -t$'\t' -k1,1nr | cut -f2- | tee "$cache.tmp"
  mv "$cache.tmp" "$cache"
  rm -rf "$tmp"
}

preview() {
  local id=$1 me json repo iterations
  me=$(ado_me)
  json=$(pr_json "$id") || { echo "Can't load PR $id"; return; }
  repo=$(jq -r .repository.id <<<"$json")
  iterations=$(ado "https://dev.azure.com/$org/$project/_apis/git/repositories/$repo/pullRequests/$id/iterations?api-version=7.1" | jq .count) || iterations="?"

  jq -r --arg me "$me" --arg pushes "$iterations" '
    def vote: {"10": "approved", "5": "approved with suggestions", "0": "no vote", "-5": "waiting for author", "-10": "rejected"}[tostring] // tostring;
    "\u001b[1m\(.title)\u001b[0m",
    "",
    "Author   \(.createdBy.displayName)",
    "Branch   \(.sourceRefName | sub("refs/heads/"; "")) → \(.targetRefName | sub("refs/heads/"; ""))",
    "Status   \(.status)\(if .isDraft then " (draft)" else "" end)",
    "Pushes   \($pushes) iteration(s)",
    "",
    "\u001b[1mReviewers\u001b[0m",
    (.reviewers[]? | "  \(if .id == $me then "▸" else " " end) \(.displayName | .[0:32])\(" " * ([34 - (.displayName | .[0:32] | length), 0] | max))\(.vote | vote)\(if .isRequired then " (required)" else "" end)")
  ' <<<"$json"

  if awk -F'\t' -v id="$id" '$1 == id { found = 1 } END { exit !found }' "$prs" 2>/dev/null; then
    printf '\n\033[1mReview rounds\033[0m\n'
    awk -F'\t' -v id="$id" '$1 == id && $4 != "mark" { printf "  %s  %s  %s\n", strftime("%m-%d %H:%M", $3), ($4 == "" ? "round" : $4), $2 }' "$events"
    awk -F'\t' -v id="$id" '$1 == id { print "\nSession  " $2; if ($5 ~ /slack\.com/) print "Slack    " $5 }' "$prs"
    if tmux list-windows -t "=$REVIEW_INBOX_SESSION" -F '#W' 2>/dev/null | grep -qx "feature-$id"; then
      printf '\n\033[1mAgent (feature-%s)\033[0m\n' "$id"
      tmux capture-pane -p -t "=$REVIEW_INBOX_SESSION:feature-$id" | grep -v '^[[:space:]]*$' | tail -15
    fi
  fi
}

focus() {
  if ! "$REVIEW_INBOX_BIN" open "$1" 2>/dev/null; then
    open "$2"
  fi
}

open_urls() {
  local url
  for url in "$@"; do
    [ "$url" = - ] || open "$url"
  done
}

# ^p: poll now, show "polling…" while it runs, then reload so the new
# review windows appear at once (their reviews still running).
poll_now() {
  local port=$1 pid
  nohup "$REVIEW_INBOX_BIN" poll >/dev/null 2>&1 &
  pid=$!
  sleep 0.5
  curl -fsS -XPOST "localhost:$port" -d "transform-header($self header)" >/dev/null 2>&1 || true
  wait "$pid" || true
  curl -fsS -XPOST "localhost:$port" -d "reload-sync($self rows)+transform-header($self header)" >/dev/null 2>&1 || true
}

# Posts a refresh to the running fzf every 30s; stops when fzf is gone.
ticker() {
  local action="reload-sync($self rows)+transform-header($self header)"
  while sleep 30; do
    curl -fsS -XPOST "localhost:$1" -d "$action" >/dev/null 2>&1 || break
  done
}

tui() {
  mkdir -p "$state_dir"
  touch "$cache"
  fzf <"$cache" \
    --ansi --delimiter='\t' --with-nth=5 --no-sort --tiebreak=index \
    --layout=reverse --info=inline-right --prompt='PRs ❯ ' \
    --header="$(header)" --header-first \
    --footer='enter focus · ^o PR · ^w work item · ^s Slack · ^p poll now · ^r refresh · esc quit' \
    --preview="$self preview {1}" --preview-window='right,42%,wrap' \
    --listen \
    --bind "start:reload-sync($self rows)+execute-silent($self _ticker \$FZF_PORT >/dev/null 2>&1 &)" \
    --bind "enter:execute-silent($self focus {1} {2})+abort" \
    --bind "ctrl-o:execute-silent(open {2})" \
    --bind "ctrl-w:execute-silent($self _open {3})" \
    --bind "ctrl-s:execute-silent($self _open {4})" \
    --bind "ctrl-p:execute-silent($self _poll \$FZF_PORT >/dev/null 2>&1 &)" \
    --bind "ctrl-r:reload-sync($self rows)+transform-header($self header)" \
    --bind 'esc:abort' || true
}

case ${1:-} in
  "") tui ;;
  rows) rows ;;
  header) header ;;
  preview) preview "${2:?}" ;;
  focus) focus "${2:?}" "${3:?}" ;;
  _pr) pr_json "${2:?}" ;;
  _wi) pr_workitems "${2:?}" "${3:?}" ;;
  _open) shift; read -ra urls <<<"$*"; open_urls "${urls[@]}" ;;
  _ticker) ticker "${2:?}" ;;
  _poll) poll_now "${2:?}" ;;
  *) echo "usage: review-inbox history [rows|header|preview <prId>|focus <prId> <prUrl>]" >&2; exit 2 ;;
esac
