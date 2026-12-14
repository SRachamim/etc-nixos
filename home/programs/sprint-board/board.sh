# sprint-board: an fzf TUI over the user's work items in their team's
# current sprint (tmux: prefix b). Same frame as review-inbox's history
# (../lib/fzf-dashboard.sh).
#
#   sprint-board                  the TUI
#   sprint-board rows             rebuild the rows (cached for the next start)
#   sprint-board header           the sprint line and column titles
#   sprint-board preview <id>     one item, from the last rows' JSON
#   sprint-board status           tmux status segment: the ▶ count
#
# An item's agent is the tmux window `wi-<id>` that `a` opens (claude
# running /deliver-feature-g, or /fix-bug-g for bugs, in
# SPRINT_BOARD_REPO), or the workmux window of its worktree, named after
# the <id>-<slug> branch, which that skill opens. Its worktree is any of
# SPRINT_BOARD_REPO's worktrees on such a branch (feature/<id>-<slug>,
# carbon/task/<id>-<slug>...).
#
# Rows are the items assigned to the user (@Me) in SPRINT_BOARD_TEAM's
# current iteration, in the order work flows: by state as listed in
# SPRINT_BOARD_STATE_ORDER (other states after, by category), then
# priority, then oldest first. NEXT says what the item waits for; a ▶
# marks the ones nothing blocks the user on:
#   ▶ triage     New or ReOpened
#   ▶ ready      proposed, every predecessor done
#   ▶ unblocked  Blocked, but every predecessor is done
#   ▶ fix PR     a reviewer rejected or waits for the author
#   ▶ doing      in progress, no predecessor open, no PR in review
#   ⏳ review     an active PR waits for reviewers
#   ⏸ #<id>      a predecessor still open (⏸ blocked: Blocked, no links)
# Row fields (tab-separated): id, work item URL, type, first linked PR
# URL or "-", state category, yes/no (▶), then the visible column.

state_dir=${XDG_STATE_HOME:-$HOME/.local/state}/sprint-board
cache=$state_dir/rows.tsv
items=$state_dir/items.json   # the last rows' items, related items, PRs, states
sprint=$state_dir/sprint.json # the current iteration
refreshing=$state_dir/refreshing # PID of the refresh rebuilding the cache
unblocked=$state_dir/unblocked # ▶ count the last chime was for
self=$0
org=$SPRINT_BOARD_ADO_ORG
project=$SPRINT_BOARD_ADO_PROJECT
team=$SPRINT_BOARD_TEAM
ADO_ORG=$org
ADO_STATE_DIR=$state_dir
api=https://dev.azure.com/$org

uri() { jq -rn --arg s "$1" '$s | @uri'; }

# ◆ 12-B-26 · 6 days left · 3/13 done · rows from 10:42
header() {
  if [ -s "$sprint" ] && [ "$(jq -r '.name // ""' "$sprint")" != "" ]; then
    jq -r --argjson now "$(date +%s)" --rawfile rows <(cat "$cache" 2>/dev/null || true) '
      def c($code): "\u001b[\($code)m\(.)\u001b[0m";
      (.attributes.finishDate | sub("Z$"; "") | strptime("%Y-%m-%dT%H:%M:%S") | mktime) as $end
      | ((($end - $now) / 86400) | ceil + 1) as $left
      | ($rows | split("\n") | map(select(length > 0) | split("\t"))) as $r
      | ([$r[] | select(.[5] == "yes")] | length) as $act
      | "\("◆" | c("36;1")) \(.name | c("1")) · \(if $left > 0 then "\($left) day\(if $left == 1 then "" else "s" end) left" else "ended" | c("31") end)"
        + " · \([$r[] | select(.[4] == "Resolved" or .[4] == "Completed")] | length)/\($r | length) done"
        + (if $act > 0 then " · \("▶ \($act) unblocked" | c("33;1"))" else "" end)' "$sprint" | tr -d '\n'
  else
    printf '\033[31m○\033[0m no current sprint for team %s' "$team"
  fi
  rows_age
  printf '\n\033[2m   %-11s  %-13s  %-6s  %-3s  %-6s  %-48s  %-4s  %-2s  %-12s  %s\033[0m\n' STATE NEXT ID PRI TYPE TITLE LEFT WT PR AGENT
}

# Internal: the windows working on sprint items, <id> TAB <target> TAB
# <workmux status glyph>; per item the worktree window comes last, so it
# wins over the launcher.
agent_windows() {
  tmux list-windows -a -F '#{session_name}:#{window_index}	#W	#{@workmux_status}' 2>/dev/null |
    awk -F'\t' -v OFS='\t' '
      { g = $3; gsub(/#\[[^]]*\]/, "", g) }
      $2 ~ /^wi-[0-9]+$/ { print substr($2, 4), $1, g, 0; next }
      match($2, /[0-9]+-/) { print substr($2, RSTART, RLENGTH - 1), $1, g, 1 }' |
    sort -t$'\t' -k1,1 -k4,4n | cut -f1-3
}

# Internal: SPRINT_BOARD_REPO's worktrees on an item's branch, <id> TAB
# <path> TAB <branch>.
worktrees() {
  git -C "$SPRINT_BOARD_REPO" worktree list --porcelain 2>/dev/null |
    awk -F'\t' -v OFS='\t' '
      /^worktree / { path = substr($0, 10) }
      /^branch / {
        branch = substr($0, 8); sub(/^refs\/heads\//, "", branch)
        if (match(branch, /(^|\/)[0-9]+-/)) {
          id = substr(branch, RSTART, RLENGTH); gsub(/[^0-9]/, "", id)
          print id, path, branch
        }
      }'
}

agent_target() { agent_windows | awk -F'\t' -v id="$1" '$1 == id { t = $2 } END { print t }'; }

# Internal: PR <id>'s JSON, plus .build: the latest SPRINT_BOARD_BUILD
# run on its merge ref while the PR is active (null otherwise).
pr_with_build() {
  local pr build=null
  pr=$(ado "$api/_apis/git/pullrequests/$1?api-version=7.1") || return 1
  if [ "$(jq -r .status <<<"$pr")" = active ]; then
    build=$(ado "$api/$(jq -r .repository.project.id <<<"$pr")/_apis/build/builds?branchName=refs/pull/$1/merge&queryOrder=queueTimeDescending&\$top=20&api-version=7.1" |
      jq --arg d "$SPRINT_BOARD_BUILD" '[.value[] | select(.definition.name == $d)] | first') || build=null
  fi
  jq --argjson b "$build" '. + {build: $b}' <<<"$pr"
}

# Internal: POST a JSON body (stdin) to <url>.
post() { ado "$1" -X POST -H 'Content-Type: application/json' -d @-; }

# Internal: work items <ids...> as one JSON array, 200 per request (the
# batch API's limit); extra jq object fields (e.g. relations) via $BATCH.
batch() {
  printf '%s\n' "$@" | xargs -n200 | while read -r chunk; do
    # shellcheck disable=SC2086 # chunk is a space-separated id list
    jq -n --args '{ids: ($ARGS.positional | map(tonumber))} + (env.BATCH_EXTRA | fromjson)' $chunk |
      post "$api/_apis/wit/workitemsbatch?api-version=7.1" | jq '.value'
  done | jq -s 'add // []'
}

# Internal: the states of work item type <type> (name, category, color),
# cached: they change only with the process template.
states() {
  local file
  file=$state_dir/states/$(tr ' /' '__' <<<"$1").json
  if [ ! -s "$file" ]; then
    mkdir -p "${file%/*}"
    ado "$api/$(uri "$project")/_apis/wit/workitemtypes/$(uri "$1")/states?api-version=7.1-preview.1" |
      jq '.value' >"$file.tmp" && mv "$file.tmp" "$file"
  fi
  cat "$file"
}

rows() {
  local tmp base wiql ids related
  tmp=$(mktemp -d)
  # shellcheck disable=SC2064 # expand now: tmp is local
  trap "rm -rf '$tmp'" EXIT
  mkdir -p "$state_dir" "$tmp/pr"
  base="$api/$(uri "$project")/$(uri "$team")"

  ado "$base/_apis/work/teamsettings/iterations?\$timeframe=current&api-version=7.1" |
    jq '.value[0] // {}' >"$tmp/sprint.json"
  mv "$tmp/sprint.json" "$sprint"

  # @CurrentIteration resolves against the team in the URL. A failed
  # query keeps the old rows rather than emptying them.
  wiql=$(jq -n '{query: "SELECT [System.Id] FROM WorkItems WHERE [System.AssignedTo] = @Me AND [System.IterationPath] = @CurrentIteration AND [System.State] <> '"'"'Removed'"'"'"}' |
    post "$base/_apis/wit/wiql?api-version=7.1")
  mapfile -t ids < <(jq -r '.workItems[].id' <<<"$wiql")
  if [ "${#ids[@]}" -eq 0 ]; then
    echo '{"items": [], "related": [], "prs": [], "states": {}}' >"$tmp/items.json"
  else
    # shellcheck disable=SC2016 # $expand is the API's parameter name
    BATCH_EXTRA='{"$expand": "relations"}' batch "${ids[@]}" >"$tmp/mine.json"

    # Parents, children and predecessors, for their titles and states.
    mapfile -t related < <(jq -r '[.[].relations[]? | select(.rel | test("Hierarchy|Dependency-Reverse")) | .url | split("/") | last] | unique[]' "$tmp/mine.json")
    if [ "${#related[@]}" -gt 0 ]; then
      BATCH_EXTRA='{"fields": ["System.Id", "System.Title", "System.State", "System.WorkItemType", "System.AssignedTo", "Microsoft.VSTS.Scheduling.RemainingWork"]}' \
        batch "${related[@]}" >"$tmp/related.json"
    else
      echo '[]' >"$tmp/related.json"
    fi

    # Linked PRs: vstfs:///Git/PullRequestId/<project>%2f<repo>%2f<id>.
    # Parallel fetches each write their own file (see review-inbox rows).
    jq -r '.[].relations[]? | select(.attributes.name == "Pull Request") | .url | split("%2f") | last' "$tmp/mine.json" |
      sort -u | xargs -r -P8 -I{} "$self" _pr {} "$tmp/pr"
    find "$tmp/pr" -name '*.json' -size +0 -exec cat {} + | jq -s . >"$tmp/prs.json"

    jq -r '.[].fields["System.WorkItemType"]' "$tmp/mine.json" "$tmp/related.json" | sort -u |
      while read -r type; do
        jq -n --arg t "$type" --argjson s "$(states "$type")" '{($t): $s}'
      done | jq -s 'add // {}' >"$tmp/states.json"

    jq -n --slurpfile mine "$tmp/mine.json" --slurpfile related "$tmp/related.json" \
      --slurpfile prs "$tmp/prs.json" --slurpfile states "$tmp/states.json" \
      '{items: $mine[0], related: $related[0], prs: $prs[0], states: $states[0]}' >"$tmp/items.json"
  fi

  jq -r --arg org "$org" --arg order "$SPRINT_BOARD_STATE_ORDER" --rawfile agents <(agent_windows) --rawfile worktrees <(worktrees) '
    def pad($n): if length > $n then .[0:$n - 1] + "…" else . + (" " * ($n - length)) end;
    def c($code): "\u001b[\($code)m\(.)\u001b[0m";
    def hours: if . == floor then floor else . end;
    def approvals: [.reviewers[]? | select(.isRequired)] as $req
      | if any(.reviewers[]?; .vote == -10) then {t: "✗", c: "31;1"}
        elif any(.reviewers[]?; .vote == -5) then {t: "↩", c: "33;1"}
        elif ($req | length) > 0 then ([$req[] | select(.vote >= 5)] | length) as $ok
          | {t: "\($ok)/\($req | length)", c: (if $ok == ($req | length) then "32" elif $ok > 0 then "33" else "2" end)}
        else ([.reviewers[]? | select(.vote >= 5)] | length) as $ok | {t: "\($ok)✓", c: (if $ok > 0 then "32" else "2" end)} end;
    def build: if .build == null then empty
      elif .build.status != "completed" then {t: "⟳", c: "33;1"}
      else {"succeeded": {t: "✔", c: "32"}, "failed": {t: "✘", c: "31;1"}, "partiallySucceeded": {t: "◑", c: "33"},
            "canceled": {t: "⊘", c: "2"}}[.build.result] // {t: "?", c: "2"} end;
    def rgb: "38;2;" + ([.[0:2], .[2:4], .[4:6]] | map(ascii_downcase | explode
      | map(if . >= 97 then . - 87 else . - 48 end) | .[0] * 16 + .[1] | tostring) | join(";"));
    .states as $states
    | ($worktrees | split("\n") | map(select(length > 0) | split("\t") | {key: .[0], value: .[1]}) | from_entries) as $wt
    | ($agents | split("\n") | map(select(length > 0) | split("\t") | {key: .[0], value: (.[2] // "")}) | from_entries) as $agent
    | (.prs | map({key: (.pullRequestId | tostring), value: .}) | from_entries) as $prs
    | {"Proposed": 0, "InProgress": 1, "Resolved": 2, "Completed": 3} as $rank
    | ($order | split("\n") | map(select(length > 0))) as $order
    | (.related | map({key: (.id | tostring), value: .fields}) | from_entries) as $rel
    | def category($f): first(($states[$f["System.WorkItemType"]] // [])[] | select(.name == $f["System.State"])).category // "-";
    [.items[] | .fields as $f
      | ($states[$f["System.WorkItemType"]] // []) as $s
      | (first($s[] | select(.name == $f["System.State"])) // {}) as $state
      | ($order | index($f["System.State"]) // (100 + ($rank[$state.category] // 9))) as $stateKey
      | [.relations[]? | select(.attributes.name == "Predecessor") | .url | split("/") | last] as $preds
      | [$preds[] | select($rel[.] == null or (category($rel[.]) | IN("Resolved", "Completed", "Removed") | not))] as $open
      | [.relations[]? | select(.attributes.name == "Pull Request") | .url | split("%2f") | last | $prs[.] // empty] as $linked
      | ($f["Microsoft.VSTS.Common.Priority"] // 99) as $pri
      | ([$linked[] | select(.status == "active" and (.isDraft | not))]) as $review
      | (if ($state.category // "") | IN("Resolved", "Completed", "Removed") then {}
         elif $f["System.State"] | IN("New", "ReOpened") then {act: true, text: "▶ triage", c: "33;1"}
         elif ($open | length) > 0 then {text: "⏸ #\($open[0])\(if ($open | length) > 1 then " +\(($open | length) - 1)" else "" end)", c: "2"}
         elif $f["System.State"] == "Blocked" then
           (if ($preds | length) > 0 then {act: true, text: "▶ unblocked", c: "32;1"} else {text: "⏸ blocked", c: "2"} end)
         elif any($review[]; any(.reviewers[]?; .vote == -5 or .vote == -10)) then {act: true, text: "▶ fix PR", c: "33;1"}
         elif any($linked[]; .status == "active" and .build.status == "completed" and .build.result == "failed") then {act: true, text: "▶ fix build", c: "31;1"}
         elif ($review | length) > 0 then {text: "⏳ review", c: "36"}
         elif $state.category == "Proposed" then {act: true, text: "▶ ready", c: "32;1"}
         else {act: true, text: "▶ doing", c: "36;1"} end) as $next
      | { key: [$stateKey, $pri, $f["System.CreatedDate"]],
          act: (if $next.act then "yes" else "no" end),
          next: (($next.text // "") | pad(13) | c($next.c // "0")),
          id, type: $f["System.WorkItemType"],
          url: "https://dev.azure.com/\($org)/_workitems/edit/\(.id)",
          pr: ($linked | map(select(.status == "active")) + $linked | first
               | if . then "\(.repository.webUrl)/pullrequest/\(.pullRequestId)" else "-" end),
          glyph: ({"InProgress": "▶", "Proposed": "○", "Resolved": "✓", "Completed": "✔"}[$state.category] // "·"),
          state: $f["System.State"], category: ($state.category // "-"), color: ($state.color // "b2b2b2"),
          title: $f["System.Title"],
          pri: (if $pri == 99 then "–" | c("2") else "P\($pri)" | c({"1": "31;1", "2": "33"}[$pri | tostring] // "2") end),
          wt: ((.id | tostring) as $i | if $wt | has($i) then "\ue0a0" | c("32") else " " end),
          left: ($f["Microsoft.VSTS.Scheduling.RemainingWork"] | if . == null then "–" else "\(hours)h" end),
          agent: ((.id | tostring) as $i | if $agent | has($i) then
            {"󰔠": "󰔠 working" | c("33"), "󰀪": "󰀪 waiting" | c("33;1"), "󰄴": "󰄴 done" | c("32")}[$agent[$i]] // "open"
            else "" end),
          # The PR (an active one first): state, required approvals, build.
          prs: (($linked | map(select(.status == "active")) + $linked | first) as $p
            | if $p == null then [] else
                (if $p.status == "completed" then [{t: "✓ merged", c: "35"}]
                 elif $p.status == "abandoned" then [{t: "✗ abandoned", c: "90"}]
                 else [(if $p.isDraft then {t: "○", c: "2"} else {t: "●", c: "36"} end), ($p | approvals), ($p | build)] end)
                + (if ($linked | length) > 1 then [{t: "+\(($linked | length) - 1)", c: "2"}] else [] end) end
            # Padded to 12 columns by the text, ignoring the escapes.
            | (map(.t) | join(" ") | length) as $w
            | (map(.t as $t | .c as $k | $t | c($k)) | join(" "))
              + " " * ([12 - $w, 0] | max)) }]
    | sort_by(.key)[]
    | (.color | rgb) as $rgb
    | [ .id, .url, .type, .pr, .category, .act,
        ([ (.glyph | c($rgb)) + " " + (.state | pad(9) | c($rgb)),
           .next,
           (.id | tostring | pad(6) | c("1")),
           .pri + "  ",
           (.type | pad(6) | c("2")),
           (.title | pad(48)),
           (.left | pad(4)),
           .wt + " ",
           .prs, .agent ] | join("  ")) ]
    | map(tostring) | join("\t")' "$tmp/items.json" >"$tmp/rows"

  mv "$tmp/items.json" "$items"
  swap_cache "$tmp/rows"
  chime
}

# Items nothing blocks the user on (the ▶ rows: field 6).
unblocked_count() { awk -F'\t' '$6 == "yes"' "$cache" 2>/dev/null | wc -l | tr -d ' '; }

# Play a sound when the ▶ count changes: Ping when an item becomes
# workable, Bottle when one stops (review-inbox uses Glass and Pop).
# macOS only (afplay).
chime() {
  local now before sound=Bottle
  now=$(unblocked_count)
  before=$(cat "$unblocked" 2>/dev/null || echo "$now")
  echo "$now" >"$unblocked"
  [ "$now" != "$before" ] && command -v afplay >/dev/null || return 0
  [ "$now" -lt "$before" ] || sound=Ping
  (afplay "/System/Library/Sounds/$sound.aiff" &) </dev/null >/dev/null 2>&1
}

# tmux status segment: the ▶ count, or nothing at 0. tmux runs it every
# status-interval, so it also rebuilds rows older than
# SPRINT_BOARD_STATUS_REFRESH seconds in the background: the count stays
# current while the board is closed, as long as a tmux server runs.
status() {
  local n age
  age=$(( $(date +%s) - $(stat -c %Y "$cache" 2>/dev/null || echo 0) ))
  if [ "$age" -ge "$SPRINT_BOARD_STATUS_REFRESH" ] &&
    ! { [ -s "$refreshing" ] && kill -0 "$(cat "$refreshing")" 2>/dev/null; }; then
    (nohup "$self" _rows </dev/null >/dev/null 2>&1 &)
  fi
  n=$(unblocked_count)
  [ "$n" -gt 0 ] || return 0
  # range=user|sprint: a click opens the board (tmux.conf binding).
  printf '#[range=user|sprint]#[fg=cyan,bold]▶ %s sprint #[default]#[norange]' "$n"
}

# One item from the last rows' JSON: no network, so moving the cursor
# stays instant.
preview() {
  [ -s "$items" ] || { echo "No rows yet"; return; }
  jq -r --argjson id "$1" '
    def c($code): "\u001b[\($code)m\(.)\u001b[0m";
    def dim: c("2");
    def h: c("1;4");
    def hours: if . == null then "–" elif . == floor then floor else . end;
    def text: gsub("<br\\s*/?>|</p>|</div>|</li>|</h[1-6]>"; "\n"; "i") | gsub("<li[^>]*>"; "• "; "i")
      | gsub("<[^>]+>"; "") | gsub("&nbsp;"; " ") | gsub("&lt;"; "<") | gsub("&gt;"; ">")
      | gsub("&quot;"; "\"") | gsub("&#39;"; "'\''") | gsub("&amp;"; "&")
      | split("\n") | map(sub("\\s+$"; "")) | map(select(length > 0));
    def vote: {"10": "✓" | c("32"), "5": "✓" | c("32"), "-5": "⏳" | c("33"), "-10": "✗" | c("31")}[tostring] // empty;
    def approvals: [.reviewers[]? | select(.isRequired)] as $req
      | if any(.reviewers[]?; .vote == -10) then {t: "✗", c: "31;1"}
        elif any(.reviewers[]?; .vote == -5) then {t: "↩", c: "33;1"}
        elif ($req | length) > 0 then ([$req[] | select(.vote >= 5)] | length) as $ok
          | {t: "\($ok)/\($req | length)", c: (if $ok == ($req | length) then "32" elif $ok > 0 then "33" else "2" end)}
        else ([.reviewers[]? | select(.vote >= 5)] | length) as $ok | {t: "\($ok)✓", c: (if $ok > 0 then "32" else "2" end)} end;
    def build: if .build == null then empty
      elif .build.status != "completed" then {t: "⟳", c: "33;1"}
      else {"succeeded": {t: "✔", c: "32"}, "failed": {t: "✘", c: "31;1"}, "partiallySucceeded": {t: "◑", c: "33"},
            "canceled": {t: "⊘", c: "2"}}[.build.result] // {t: "?", c: "2"} end;

    def linked($rels; $name): [$rels[] | select(.attributes.name == $name) | .url | split("/") | last];
    def status: if .status == "completed" then "merged" | c("35") elif .status == "abandoned" then "abandoned" | c("90")
      elif .isDraft then "draft" | c("2") else "active" | c("36") end;
    .states as $states
    | (.related | map({key: (.id | tostring), value: .fields}) | from_entries) as $rel
    | (.prs | map({key: (.pullRequestId | tostring), value: .}) | from_entries) as $prs
    | (.items[] | select(.id == $id)) as $wi | $wi.fields as $f
    | ($wi.relations // []) as $rels
    | ($f["System.Title"] | c("1")),
    "\($f["System.WorkItemType"]) · \($f["System.State"] | c("1")) · #\($id)\(if $f["Microsoft.VSTS.Common.Priority"] then " · P\($f["Microsoft.VSTS.Common.Priority"])" else "" end)",
    "\("Work" | dim)      \($f["Microsoft.VSTS.Scheduling.RemainingWork"] | hours)h left · \($f["Microsoft.VSTS.Scheduling.CompletedWork"] | hours)h done",
    (linked($rels; "Parent")[] | . as $p | "\("Parent" | dim)    #\($p) \($rel[$p]["System.Title"] // "?") \("(\($rel[$p]["System.State"] // "?"))" | dim)"),
    (if $f["System.Tags"] then "\("Tags" | dim)      \($f["System.Tags"])" else empty end),
    (linked($rels; "Predecessor") as $preds | if ($preds | length) > 0 then
      "", ("Predecessors (\($preds | length))" | h),
      ($preds[] | $rel[.] as $p
        | ($p["System.State"] // "?") as $st
        | (first(($states[$p["System.WorkItemType"] // ""] // [])[] | select(.name == $st)).category // "") as $cat
        | "  \($st | .[0:11] | . + " " * (11 - length) | if $cat | IN("Resolved", "Completed", "Removed") then c("32") else c("33;1") end)  #\(.)  \($p["System.Title"] // "?" | .[0:50])  \(($p["System.AssignedTo"].displayName // "unassigned") | dim)")
      else empty end),
    (linked($rels; "Child") as $kids | if ($kids | length) > 0 then
      "", ("Children (\($kids | length))" | h),
      ($kids[] | $rel[.] as $k
        | "  \(($k["System.State"] // "?") | .[0:11] | . + " " * (11 - length))  #\(.)  \($k["System.Title"] // "?" | .[0:50])  \(($k["System.AssignedTo"].displayName // "unassigned") | dim)\(if $k["Microsoft.VSTS.Scheduling.RemainingWork"] then  " · \($k["Microsoft.VSTS.Scheduling.RemainingWork"] | hours)h" | dim else "" end)")
      else empty end),
    ([$rels[] | select(.attributes.name == "Pull Request") | .url | split("%2f") | last | $prs[.] // empty] as $linked
      | if ($linked | length) > 0 then
        "", ("Pull requests" | h),
        ($linked[]
          | "  !\(.pullRequestId)  \(status)  \(.title | .[0:56])",
            (if .status == "active" then
              (approvals as $a | "    \("approvals" | dim) \($a.t | c($a.c))  \([.reviewers[]? | vote] | join(""))"),
              (.build as $b | if $b then (build as $s | "    \($b.definition.name | dim) \($s.t | c($s.c)) \(if $b.status == "completed" then $b.result else $b.status end) · \($b.queueTime[5:16] | sub("T"; " "))") else empty end)
            else empty end))
      else empty end),
    (($f["System.Description"] // $f["Microsoft.VSTS.TCM.ReproSteps"] // "") | text
      | if length > 0 then "", ("Description" | h), .[0:20][] else empty end),
    (($f["Microsoft.VSTS.Common.AcceptanceCriteria"] // "") | text
      | if length > 0 then "", ("Acceptance criteria" | h), .[0:15][] else empty end)
  ' "$items"

  local target
  worktrees | awk -F'\t' -v id="$1" '$1 == id {
    printf "\n\033[1;4mWorktree\033[0m\n  \033[36m%s\033[0m\n  \033[2m%s\033[0m\n", $3, $2 }'
  target=$(agent_target "$1")
  if [ -n "$target" ]; then
    printf '\n\033[1;4mAgent (%s)\033[0m\n' "$target"
    # -e keeps the agent's own colours; drop lines that are blank once
    # the escape codes are stripped.
    tmux capture-pane -p -e -t "$target" |
      awk '{ t = $0; gsub(/\033\[[0-9;:]*[A-Za-z]/, "", t); if (t ~ /[^[:space:]]/) print }' | tail -15
  fi
}

# enter: jump to the item's agent window, else open the work item.
focus() {
  local target
  target=$(agent_target "$1")
  if [ -n "$target" ]; then tmux switch-client -t "$target"; else open "$2"; fi
}

# a: jump to the item's agent, or start one in a new window `wi-<id>` of
# the current session. A failing claude keeps the window open with its
# exit status.
start_agent() {
  local id=$1 type=$2 target skill
  target=$(agent_target "$id")
  if [ -n "$target" ]; then
    tmux switch-client -t "$target"
    return
  fi
  case $type in
    Bug | "Escaped Defect") skill=/fix-bug-g ;;
    *) skill=/deliver-feature-g ;;
  esac
  tmux new-window -n "wi-$id" -c "$SPRINT_BOARD_REPO" \
    "claude --name wi-$id '$skill $id' || { s=\$?; printf '\\nclaude exited with status %s. Press Enter to close.\\n' \"\$s\"; read -r _; }"
}

# t: pick one of the type's states and set it. ADO's refusal (e.g. a
# field the state requires) stays on screen until a key.
set_state() {
  local id=$1 type=$2 current state
  current=$(jq -r --argjson id "$id" '.items[] | select(.id == $id) | .fields["System.State"]' "$items")
  state=$(states "$type" |
    jq -r --arg cur "$current" '.[] | select(.name != $cur and .category != "Removed") | "\(.name)\t\(.category)"' |
    fzf --delimiter='\t' --accept-nth=1 --no-sort --layout=reverse --prompt="#$id $current → ") || return 0
  if ! jq -n --arg s "$state" '[{op: "add", path: "/fields/System.State", value: $s}]' |
    ado_patch "$api/_apis/wit/workitems/$id?api-version=7.1" >/dev/null; then
    printf '\033[31m#%s → %s failed\033[0m (any key) ' "$id" "$state"
    read -rsn1
  fi
}

# e: edit Remaining and Completed Work; an empty answer keeps the value.
edit_work() {
  local id=$1 rem done_ new_rem new_done patch
  read -r rem done_ < <(jq -r --argjson id "$id" '.items[] | select(.id == $id) | .fields
    | [.["Microsoft.VSTS.Scheduling.RemainingWork"], .["Microsoft.VSTS.Scheduling.CompletedWork"]]
    | map(if . == null then "-" elif . == floor then floor else . end) | @tsv' "$items")
  printf '\033[1m#%s\033[0m %s\n' "$id" "$(jq -r --argjson id "$id" '.items[] | select(.id == $id) | .fields["System.Title"]' "$items")"
  read -rp "Remaining hours [$rem]: " new_rem
  read -rp "Completed hours [$done_]: " new_done
  patch=$(jq -n --arg rem "$new_rem" --arg completed "$new_done" '
    def num: test("^[0-9]+([.][0-9]+)?$");
    if ($rem | length > 0 and (num | not)) or ($completed | length > 0 and (num | not)) then error("hours must be numbers")
    else [ (if $rem | length > 0 then {op: "add", path: "/fields/Microsoft.VSTS.Scheduling.RemainingWork", value: ($rem | tonumber)} else empty end),
           (if $completed | length > 0 then {op: "add", path: "/fields/Microsoft.VSTS.Scheduling.CompletedWork", value: ($completed | tonumber)} else empty end) ] end' 2>&1) || {
    printf '\033[31m%s\033[0m (any key) ' "${patch##*: }"; read -rsn1; return 0; }
  [ "$patch" != "[]" ] || return 0
  if ! ado_patch "$api/_apis/wit/workitems/$id?api-version=7.1" <<<"$patch" >/dev/null; then
    printf '\033[31m#%s: hours not saved\033[0m (any key) ' "$id"
    read -rsn1
  fi
}

# Normal mode's single-key actions.
keys=j,k,g,G,d,u,q,o,p,t,e,a,r,v,/

tui() {
  mkdir -p "$state_dir"
  dashboard_fzf \
    'j/k move · g/G top/bottom · ^d/^u half page · / search · enter agent or item · o work item · p PR · a start agent · t state · e hours · r refresh · v preview · q quit' \
    "execute-silent($self _focus {1} {2})+abort" \
    --with-nth=7 \
    --bind "o:execute-silent(open {2})" \
    --bind "a:execute-silent($self _agent {1} {3})+abort" \
    --bind "p:execute-silent($self _open {4})" \
    --bind "t:execute($self _state {1} {3})+execute-silent($self _refresh \$FZF_PORT >/dev/null 2>&1 &)" \
    --bind "e:execute($self _work {1})+execute-silent($self _refresh \$FZF_PORT >/dev/null 2>&1 &)"
}

case ${1:-} in
  "") tui ;;
  rows) rows ;;
  header) header ;;
  status) status ;;
  _rows) echo $$ >"$refreshing"; rows || true; rm -f "$refreshing" ;;
  preview) preview "${2:?}" ;;
  _pr) pr_with_build "${2:?}" >"${3:?}/$2.json" 2>/dev/null || rm -f "$3/$2.json" ;;
  _open) open_urls "${2:?}" ;;
  _state) set_state "${2:?}" "${3:?}" ;;
  _work) edit_work "${2:?}" ;;
  _focus) focus "${2:?}" "${3:?}" ;;
  _agent) start_agent "${2:?}" "${3:?}" ;;
  _ticker) ticker "${2:?}" ;;
  _refresh) refresh "${2:?}" || true ;;
  _normal) normal_mode "${2:?}" ;;
  *) echo "usage: sprint-board [rows|header|preview <id>]" >&2; exit 2 ;;
esac
