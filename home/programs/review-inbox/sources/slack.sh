# Review requests from Slack: messages from others, within
# REVIEW_INBOX_MAX_AGE_DAYS, that link an ADO pull request and either sit
# in a DM / group DM or mention the user. PRs no longer waiting for the
# user's vote (merged, abandoned, already voted) are dropped.
# Prints the review-inbox source contract: <prId> TAB <prUrl> TAB <slackLink>.
#
# Needs the search:read scope on SLACK_MCP_XOXP_TOKEN.

source ~/.secrets 2>/dev/null || true
: "${SLACK_MCP_XOXP_TOKEN:?SLACK_MCP_XOXP_TOKEN is not set (expected in ~/.secrets)}"
: "${ADO_PAT:?ADO_PAT is not set (expected in ~/.secrets)}"

slack() { curl -fsS -H "Authorization: Bearer $SLACK_MCP_XOXP_TOKEN" "$@"; }
ado() { curl -fsS -H "Authorization: Basic $(printf ':%s' "$ADO_PAT" | base64 -w 0)" "$1"; }

me=$(slack https://slack.com/api/auth.test | jq -r .user_id)
after=$(date -d "-$((REVIEW_INBOX_MAX_AGE_DAYS + 1)) days" +%F)

# Newest first; one page of 100 covers a few days of PR links.
result=$(slack -G https://slack.com/api/search.messages \
  --data-urlencode "query=pullrequest after:$after" \
  --data-urlencode sort=timestamp --data-urlencode count=100)

if [ "$(jq -r .ok <<<"$result")" != true ]; then
  echo "review-inbox: Slack search failed: $(jq -r .error <<<"$result")" >&2
  exit 0
fi

# <prId> TAB <prUrl> TAB <permalink>, oldest message first so the newest
# request for a PR wins when the inbox dedups.
requests=$(jq -r --arg me "$me" '
  .messages.matches
  | reverse[]
  | select(.user != $me)
  | select(.channel.is_im or .channel.is_mpim or (.text | contains("<@\($me)")))
  | . as $m
  | .text
  | [scan("https://dev\\.azure\\.com/[^/|>]+/[^/|>]+/_git/[^/|>]+/pullrequest/([0-9]+)")] as $ids
  | [scan("https://dev\\.azure\\.com/[^|>]+/pullrequest/[0-9]+")] as $urls
  | range(0; $urls | length) as $i
  | [$ids[$i][0], $urls[$i], $m.permalink]
  | @tsv' <<<"$result" | awk -F'\t' '{ last[$1] = $0 } END { for (id in last) print last[id] }')

[ -n "$requests" ] || exit 0

ado_me=$(ado "https://dev.azure.com/$REVIEW_INBOX_ADO_ORG/_apis/connectionData" | jq -r .authenticatedUser.id)

while IFS=$'\t' read -r id url permalink; do
  pending=$(ado "https://dev.azure.com/$REVIEW_INBOX_ADO_ORG/_apis/git/pullrequests/$id?api-version=7.1" |
    jq -r --arg me "$ado_me" '
      .status == "active" and .createdBy.id != $me
      and (([.reviewers[]? | select(.id == $me) | .vote] | first // 0) == 0)') || continue
  if [ "$pending" = true ]; then
    printf '%s\t%s\t%s\n' "$id" "$url" "$permalink"
  fi
done <<<"$requests"
