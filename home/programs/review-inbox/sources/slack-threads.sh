# "Fixes addressed" follow-ups from Slack threads: a reply by the thread's
# author after the user's last reply, in a review thread from the last
# REVIEW_INBOX_FOLLOW_UP_DAYS. /submit-review-g replies in the request's
# thread on every round, so the author's next reply there marks a new
# round. Watched threads:
#   - the Slack requests review-inbox opened (prs.tsv; channels:history)
#   - the threads later requests or follow-ups came from (events.tsv)
#   - thread replies of the user that link a PR (needs search:read)
# Follow-ups for PRs that are closed or that the user approved are dropped.
# Prints the review-inbox source contract:
#   <prId> TAB <prUrl> TAB <slackLink> TAB fixes TAB <eventKey>

source ~/.secrets 2>/dev/null || true
: "${SLACK_MCP_XOXP_TOKEN:?SLACK_MCP_XOXP_TOKEN is not set (expected in ~/.secrets)}"
: "${ADO_PAT:?ADO_PAT is not set (expected in ~/.secrets)}"

slack() { curl -fsS -H "Authorization: Bearer $SLACK_MCP_XOXP_TOKEN" "$@"; }

identity=$(slack https://slack.com/api/auth.test)
me=$(jq -r .user_id <<<"$identity")
workspace=$(jq -r .url <<<"$identity")
since=$(lookback $((REVIEW_INBOX_FOLLOW_UP_DAYS * 86400)))

# <prId> TAB <channel> TAB <threadTs> for every watched thread.
threads() {
  # prs.tsv: prId, sid, source, epoch, link. events.tsv: prId, key, epoch,
  # action; a link key is a thread a request or follow-up came from.
  local state=$REVIEW_INBOX_STATE_DIR
  touch "$state/prs.tsv" "$state/events.tsv"
  awk -F'\t' -v OFS='\t' -v since="$since" '
    FILENAME ~ /prs\.tsv$/ { at = $4; link = $5 }
    FILENAME ~ /events\.tsv$/ { at = $3; link = $2 }
    at >= since && match(link, /\/archives\/[A-Z0-9]+\/p[0-9]+/) {
      split(substr(link, RSTART, RLENGTH), p, "/")
      ts = substr(p[4], 2)
      root = (link ~ /thread_ts=/) ? gensub(/.*thread_ts=([0-9.]+).*/, "\\1", 1, link) \
        : substr(ts, 1, length(ts) - 6) "." substr(ts, length(ts) - 5)
      print $1, p[3], root
    }' "$state/prs.tsv" "$state/events.tsv"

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

me_ado=$(ado_me)

threads | awk -F'\t' 'NF == 3 && !seen[$2 FS $3]++' |
  while IFS=$'\t' read -r id channel root; do
    reply=$(author_reply "$channel" "$root") || continue
    [ -n "$reply" ] || continue
    url=$(ado "https://dev.azure.com/$REVIEW_INBOX_ADO_ORG/_apis/git/pullrequests/$id?api-version=7.1" |
      jq -r --arg me "$me_ado" '
        ([.reviewers[]? | select(.id == $me) | .vote] | first // 0) as $vote
        | select(.status == "active" and .createdBy.id != $me and $vote != 10)
        | "https://dev.azure.com/\(.repository.project.name)/_git/\(.repository.name)/pullrequest/\(.pullRequestId)"') || continue
    [ -n "$url" ] || continue
    url=${url/https:\/\/dev.azure.com\//https://dev.azure.com/$REVIEW_INBOX_ADO_ORG/}
    link="${workspace}archives/$channel/p${reply/./}?thread_ts=$root&cid=$channel"
    printf '%s\t%s\t%s\tfixes\tslack-reply:%s:%s\n' "$id" "$url" "$link" "$channel" "$reply"
  done
