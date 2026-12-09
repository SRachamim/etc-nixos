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
# Finds the messages with Slack search (search:read scope). Without that
# scope it reads DMs instead: for every author of an active PR created in
# the window or waiting for the user's review, the user's DM with that
# author. That misses group DMs, mentions, and requests sent by someone
# other than the PR's author.

source ~/.secrets 2>/dev/null || true
: "${SLACK_MCP_XOXP_TOKEN:?SLACK_MCP_XOXP_TOKEN is not set (expected in ~/.secrets)}"
: "${ADO_PAT:?ADO_PAT is not set (expected in ~/.secrets)}"

slack() { curl -fsS -H "Authorization: Bearer $SLACK_MCP_XOXP_TOKEN" "$@"; }

identity=$(slack https://slack.com/api/auth.test)
me=$(jq -r .user_id <<<"$identity")
workspace=$(jq -r .url <<<"$identity")
after=$(date -d "-$((REVIEW_INBOX_MAX_AGE_DAYS + 1)) days" +%F)
oldest=$(($(date +%s) - REVIEW_INBOX_MAX_AGE_DAYS * 86400))
me_ado=$(ado_me)

# Search-result-shaped JSON ({messages: {matches: [...]}}) of the PR links
# in the user's DMs with PR authors; see the header.
dm_messages() {
  local users=${REVIEW_INBOX_STATE_DIR:-$HOME/.local/state/review-inbox}/slack-users.tsv
  local authors ims cursor page name channel
  # Slack users (id, handle, real name), refreshed daily: authors are
  # matched by e-mail local part to handle, else by name.
  if [ ! -s "$users" ] || [ -n "$(find "$users" -mmin +1440)" ]; then
    mkdir -p "${users%/*}"
    cursor=""
    : >"$users.tmp"
    while :; do
      page=$(slack -G https://slack.com/api/users.list --data-urlencode limit=1000 --data-urlencode "cursor=$cursor") || break
      jq -r '.members[]? | select(.deleted | not) | [.id, .name, (.real_name // .profile.real_name // "")] | @tsv' <<<"$page" >>"$users.tmp"
      cursor=$(jq -r '.response_metadata.next_cursor // ""' <<<"$page")
      [ -n "$cursor" ] || break
    done
    [ -s "$users.tmp" ] && mv "$users.tmp" "$users"
  fi
  # Authors (e-mail local part TAB display name) of active PRs created in
  # the window, or naming the user as a reviewer.
  authors=$( {
    ado "https://dev.azure.com/$REVIEW_INBOX_ADO_ORG/_apis/git/pullrequests?searchCriteria.status=active&searchCriteria.queryTimeRangeType=created&searchCriteria.minTime=$(date -u -d "@$oldest" +%FT%TZ)&\$top=1000&api-version=7.1"
    ado "https://dev.azure.com/$REVIEW_INBOX_ADO_ORG/_apis/git/pullrequests?searchCriteria.status=active&searchCriteria.reviewerId=$me_ado&\$top=1000&api-version=7.1"
  } | jq -r --arg me "$me_ado" '.value[] | select(.createdBy.id != $me) | .createdBy | [(.uniqueName | split("@")[0] | ascii_downcase), (.displayName | ascii_downcase)] | @tsv' | sort -u)
  ims=$(slack -G https://slack.com/api/users.conversations --data-urlencode types=im --data-urlencode limit=1000 |
    jq -r '.channels[]? | [.user, .id] | @tsv')
  # DM channel of each author.
  awk -F'\t' -v OFS='\t' '
    FILENAME == ARGV[1] { byhandle[tolower($2)] = $1; byname[tolower($3)] = $1; next }
    FILENAME == ARGV[2] { im[$1] = $2; next }
    { u = ($1 in byhandle) ? byhandle[$1] : byname[$2]; if (u != "" && (u in im)) print im[u] }
  ' "$users" <(printf '%s\n' "$ims") <(printf '%s\n' "$authors") | sort -u |
    while read -r channel; do
      slack -G https://slack.com/api/conversations.history --data-urlencode "channel=$channel" \
        --data-urlencode "oldest=$oldest" --data-urlencode limit=100 |
        jq -c --arg ch "$channel" --arg ws "$workspace" '
          .messages[]? | select(.text | test("pullrequest/[0-9]"))
          | {user, text, ts: (.ts | tonumber), channel: {is_im: true},
             permalink: "\($ws)archives/\($ch)/p\(.ts | sub("[.]"; ""))"}' || true
    done | jq -s '{ok: true, messages: {matches: (sort_by(.ts) | reverse)}}'
}

# Newest first; one page of 100 covers a few days of PR links.
result=$(slack -G https://slack.com/api/search.messages \
  --data-urlencode "query=pullrequest after:$after" \
  --data-urlencode sort=timestamp --data-urlencode count=100)

if [ "$(jq -r .error <<<"$result")" = missing_scope ]; then
  result=$(dm_messages)
elif [ "$(jq -r .ok <<<"$result")" != true ]; then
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
