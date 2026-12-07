# Review requests posted in team channels: PR links in
# REVIEW_INBOX_SLACK_CHANNELS from the last REVIEW_INBOX_MAX_AGE_DAYS, sent
# by others, for active PRs that require REVIEW_INBOX_REQUIRED_TEAM (an ADO
# reviewer group the user reviews for) and still wait for the user's vote.
# PRs the team already approved through another member (team vote >= 5)
# are dropped; those someone in REVIEW_INBOX_SKIP_REVIEWED_BY voted on or
# merged come out as `addressed` (eventKey: that reviewer) to be listed,
# not reviewed. Reads channel history, so it needs channels:history and
# groups:history, not search:read.
# Prints the review-inbox source contract:
#   <prId> TAB <prUrl> TAB <slackLink> TAB review TAB <slackLink>

source ~/.secrets 2>/dev/null || true
: "${SLACK_MCP_XOXP_TOKEN:?SLACK_MCP_XOXP_TOKEN is not set (expected in ~/.secrets)}"
: "${ADO_PAT:?ADO_PAT is not set (expected in ~/.secrets)}"

slack() { curl -fsS -H "Authorization: Bearer $SLACK_MCP_XOXP_TOKEN" "$@"; }
ado() { curl -fsS -H "Authorization: Basic $(printf ':%s' "$ADO_PAT" | base64 -w 0)" "$1"; }

identity=$(slack https://slack.com/api/auth.test)
me=$(jq -r .user_id <<<"$identity")
workspace=$(jq -r .url <<<"$identity")
oldest=$(($(date +%s) - REVIEW_INBOX_MAX_AGE_DAYS * 86400))

# id TAB name of every channel the user is in.
member_channels() {
  local cursor="" page
  while :; do
    page=$(slack -G https://slack.com/api/users.conversations \
      --data-urlencode types=public_channel,private_channel --data-urlencode exclude_archived=true \
      --data-urlencode limit=1000 --data-urlencode "cursor=$cursor")
    jq -r '.channels[]? | "\(.id)\t\(.name)"' <<<"$page"
    cursor=$(jq -r '.response_metadata.next_cursor // ""' <<<"$page")
    [ -n "$cursor" ] || break
  done
}

channels=$(member_channels)

# <prId> TAB <prUrl> TAB <permalink>, oldest message first so the newest
# post about a PR wins.
requests=$(
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    id=$(awk -F'\t' -v n="$name" '$2 == n { print $1; exit }' <<<"$channels")
    if [ -z "$id" ]; then
      echo "review-inbox: not a member of Slack channel #$name" >&2
      continue
    fi
    slack -G https://slack.com/api/conversations.history \
      --data-urlencode "channel=$id" --data-urlencode "oldest=$oldest" --data-urlencode limit=200 |
      jq -r --arg me "$me" --arg ch "$id" --arg ws "$workspace" '
        .messages[]? | select(.user != $me) | . as $m
        | .text
        | [scan("https://dev\\.azure\\.com/[^/|>]+/[^/|>]+/_git/[^/|>]+/pullrequest/([0-9]+)")] as $ids
        | [scan("https://dev\\.azure\\.com/[^|>]+/pullrequest/[0-9]+")] as $urls
        | range(0; $urls | length) as $i
        | [($m.ts | tonumber), $ids[$i][0], $urls[$i], "\($ws)archives/\($ch)/p\($m.ts | sub("\\."; ""))"]
        | @tsv'
  done <<<"$REVIEW_INBOX_SLACK_CHANNELS" |
    sort -t$'\t' -k1,1n | cut -f2- |
    awk -F'\t' '{ last[$1] = $0 } END { for (id in last) print last[id] }'
)

[ -n "$requests" ] || exit 0

ado_me=$(ado "https://dev.azure.com/$REVIEW_INBOX_ADO_ORG/_apis/connectionData" | jq -r .authenticatedUser.id)

while IFS=$'\t' read -r id url permalink; do
  wanted=$(ado "https://dev.azure.com/$REVIEW_INBOX_ADO_ORG/_apis/git/pullrequests/$id?api-version=7.1" |
    jq -r --arg me "$ado_me" --arg team "$REVIEW_INBOX_REQUIRED_TEAM" --arg skip "$REVIEW_INBOX_SKIP_REVIEWED_BY" '
      ([.reviewers[]? | select(.id == $me) | .vote] | first // 0) as $vote
      | [.reviewers[]? | select((.displayName | split("\\") | last) == $team and .isRequired)] as $teams
      | ($skip | split("\n") | map(select(length > 0))) as $names
      | ([.reviewers[]? | select(.vote != 0 and (.displayName as $n | $names | index($n))) | .displayName]
         + (if .status == "completed" and (.closedBy.displayName as $n | $names | index($n))
            then [.closedBy.displayName] else [] end)) as $by
      | if .createdBy.id == $me or $vote != 0 or ($teams | length) == 0 then "no"
        elif ($by | length) > 0 then "addressed:\($by[0])"
        elif .status == "active" and (.isDraft | not) and ($teams | all(.vote < 5)) then "yes"
        else "no" end') || continue
  case $wanted in
    yes) printf '%s\t%s\t%s\treview\t%s\n' "$id" "$url" "$permalink" "$permalink" ;;
    addressed:*) printf '%s\t%s\t%s\taddressed\t%s\n' "$id" "$url" "$permalink" "${wanted#addressed:}" ;;
  esac
done <<<"$requests"
