# review-inbox history: an fzf TUI over the PRs review-inbox reviewed.
#
#   review-inbox-history            the TUI (tmux: prefix v)
#   review-inbox-history rows       one line per PR (cached for the next start)
#   review-inbox-history header     the poller's status line
#   review-inbox-history preview <prId>
#   review-inbox-history focus <prId> <prUrl>
#
# Rows are the PRs review-inbox opened from a Slack request or follow-up
# (prs.tsv) that are still the user's to take care of: merged and
# abandoned PRs, and those someone in skipReviewedBy handled before the
# user got involved (voted or commented), are left out. Oldest Slack ask
# first (a re-review ask moves a PR down); ADO supplies the details. Row fields (tab-separated): prId, PR URL, work item URLs (space-separated),
# Slack link or "-", then the visible columns.

state_dir=${XDG_STATE_HOME:-$HOME/.local/state}/review-inbox
prs=$state_dir/prs.tsv
events=$state_dir/events.tsv
queue=$state_dir/queue.tsv
addressed=$state_dir/addressed.tsv
ignored=$state_dir/ignored.tsv
polls=$state_dir/polls.tsv
cache=$state_dir/history.tsv
refreshing=$state_dir/history.refreshing # PID of the refresh rebuilding the cache
adding=$state_dir/history.adding # what `a` (add a Slack link) is doing, or how it ended
self=$0
org=$REVIEW_INBOX_ADO_ORG
project=$REVIEW_INBOX_ADO_PROJECT

ago() {
  local s=$1
  if [ "$s" -lt 60 ]; then echo "${s}s"
  elif [ "$s" -lt 3600 ]; then echo "$((s / 60))m"
  else echo "$((s / 3600))h$(printf '%02d' $((s % 3600 / 60)))m"; fi
}

# ● polling every 10m · up since 16:41 (2h04m) · last 18:41 ✓ opened 1 · next in 6m · 3/3 windows
header() {
  local now loaded yours state="" interval=$REVIEW_INBOX_INTERVAL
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

  printf ' · %s/%s reviewing' "$(reviewing_count "$prs")" "$REVIEW_INBOX_MAX_OPEN"
  # The rows are the cache until a refresh replaces them: say how old.
  if [ -s "$refreshing" ] && kill -0 "$(cat "$refreshing")" 2>/dev/null; then
    printf ' · \033[33mrefreshing…\033[0m'
  elif [ -s "$cache" ]; then
    printf ' · rows from %s' "$(date -d "@$(stat -c %Y "$cache")" +%H:%M)"
  fi
  # A running add, or how the last one ended (shown for a minute).
  if [ -s "$adding" ] && [ -z "$(find "$adding" -mmin +1)" ]; then
    printf ' · %s' "$(cat "$adding")"
  fi
  yours=$(grep -c '▶' "$cache" 2>/dev/null) || yours=0
  if [ "$yours" -gt 0 ]; then printf ' · \033[33;1m▶ %s need you\033[0m\n' "$yours"; else printf '\n'; fi
  printf '\033[2m   %-11s  %-6s  %-48s  %-18s  %-14s  %-16s  %-6s  %-17s  %s\033[0m\n' \
    ASKED PR TITLE TARGET "WORK ITEMS" AUTHOR ROUNDS STATUS AGENT
}

# Internal: one PR's JSON (for PRs review-inbox opened but ADO's reviewer
# query misses, e.g. team-only requests).
pr_json() { ado "https://dev.azure.com/$org/_apis/git/pullrequests/$1?api-version=7.1"; }

# Internal: what a row needs beyond the PR itself (<dir>/pr/<prId>.json),
# into <dir>/wi/<prId>.tsv: <prId> TAB <comma-separated work item ids>
# TAB <who handled it without the user, see handled_by_other>. Both
# lookups run at once.
pr_extra() {
  local dir=$1 id=$2 repo ids by
  repo=$(jq -r .repository.id "$dir/pr/$id.json")
  by=$(mktemp)
  handled_by_other <"$dir/pr/$id.json" >"$by" 2>/dev/null &
  ids=$(ado "https://dev.azure.com/$org/$project/_apis/git/repositories/$repo/pullRequests/$id/workitems?api-version=7.1" |
    jq -r '[.value[].id] | join(",")' 2>/dev/null) 2>/dev/null || ids=""
  wait
  printf '%s\t%s\t%s\n' "$id" "$ids" "$(head -1 "$by")" >"$dir/wi/$id.tsv"
  rm -f "$by"
}

rows() {
  local me tmp out
  me=$(ado_me)
  tmp=$(mktemp -d)
  mkdir -p "$tmp/pr" "$tmp/wi"
  touch "$prs" "$events" "$queue" "$addressed"

  # Only PRs that reached the user through Slack (opened or waiting for a
  # window); ADO is just the detail source.
  # Minus the PRs the user ignored (x).
  touch "$ignored"
  { awk -F'\t' '$3 ~ /^slack/ { print $1 }' "$prs"; cut -f1 "$queue" "$addressed"; } | sort -u |
    awk -F'\t' -v ignored="$ignored" 'BEGIN { while ((getline line < ignored) > 0) { split(line, f, "\t"); skip[f[1]] } } !($1 in skip)' |
    xargs -r -P8 -I{} "$self" _pr {} "$tmp/pr"
  # Parallel fetches each write their own file: PR JSON is larger than a
  # pipe's atomic write, so sharing stdout would interleave documents.
  find "$tmp/pr" -name '*.json' -size +0 -exec cat {} + | jq -s . >"$tmp/all.json"

  # <prId> TAB <last pipeline command> TAB <its arguments> TAB <first or
  # fixes: which review round> TAB <yes/no: the last submit confirmed>
  # TAB <yes/no: the last /prepare-review-g drafted too>, from the
  # transcript.
  awk -F'\t' '$3 ~ /^slack/ { print $1, $2 }' "$prs" |
    while read -r id sid; do
      submitted=yes drafted=no
      submit_answered "$sid" || submitted=no
      auto_drafted "$sid" && drafted=yes
      printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$(last_command "$sid")" "$(review_round "$sid")" "$submitted" "$drafted"
    done >"$tmp/phases.tsv"

  # Windows whose claude exited with an error (kept open by review-inbox).
  tmux list-windows -t "=$REVIEW_INBOX_SESSION" -F '#W' 2>/dev/null | grep '^review-' |
    while read -r w; do
      tmux capture-pane -p -t "=$REVIEW_INBOX_SESSION:$w" | grep -q 'claude exited with status' && echo "${w#review-}"
    done >"$tmp/failed.txt" || true

  jq -r '.[].pullRequestId' "$tmp/all.json" |
    xargs -r -P8 -I{} "$self" _wi "$tmp" {}
  find "$tmp/wi" -type f -exec cat {} + >"$tmp/wi.tsv" 2>/dev/null || true

  # Agent state per PR: review-inbox's window, overridden by the pane that
  # runs the PR's conversation, wherever it is (adopted ones live elsewhere).
  {
    tmux list-windows -t "=$REVIEW_INBOX_SESSION" -F '#W	#{@workmux_status}' 2>/dev/null || true
    live_sessions >"$tmp/live.tsv"
    awk -F'\t' -v OFS='\t' 'NR == FNR { pane[$1] = $3; next } $3 ~ /^slack/ && pane[$2] ~ /^%/ { print $1, pane[$2] }' \
      "$tmp/live.tsv" "$prs" |
      while IFS=$'\t' read -r id pane; do
        printf 'review-%s\t%s\n' "$id" "$(tmux display-message -p -t "$pane" '#{@workmux_status}' 2>/dev/null)"
      done
  } >"$tmp/windows.tsv"

  jq -r -n \
    --arg me "$me" --arg org "$org" \
    --slurpfile all "$tmp/all.json" \
    --rawfile prs "$prs" --rawfile events "$events" \
    --rawfile wi "$tmp/wi.tsv" --rawfile windows "$tmp/windows.tsv" \
    --rawfile queue "$queue" --rawfile addressed "$addressed" --rawfile phases "$tmp/phases.tsv" --rawfile failed "$tmp/failed.txt" '
    def lines($s): $s | split("\n") | map(select(length > 0) | split("\t"));
    def pad($n): if length > $n then .[0:$n - 1] + "…" else . + (" " * ($n - length)) end;
    def link($url; $text): "\u001b]8;;\($url)\u001b\\\($text)\u001b]8;;\u001b\\";
    def color($c): "\u001b[\($c)m\(.)\u001b[0m";
    # Work item links that fit in $w columns: as many IDs as fit, then +N
    # for the rest (all of them are in the preview), so a long list cannot
    # push the next columns out of line.
    def wicell($items; $w):
      ($items | length) as $n
      | def more($k): if $k < $n then " +\($n - $k)" else "" end;
      ([range($n; 0; -1) | {k: ., text: (($items[0:.] | join(",")) + more(.))}
        | select(.text | length <= $w)] | first // {k: 1, text: ($items[0] + more(1))}) as $fit
      | ($items[0:$fit.k] | map(link("https://dev.azure.com/\($org)/_workitems/edit/\(.)"; .)) | join(","))
        + more($fit.k) + (" " * ([$w - ($fit.text | length), 0] | max));
    # When a Slack message last asked for the review: from a message link
    # (/p<seconds><micros>) or a thread-reply event key (slack-reply:<ch>:<ts>).
    def slackts:
      (capture("/p(?<s>[0-9]{10})(?<f>[0-9]{6})") | "\(.s).\(.f)" | tonumber)
      // (capture("^slack-reply:[^:]+:(?<t>[0-9]+[.][0-9]+)") | .t | tonumber);
    (lines($prs) | map({key: .[0], value: {epoch: (.[3] | tonumber), arg: .[4]}}) | from_entries) as $tracked
    # Per PR, its latest Slack request or follow-up (a re-review ask
    # makes the PR newer), across the request, handled events, queue and
    # addressed records.
    | ([lines($prs)[] | [.[0], .[4]]] + [lines($events)[] | [.[0], .[1]]]
       + [lines($queue)[] | [.[0], .[1]]] + [lines($addressed)[] | [.[0], .[1]]]
       | map(select(.[1] != null) | {id: .[0], t: (.[1] | slackts)})
       | group_by(.id) | map({key: .[0].id, value: (map(.t) | max)}) | from_entries) as $asked
    | (lines($events) | map(select((.[3] // "") != "mark")) | group_by(.[0])
       | map({key: .[0][0], value: length}) | from_entries) as $rounds
    | (lines($wi) | map({key: .[0], value: ((.[1] // "") | split(",") | map(select(length > 0)))}) | from_entries) as $wis
    | (lines($wi) | map({key: .[0], value: (.[2] // "")}) | from_entries) as $others
    | (lines($windows) | map({key: .[0], value: (.[1] // "")}) | from_entries) as $agents
    | (lines($events) | map(select(.[3] == "adopt") | {key: .[0], value: true}) | from_entries) as $adopted
    | (lines($queue) | map({key: .[0], value: true}) | from_entries) as $queued
    | (lines($addressed) | map({key: .[0], value: {epoch: (.[3] | tonumber), arg: .[1], by: .[4]}}) | from_entries) as $handled
    | (lines($phases) | map({key: .[0], value: {cmd: (.[1] // ""), args: (.[2] // ""), review: (.[3] // ""), submitted: (.[4] // "yes"), drafted: (.[5] // "no")}}) | from_entries) as $phase
    | ($failed | split("\n") | map(select(length > 0) | {key: ., value: true}) | from_entries) as $failedIds
    | $all[0][]
    | (.pullRequestId | tostring) as $id
    | ([.reviewers[]? | select(.id == $me) | .vote] | first // 0) as $vote
    | "https://dev.azure.com/\($org)/\(.repository.project.name)/_git/\(.repository.name)/pullrequest/\($id)" as $url
    | ($wis[$id] // []) as $items
    | ([$others[$id] // ""] | map(select(length > 0))) as $by
    | ($asked[$id] // $tracked[$id].epoch // $handled[$id].epoch // (.creationDate | sub("\\.[0-9]+"; "") | fromdateiso8601)) as $when
    | (if $agents["review-\($id)"] then
         ($agents["review-\($id)"] | gsub("#\\[[^]]*\\]"; "")) as $g
         | {"󰔠": "󰔠 working", "󰀪": "󰀪 waiting", "󰄴": "󰄴 done"}[$g] // (if $g == "" then "open" else $g end)
       elif $tracked[$id] then "closed" else "–" end) as $agent
    # Handled by someone in skipReviewedBy (and not by the user): by <name>,
    # filtered out below with merged and abandoned.
    # Status: the last pipeline stage reached, nothing finer (the AGENT
    # column shows whether the conversation is working on the next one):
    #   noted        queued, adopted or opened; nothing to do yet
    #   reviewing    /prepare-review-g or /review-pr-g running
    #   reviewed     review done: triage and/or draft (also while triaging)
    #   drafting…    /draft-review-g running
    #   drafted      /draft-review-g done: submit it
    #   submitting…  /submit-review-g running
    #   confirm submit  /submit-review-g waits for your yes
    #   <verdict>    submitted: approved, approved w/ sugg, commented,
    #                waiting author, rejected
    # A fixes round (/review-pr-fixes-g) shows re-reviewing / re-reviewed.
    # Overriding them: needs input (permission prompt), failed (claude
    # exited with an error).
    | ($phase[$id].cmd // "") as $cmd
    | (($phase[$id].review // "") == "fixes") as $fixes
    | ($agent | if test("working") then "working" elif test("waiting") then "waiting"
                elif test("done") then "done" elif . == "open" then "open" else "none" end) as $state
    | (if $vote == 10 then ["approved", "32"] elif $vote == 5 then ["approved w/ sugg", "32"]
       elif $vote == -5 then ["waiting author", "33"] elif $vote == -10 then ["rejected", "31"]
       else ["commented", "34"] end) as $verdict
    | (if $fixes then ["re-reviewing", "33;1"] else ["reviewing", "33;1"] end) as $reviewing
    | (if $fixes then ["re-reviewed", "35;1"] else ["reviewed", "36;1"] end) as $reviewed
    | (if ($by | length) > 0 and $vote == 0 and $cmd != "submit-review-g"
          and $state != "working" and $state != "waiting" then ["by \($by[0])", "90"]
       elif .status == "completed" then ["merged", "35"]
       elif .status == "abandoned" then ["abandoned", "90"]
       elif $failedIds[$id] then ["failed", "31;1"]
       elif $state == "waiting" then ["needs input", "33;1"]
       elif $cmd == "submit-review-g" then (if $state == "working" then ["submitting…", "33"]
             elif $phase[$id].submitted == "no" and $vote == 0 then ["confirm submit", "32;1"]
             else $verdict end)
       elif $cmd == "draft-review-g" then (if $state == "working" then ["drafting…", "33"] else ["drafted", "32;1"] end)
       elif $cmd == "triage-finding-g" then $reviewed
       # A re-review by /prepare-review-g drafts the follow-up too.
       elif $cmd == "prepare-review-g" and $state != "working" and $phase[$id].drafted == "yes" then ["drafted", "32;1"]
       elif $cmd != "" then (if $state == "working" then $reviewing else $reviewed end)
       # No pipeline command in the conversation: a vote cast in ADO
       # directly, else nothing yet.
       elif $vote != 0 then $verdict
       else ["noted", "90"] end) as [$label, $c]
    # Only PRs the user still has to take care of.
    | select($label | test("^(merged|abandoned|by )") | not)
    # Your turn: the review waits for you to triage, draft, submit, answer
    # a prompt or look at a failure, and no agent is working on it.
    | ($state != "working" and ($label | IN("reviewed", "re-reviewed", "drafted", "confirm submit", "needs input", "failed"))) as $yours
    | ($label | pad(17) | color(if $yours then "7;\($c)" else $c end)) as $status
    | [ ($when | floor), $id, $url,
        ($items | map("https://dev.azure.com/\($org)/_workitems/edit/\(.)") | join(" ") | if . == "" then "-" else . end),
        (($tracked[$id].arg // $handled[$id].arg // "") | if test("slack\\.com") then . else "-" end),
        ([ (if $yours then "▶" | color("33;1") else " " end),
        ($when | strflocaltime("%m-%d %H:%M") | pad(11)),
        link($url; $id | pad(6)),
        (.title | pad(48)),
        (.targetRefName | sub("^refs/heads/"; "") | pad(18)),
        (if ($items | length) == 0 then ("–" | pad(14)) else wicell($items; 14) end),
        ((.createdBy.displayName | split(" ") | if length > 1 then "\(.[0]) \(.[-1][0:1])." else .[0] end) | pad(16)),
        (($rounds[$id] // 0) | if . == 0 then "–" else tostring end | pad(6)),
        $status,
        $agent ] | join("  ")) ]
    | map(tostring) | join("\t")' |
    sort -t$'\t' -k1,1n | cut -f2- | tee "$tmp/rows"
  # Rebuilt by the TUI, polls and the Stop hook, possibly at once: each
  # writes its own file beside the cache and swaps it in whole.
  out=$(mktemp "$cache.XXXXXX")
  cat "$tmp/rows" >"$out" && mv "$out" "$cache"

  # Prune the PRs left out above as merged, abandoned or handled by
  # someone else: on every refresh, not only every poll, so their windows
  # close soon after (review-inbox prune; quiet when nothing changes).
  {
    jq -r '.[] | select(.status == "completed" or .status == "abandoned") | "\(.pullRequestId)\tPR \(.status)"' "$tmp/all.json"
    cat "$tmp"/wi/*.tsv 2>/dev/null | awk -F'\t' '$3 != "" { print $1 "\thandled by " $3 }'
  } | while IFS=$'\t' read -r id reason; do
    "$REVIEW_INBOX_BIN" prune "$id" "$reason" >>"$HOME/Library/Logs/review-inbox.log" 2>&1 || true
  done
  rm -rf "$tmp"
}

preview() {
  local id=$1 me json repo iterations sid pane
  me=$(ado_me)
  json=$(pr_json "$id") || { echo "Can't load PR $id"; return; }
  repo=$(jq -r .repository.id <<<"$json")
  iterations=$(ado "https://dev.azure.com/$org/$project/_apis/git/repositories/$repo/pullRequests/$id/iterations?api-version=7.1" | jq .count) || iterations="?"

  # Same palette as the list's STATUS column: green approved, yellow
  # waiting, red rejected, magenta merged, cyan branches, dim labels.
  jq -r --arg me "$me" --arg pushes "$iterations" '
    def c($code): "\u001b[\($code)m\(.)\u001b[0m";
    def dim: c("2");
    def vote: {"10": ("approved" | c("32")), "5": ("approved with suggestions" | c("32")),
               "0": ("no vote" | c("2")), "-5": ("waiting for author" | c("33")),
               "-10": ("rejected" | c("31"))}[tostring] // tostring;
    def status: {"active": "active" | c("36"), "completed": "merged" | c("35"),
                 "abandoned": "abandoned" | c("90")}[.] // .;
    (.title | c("1")),
    "",
    "\("Author" | dim)   \(.createdBy.displayName | c("1"))",
    "\("Branch" | dim)   \(.sourceRefName | sub("refs/heads/"; "") | c("36")) \("→" | dim) \(.targetRefName | sub("refs/heads/"; "") | c("36;1"))",
    "\("Status" | dim)   \(.status | status)\(if .isDraft then " (draft)" | c("90") else "" end)",
    "\("Pushes" | dim)   \($pushes | c("1")) iteration(s)",
    "",
    ("Reviewers" | c("1;4")),
    (.reviewers[]? | (.displayName | .[0:32]) as $name
      | "  \(if .id == $me then "▸" | c("35;1") else " " end) \(if .id == $me then $name | c("1") else $name end)\(" " * ([34 - ($name | length), 0] | max))\(.vote | vote)\(if .isRequired then " required" | c("2") else "" end)")
  ' <<<"$json"

  if awk -F'\t' -v id="$id" '$1 == id { found = 1 } END { exit !found }' "$prs" 2>/dev/null; then
    printf '\n\033[1;4mReview rounds\033[0m\n'
    awk -F'\t' -v id="$id" '$1 == id && $4 != "mark" {
      printf "  \033[2m%s\033[0m  \033[33m%-7s\033[0m \033[2m%s\033[0m\n", strftime("%m-%d %H:%M", $3), ($4 == "" ? "round" : $4), $2 }' "$events"
    awk -F'\t' -v id="$id" '$1 == id {
      printf "\n\033[2mSession\033[0m  %s\n", $2
      if ($5 ~ /slack\.com/) printf "\033[2mSlack\033[0m    \033[34m%s\033[0m\n", $5 }' "$prs"
    sid=$(awk -F'\t' -v id="$id" '$1 == id { print $2; exit }' "$prs")
    pane=$(live_pane "$sid" | cut -f1)
    if [ -z "$pane" ] || [ "$pane" = - ]; then
      pane="=$REVIEW_INBOX_SESSION:review-$id"
      tmux list-windows -t "=$REVIEW_INBOX_SESSION" -F '#W' 2>/dev/null | grep -qx "review-$id" || pane=
    fi
    if [ -n "$pane" ]; then
      printf '\n\033[1;4mAgent (review-%s)\033[0m\n' "$id"
      # -e keeps the agent's own colours; drop lines that are blank once
      # the escape codes are stripped.
      tmux capture-pane -p -e -t "$pane" |
        awk '{ t = $0; gsub(/\033\[[0-9;:]*[A-Za-z]/, "", t); if (t ~ /[^[:space:]]/) print }' | tail -15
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
  refresh "$port"
}

# Normal mode's single-key actions, and the prompt `a` shows.
keys=j,k,g,G,d,u,q,o,w,s,a,p,r,x,v,/
add_prompt='Slack link: '

# Back to normal mode with an empty query. Sent through --listen, not
# returned by a transform: fzf 0.74 keeps the query when a transform's
# actions clear it and hide the input.
normal_mode() {
  curl -fsS -XPOST "localhost:$1" -d "clear-query+change-prompt(/ )+enable-search+hide-input+rebind($keys)" >/dev/null 2>&1 || true
}

# a: the search line turns into a "Slack link:" prompt; enter runs
# review-inbox add on it in the background, saying so in the status line,
# then refreshes so the new window's row appears.
add_link() {
  local link=$1 port=$2 err
  normal_mode "$port"
  [ -n "$link" ] || return 0
  printf '\033[33madding %s…\033[0m' "$link" >"$adding"
  curl -fsS -XPOST "localhost:$port" -d "transform-header($self header)" >/dev/null 2>&1 || true
  if err=$("$REVIEW_INBOX_BIN" add "$link" 2>&1 >/dev/null); then
    printf '\033[32madded %s\033[0m' "$(grep -o 'added [0-9]*' <<<"$err" | cut -d' ' -f2 | paste -sd, -)" >"$adding"
  else
    printf '\033[31madd failed: %s\033[0m' "$(grep 'review-inbox: ' <<<"$err" | tail -1 | sed 's/.*review-inbox: //')" >"$adding"
  fi
  refresh "$port"
}

# x: ignore the PR and drop its row from the cache at once.
ignore() {
  "$REVIEW_INBOX_BIN" ignore "$1" 2>/dev/null || true
  awk -F'\t' -v id="$1" '$1 != id' "$cache" >"$cache.tmp" && mv "$cache.tmp" "$cache"
}

# Rebuild the rows in the background (ADO calls take seconds), then swap
# them in from the cache, so the list never sits empty while they load.
refresh() {
  echo $$ >"$refreshing"
  curl -fsS -XPOST "localhost:$1" -d "transform-header($self header)" >/dev/null 2>&1 || true
  "$self" rows >/dev/null 2>&1 || true
  rm -f "$refreshing"
  curl -fsS -XPOST "localhost:$1" -d "reload-sync(cat $cache)+transform-header($self header)" >/dev/null 2>&1
}

# Refreshes the running fzf at once and then every 30s; stops when fzf is gone.
ticker() {
  refresh "$1" || return 0
  while sleep 30; do
    refresh "$1" || break
  done
}

# Vim-style and modal: it opens in normal mode with the search line
# hidden, where single keys act (j/k move, o opens the PR...); `/` shows
# the search line and frees those keys for typing until enter (keep the
# filter) or esc (drop it).
tui() {
  mkdir -p "$state_dir"
  [ -e "$cache" ] || : >"$cache"
  fzf <"$cache" \
    --ansi --delimiter='\t' --with-nth=5 --no-sort --tiebreak=index \
    --layout=reverse --info=inline-right --prompt='/ ' --no-input \
    --header="$(header)" --header-first \
    --footer='j/k move · g/G top/bottom · ^d/^u half page · / search · enter focus · o PR · w work item · s Slack · a add link · p poll · r refresh · x ignore · v preview · q quit' \
    --preview="$self preview {1}" --preview-window='down,45%,wrap' \
    --listen \
    --bind "start:execute-silent($self _ticker \$FZF_PORT >/dev/null 2>&1 &)" \
    --bind 'j:down,k:up,g:first,G:last,d:half-page-down,u:half-page-up,ctrl-d:half-page-down,ctrl-u:half-page-up,q:abort' \
    --bind "/:show-input+unbind($keys)" \
    --bind "a:change-prompt($add_prompt)+disable-search+clear-query+show-input+unbind($keys)" \
    --bind "enter:transform:if [ \"\$FZF_PROMPT\" = '$add_prompt' ]; then echo \"execute-silent($self _add {q} \$FZF_PORT >/dev/null 2>&1 &)\"; elif [ \"\$FZF_INPUT_STATE\" = hidden ]; then echo \"execute-silent($self focus {1} {2})+abort\"; else echo 'hide-input+rebind($keys)'; fi" \
    --bind "esc:transform:if [ \"\$FZF_INPUT_STATE\" != hidden ]; then echo \"execute-silent($self _normal \$FZF_PORT >/dev/null 2>&1 &)\"; elif [ -n \"\$FZF_QUERY\" ]; then echo clear-query; else echo abort; fi" \
    --bind "v:change-preview-window(right,42%,wrap|hidden|down,45%,wrap)" \
    --bind "o:execute-silent(open {2})" \
    --bind "w:execute-silent($self _open {3})" \
    --bind "s:execute-silent($self _open {4})" \
    --bind "x:execute-silent($self _ignore {1})+reload-sync(cat $cache)" \
    --bind "p:execute-silent($self _poll \$FZF_PORT >/dev/null 2>&1 &)" \
    --bind "r:execute-silent($self _refresh \$FZF_PORT >/dev/null 2>&1 &)" || true
}

case ${1:-} in
  "") tui ;;
  rows) rows ;;
  header) header ;;
  preview) preview "${2:?}" ;;
  focus) focus "${2:?}" "${3:?}" ;;
  _pr) mkdir -p "${3:?}"; pr_json "${2:?}" >"$3/$2.json" 2>/dev/null || rm -f "$3/$2.json" ;;
  _wi) mkdir -p "${2:?}/wi"; pr_extra "$2" "${3:?}" ;;
  _open) shift; read -ra urls <<<"$*"; open_urls "${urls[@]}" ;;
  _ticker) ticker "${2:?}" ;;
  _refresh) refresh "${2:?}" || true ;;
  _ignore) ignore "${2:?}" ;;
  _poll) poll_now "${2:?}" ;;
  _normal) normal_mode "${2:?}" ;;
  _add) add_link "${2:-}" "${3:?}" ;;
  *) echo "usage: review-inbox history [rows|header|preview <prId>|focus <prId> <prUrl>]" >&2; exit 2 ;;
esac
