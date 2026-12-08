# Review requests and "fixes addressed" follow-ups from Slack: messages
# from others, within REVIEW_INBOX_MAX_AGE_DAYS, that link an ADO pull
# request and either sit in a DM / group DM or mention the user.
# A message that says the feedback was handled (fixed, addressed,
# re-review, ...) is a `fixes` event; any other is a `review` request.
# Requests for PRs no longer waiting for the user's vote, and follow-ups
# for PRs that are closed or that the user approved, are dropped. Requests
# that someone in REVIEW_INBOX_SKIP_REVIEWED_BY already voted on or merged,
# while the user neither voted nor commented, come out as `addressed`
# (eventKey: that reviewer) and are never reviewed.
# Prints the review-inbox source contract:
#   <prId> TAB <prUrl> TAB <slackLink> TAB <kind> TAB <eventKey>
#
# Needs the search:read scope on SLACK_MCP_XOXP_TOKEN.

source ~/.secrets 2>/dev/null || true
: "${SLACK_MCP_XOXP_TOKEN:?SLACK_MCP_XOXP_TOKEN is not set (expected in ~/.secrets)}"
: "${ADO_PAT:?ADO_PAT is not set (expected in ~/.secrets)}"

slack() { curl -fsS -H "Authorization: Bearer $SLACK_MCP_XOXP_TOKEN" "$@"; }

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

# <prId> TAB <prUrl> TAB <permalink> TAB <kind>, one line per PR and kind:
# the newest message wins.
requests=$(jq -r --arg me "$me" '
  def addressed: test("\\b(fix(ed|es)?|address(ed)?|resolv(ed)?|updat(ed)?|push(ed)?|appl(y|ied)|re-?review|another look|look again|ready again)\\b"; "i");
  .messages.matches
  | reverse[]
  | select(.user != $me)
  | select(.channel.is_im or .channel.is_mpim or (.text | contains("<@\($me)")))
  | . as $m
  | (if .text | addressed then "fixes" else "review" end) as $kind
  | .text
  | [scan("https://dev\\.azure\\.com/[^/|>]+/[^/|>]+/_git/[^/|>]+/pullrequest/([0-9]+)")] as $ids
  | [scan("https://dev\\.azure\\.com/[^|>]+/pullrequest/[0-9]+")] as $urls
  | range(0; $urls | length) as $i
  | [$ids[$i][0], $urls[$i], $m.permalink, $kind]
  | @tsv' <<<"$result" |
  awk -F'\t' '{ last[$1 FS $4] = $0 } END { for (k in last) print last[k] }')

[ -n "$requests" ] || exit 0

me_ado=$(ado_me)

while IFS=$'\t' read -r id url permalink kind; do
  pr=$(ado "https://dev.azure.com/$REVIEW_INBOX_ADO_ORG/_apis/git/pullrequests/$id?api-version=7.1") || continue
  by=$(handled_by_other <<<"$pr")
  wanted=$(jq -r --arg me "$me_ado" --arg kind "$kind" --arg by "$by" '
      ([.reviewers[]? | select(.id == $me) | .vote] | first // 0) as $vote
      | if .createdBy.id == $me then "no"
        elif $kind == "review" and $by != "" then "addressed:\($by)"
        elif .status == "active" and (if $kind == "review" then $vote == 0 else $vote != 10 end) then "yes"
        else "no" end' <<<"$pr") || continue
  case $wanted in
    yes) printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$url" "$permalink" "$kind" "$permalink" ;;
    addressed:*) printf '%s\t%s\t%s\taddressed\t%s\n' "$id" "$url" "$permalink" "${wanted#addressed:}" ;;
  esac
done <<<"$requests"
