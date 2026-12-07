# "Fixes addressed" follow-ups from Slack threads: a reply by the thread's
# author after the user's last reply, in a review thread from the last
# REVIEW_INBOX_FOLLOW_UP_DAYS. /submit-review-g replies in the request's
# thread on every round, so the author's next reply there marks a new
# round. Watched threads:
#   - the Slack requests review-inbox opened (prs.tsv; channels:history)
#   - thread replies of the user that link a PR (needs search:read)
# Follow-ups for PRs that are closed or that the user approved are dropped.
# Prints the review-inbox source contract:
#   <prId> TAB <prUrl> TAB <slackLink> TAB fixes TAB <eventKey>

source ~/.secrets 2>/dev/null || true
: "${SLACK_MCP_XOXP_TOKEN:?SLACK_MCP_XOXP_TOKEN is not set (expected in ~/.secrets)}"
: "${ADO_PAT:?ADO_PAT is not set (expected in ~/.secrets)}"

slack() { curl -fsS -H "Authorization: Bearer $SLACK_MCP_XOXP_TOKEN" "$@"; }
ado() { curl -fsS -H "Authorization: Basic $(printf ':%s' "$ADO_PAT" | base64 -w 0)" "$1"; }

identity=$(slack https://slack.com/api/auth.test)
me=$(jq -r .user_id <<<"$identity")
workspace=$(jq -r .url <<<"$identity")
since=$(($(date +%s) - REVIEW_INBOX_FOLLOW_UP_DAYS * 86400))

# <prId> TAB <channel> TAB <threadTs> for every watched thread.
threads() {
  local prs=$REVIEW_INBOX_STATE_DIR/prs.tsv
  if [ -s "$prs" ]; then
    awk -F'\t' -v OFS='\t' -v since="$since" '
      $4 >= since && match($5, /\/archives\/[A-Z0-9]+\/p[0-9]+/) {
        split(substr($5, RSTART, RLENGTH), p, "/")
        ts = substr(p[4], 2)
        root = ($5 ~ /thread_ts=/) ? gensub(/.*thread_ts=([0-9.]+).*/, "\\1", 1, $5) \
          : substr(ts, 1, length(ts) - 6) "." substr(ts, length(ts) - 5)
        print $1, p[3], root
      }' "$prs"
  fi

  local result
  result=$(slack -G https://slack.com/api/search.messages \
    --data-urlencode "query=from:<@$me> pullrequest after:$(date -d "@$since" +%F)" \
    --data-urlencode sort=timestamp --data-urlencode count=100)
  if [ "$(jq -r .ok <<<"$result")" != true ]; then
    echo "review-inbox: Slack search failed: $(jq -r .error <<<"$result")" >&2
    return 0
  fi
  jq -r '
    .messages.matches[]
    | select(.permalink | test("thread_ts="))
    | (.text | [scan("_git/[^/|>]+/pullrequest/([0-9]+)")] | first // empty | .[0]) as $id
    | [$id, .channel.id, (.permalink | capture("thread_ts=(?<ts>[0-9.]+)").ts)]
    | @tsv' <<<"$result"
}

# The thread author's newest reply after the user's last reply, if any.
author_reply() {
  slack -G https://slack.com/api/conversations.replies \
    --data-urlencode "channel=$1" --data-urlencode "ts=$2" --data-urlencode limit=200 |
    jq -r --arg me "$me" '
      select(.ok) | .messages as $m | $m[0].user as $author
      | ([$m[] | select(.user == $me) | .ts | tonumber] | max // 0) as $mine
      | select($mine > 0 and $author != $me)
      | [$m[1:][] | select(.user == $author and (.ts | tonumber) > $mine)]
      | last // empty | .ts'
}

ado_me=$(ado "https://dev.azure.com/$REVIEW_INBOX_ADO_ORG/_apis/connectionData" | jq -r .authenticatedUser.id)

threads | awk -F'\t' 'NF == 3 && !seen[$2 FS $3]++' |
  while IFS=$'\t' read -r id channel root; do
    reply=$(author_reply "$channel" "$root") || continue
    [ -n "$reply" ] || continue
    url=$(ado "https://dev.azure.com/$REVIEW_INBOX_ADO_ORG/_apis/git/pullrequests/$id?api-version=7.1" |
      jq -r --arg me "$ado_me" '
        ([.reviewers[]? | select(.id == $me) | .vote] | first // 0) as $vote
        | select(.status == "active" and .createdBy.id != $me and $vote != 10)
        | "https://dev.azure.com/\(.repository.project.name)/_git/\(.repository.name)/pullrequest/\(.pullRequestId)"') || continue
    [ -n "$url" ] || continue
    url=${url/https:\/\/dev.azure.com\//https://dev.azure.com/$REVIEW_INBOX_ADO_ORG/}
    link="${workspace}archives/$channel/p${reply/./}?thread_ts=$root&cid=$channel"
    printf '%s\t%s\t%s\tfixes\tslack-reply:%s:%s\n' "$id" "$url" "$link" "$channel" "$reply"
  done
