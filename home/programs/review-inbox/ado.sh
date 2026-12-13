# Helpers shared by review-inbox's commands and sources (prepended to
# each): Azure DevOps calls, the sources' lookback and Slack history. Needs REVIEW_INBOX_ADO_ORG, and
# REVIEW_INBOX_SKIP_REVIEWED_BY for handled_by_other; ADO_PAT comes from
# ~/.secrets.

ado() {
  if [ -z "${ADO_PAT:-}" ] && [ -r "$HOME/.secrets" ]; then
    set +u
    # shellcheck source=/dev/null
    source "$HOME/.secrets"
    set -u
  fi
  # Bounded: a poll must not hang for minutes when the network drops.
  curl -fsS --max-time 30 \
    -H "Authorization: Basic $(printf ':%s' "${ADO_PAT:?ADO_PAT is not set (expected in ~/.secrets)}" | base64 -w 0)" "$1"
}

# The user's ADO identity ID, cached.
ado_me() {
  local file=${XDG_STATE_HOME:-$HOME/.local/state}/review-inbox/ado-me
  if [ ! -s "$file" ]; then
    mkdir -p "${file%/*}"
    ado "https://dev.azure.com/$REVIEW_INBOX_ADO_ORG/_apis/connectionData" |
      jq -r .authenticatedUser.id >"$file.tmp" && mv "$file.tmp" "$file"
  fi
  cat "$file"
}

# For a PR (JSON on stdin): the first REVIEW_INBOX_SKIP_REVIEWED_BY name
# that started reviewing it -- voted, merged it, or wrote a comment --
# while the user isn't involved, i.e. neither voted nor commented (a
# comment the user's review agent posted counts); prints nothing
# otherwise. Such a PR is someone else's to finish: not reviewed, not
# listed, its window closed. Once the user is involved, it stays theirs.
# An unreadable thread list counts as involved, so a network error never
# drops a PR.
handled_by_other() {
  local pr vote threads
  pr=$(cat)
  [ -n "${REVIEW_INBOX_SKIP_REVIEWED_BY:-}" ] || return 0
  vote=$(jq -r --arg me "$(ado_me)" '[.reviewers[]? | select(.id == $me) | .vote] | first // 0' <<<"$pr")
  [ "$vote" = 0 ] || return 0
  threads=$(ado "https://dev.azure.com/$REVIEW_INBOX_ADO_ORG/_apis/git/repositories/$(jq -r .repository.id <<<"$pr")/pullRequests/$(jq -r .pullRequestId <<<"$pr")/threads?api-version=7.1") || return 0
  jq -r --arg me "$(ado_me)" --arg skip "$REVIEW_INBOX_SKIP_REVIEWED_BY" --argjson threads "$threads" '
    ($skip | split("\n") | map(select(length > 0))) as $names
    | [$threads.value[]?.comments[]? | select(.commentType != "system")] as $comments
    | if any($comments[]; .author.id == $me) then empty
      else
        [.reviewers[]? | select(.vote != 0 and (.displayName as $n | $names | index($n))) | .displayName]
        + (if .status == "completed" and (.closedBy.displayName as $n | $names | index($n))
           then [.closedBy.displayName] else [] end)
        + [$comments[] | .author.displayName | select(. as $n | $names | index($n))]
        | first // empty
      end' <<<"$pr"
}

# Epoch a source looks back to: <seconds> before the source's last
# successful poll (REVIEW_INBOX_SINCE, set by the poll), or before now on
# the first one, so requests sent while no poll ran (asleep, no tmux
# server) are still picked up. A gap counts for 30 days at most.
lookback() {
  local now since
  now=$(date +%s)
  since=${REVIEW_INBOX_SINCE:-$now}
  [ "$since" -ge $((now - 30 * 86400)) ] || since=$((now - 30 * 86400))
  [ "$since" -le "$now" ] || since=$now
  echo $((since - $1))
}

# Every message of Slack conversation <channel> since epoch <oldest>,
# as the pages' JSON, one per line; needs SLACK_MCP_XOXP_TOKEN.
slack_history() {
  local cursor="" page
  while :; do
    page=$(curl -fsS --max-time 30 -H "Authorization: Bearer $SLACK_MCP_XOXP_TOKEN" \
      -G https://slack.com/api/conversations.history --data-urlencode "channel=$1" \
      --data-urlencode "oldest=$2" --data-urlencode limit=200 --data-urlencode "cursor=$cursor") || return 1
    jq -c . <<<"$page"
    cursor=$(jq -r '.response_metadata.next_cursor // ""' <<<"$page")
    [ -n "$cursor" ] || break
  done
}
