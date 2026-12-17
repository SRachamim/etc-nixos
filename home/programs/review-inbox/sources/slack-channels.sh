# Review requests posted in team channels: PR links in
# REVIEW_INBOX_SLACK_CHANNELS from REVIEW_INBOX_MAX_AGE_DAYS before the
# last successful poll (lookback), sent by others, for active PRs that
# require REVIEW_INBOX_REQUIRED_TEAM (an ADO reviewer group the user
# reviews for) and still wait for the user's vote.
# Replies in the threads of PR posts from the last
# REVIEW_INBOX_FOLLOW_UP_DAYS count whatever team the PR requires, unless
# the PR is closed or the user approved it (needs conversations.replies):
#   - a reply that mentions the user is a `fixes` event keyed by its
#     link: it opens a review of an untracked PR, and follows up in the
#     conversation of a tracked one ("@you fixed, another look?"); the
#     mention that opened a review keeps its key, so it never repeats,
#     and one the user replied to after is answered already
#   - the poster's reply after the user's last reply ("please review
#     again") is a `fixes` follow-up (eventKey slack-reply:<ch>:<ts>, as
#     slack-threads prints it)
# PRs the team already approved through another member (team vote >= 5)
# are dropped; those someone in REVIEW_INBOX_SKIP_REVIEWED_BY voted on or
# merged, while the user didn't comment, come out as `addressed`
# (eventKey: that reviewer) and are never reviewed. Reads channel history, so it needs channels:history and
# groups:history, not search:read.
# Prints the review-inbox source contract:
#   <prId> TAB <prUrl> TAB <slackLink> TAB <kind> TAB <eventKey>

source ~/.secrets 2>/dev/null || true
: "${SLACK_MCP_XOXP_TOKEN:?SLACK_MCP_XOXP_TOKEN is not set (expected in ~/.secrets)}"
: "${ADO_PAT:?ADO_PAT is not set (expected in ~/.secrets)}"

slack() { curl -fsS -H "Authorization: Bearer $SLACK_MCP_XOXP_TOKEN" "$@"; }

identity=$(slack https://slack.com/api/auth.test)
me=$(jq -r .user_id <<<"$identity")
workspace=$(jq -r .url <<<"$identity")
oldest=$(lookback $((REVIEW_INBOX_MAX_AGE_DAYS * 86400)))
threads_oldest=$(lookback $((REVIEW_INBOX_FOLLOW_UP_DAYS * 86400)))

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

# [ids, urls] of the PR links in a message's text.
pr_links='def links: .text | [
  ([scan("https://dev\\.azure\\.com/[^/|>]+/[^/|>]+/_git/[^/|>]+/pullrequest/([0-9]+)")] | map(.[0])),
  [scan("https://dev\\.azure\\.com/[^|>]+/pullrequest/[0-9]+")]];'

# <prId> TAB <prUrl> TAB <permalink> TAB post|mention|reply:<ch>:<ts>,
# oldest message first so the newest post or reply about a PR wins.
requests=$(
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    id=$(awk -F'\t' -v n="$name" '$2 == n { print $1; exit }' <<<"$channels")
    if [ -z "$id" ]; then
      echo "review-inbox: not a member of Slack channel #$name" >&2
      continue
    fi
    history=$(slack_history "$id" "$((oldest < threads_oldest ? oldest : threads_oldest))")
    jq -r --arg me "$me" --arg ch "$id" --arg ws "$workspace" --argjson oldest "$oldest" "$pr_links"'
      .messages[]? | select(.user != $me and (.ts | tonumber) >= $oldest) | . as $m
      | links as [$ids, $urls]
      | range(0; $urls | length) as $i
      | [($m.ts | tonumber), $ids[$i], $urls[$i], "\($ws)archives/\($ch)/p\($m.ts | sub("\\."; ""))", "post"]
      | @tsv' <<<"$history"
    # Mentions of the user, and the poster's replies to the user, in the
    # threads of PR posts.
    jq -r --argjson oldest "$oldest" '.messages[]? | select(.text | test("pullrequest/[0-9]"))
      | select((.latest_reply // "0" | tonumber) >= $oldest) | .ts' <<<"$history" |
      while read -r root; do
        slack -G https://slack.com/api/conversations.replies \
          --data-urlencode "channel=$id" --data-urlencode "ts=$root" --data-urlencode limit=200 |
          jq -r --arg me "$me" --arg ch "$id" --arg ws "$workspace" --argjson oldest "$oldest" "$pr_links"'
            .messages as $all | $all[0] as $post | ($post | links) as [$ids, $urls]
            | ([$all[] | select(.user == $me) | .ts | tonumber] | max // 0) as $mine
            | [$all[1:][] | select(.user != $me and (.ts | tonumber) >= $oldest)] as $new
            | ( ($new[] | select((.text | contains("<@\($me)>")) and (.ts | tonumber) > $mine) | [., "mention"]),
                ([$new[] | select($mine > 0 and $post.user != $me and .user == $post.user and (.ts | tonumber) > $mine)]
                 | last // empty | [., "reply:\($ch):\(.ts)"]) ) as [$m, $via]
            | range(0; $urls | length) as $i
            | [($m.ts | tonumber), $ids[$i], $urls[$i],
               "\($ws)archives/\($ch)/p\($m.ts | sub("\\."; ""))?thread_ts=\($post.ts)&cid=\($ch)", $via]
            | @tsv' || true
      done
  done <<<"$REVIEW_INBOX_SLACK_CHANNELS" |
    sort -t$'\t' -k1,1n -k5,5 | cut -f2- |
    awk -F'\t' '{ last[$1] = $0 } END { for (id in last) print last[id] }'
)

[ -n "$requests" ] || exit 0

me_ado=$(ado_me)

while IFS=$'\t' read -r id url permalink via; do
  pr=$(ado "https://dev.azure.com/$REVIEW_INBOX_ADO_ORG/_apis/git/pullrequests/$id?api-version=7.1") || continue
  by=$(handled_by_other <<<"$pr")
  wanted=$(jq -r --arg me "$me_ado" --arg via "$via" --arg team "$REVIEW_INBOX_REQUIRED_TEAM" --arg by "$by" '
      ([.reviewers[]? | select(.id == $me) | .vote] | first // 0) as $vote
      | [.reviewers[]? | select((.displayName | split("\\") | last) == $team and .isRequired)] as $teams
      | if .createdBy.id == $me then "no"
        elif $via != "post" then (if .status != "active" or $vote == 10 then "no"
          elif $via == "mention" then "mention" else "fixes" end)
        elif $vote != 0 or ($teams | length) == 0 then "no"
        elif $by != "" then "addressed:\($by)"
        elif .status == "active" and (.isDraft | not) and ($teams | all(.vote < 5)) then "yes"
        else "no" end' <<<"$pr") || continue
  case $wanted in
    yes) printf '%s\t%s\t%s\treview\t%s\n' "$id" "$url" "$permalink" "$permalink" ;;
    mention) printf '%s\t%s\t%s\tfixes\t%s\n' "$id" "$url" "$permalink" "$permalink" ;;
    fixes) printf '%s\t%s\t%s\tfixes\tslack-%s\n' "$id" "$url" "$permalink" "$via" ;;
    addressed:*) printf '%s\t%s\t%s\taddressed\t%s\n' "$id" "$url" "$permalink" "${wanted#addressed:}" ;;
  esac
done <<<"$requests"
