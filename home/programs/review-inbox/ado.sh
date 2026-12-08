# Azure DevOps helpers shared by review-inbox's commands and sources
# (prepended to each). Needs REVIEW_INBOX_ADO_ORG, and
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

# Whether the user wrote a comment on PR <prId> in repository <repoId>
# (vote notices and other system comments don't count). An unreadable
# thread list counts as yes, so a network error never drops a PR.
commented() {
  local threads
  threads=$(ado "https://dev.azure.com/$REVIEW_INBOX_ADO_ORG/_apis/git/repositories/$1/pullRequests/$2/threads?api-version=7.1") || return 0
  jq -e --arg me "$(ado_me)" 'any(.value[]?.comments[]?; .author.id == $me and .commentType != "system")' \
    <<<"$threads" >/dev/null
}

# For a PR (JSON on stdin): the first REVIEW_INBOX_SKIP_REVIEWED_BY name
# that voted on or merged it while the user isn't involved, i.e. neither
# voted nor commented; prints nothing otherwise. Such a PR is someone
# else's to finish: not reviewed, not listed, its window closed. Once the
# user is involved, it stays theirs.
handled_by_other() {
  local pr name
  pr=$(cat)
  name=$(jq -r --arg me "$(ado_me)" --arg skip "${REVIEW_INBOX_SKIP_REVIEWED_BY:-}" '
    ($skip | split("\n") | map(select(length > 0))) as $names
    | ([.reviewers[]? | select(.id == $me) | .vote] | first // 0) as $vote
    | ([.reviewers[]? | select(.vote != 0 and (.displayName as $n | $names | index($n))) | .displayName]
       + (if .status == "completed" and (.closedBy.displayName as $n | $names | index($n))
          then [.closedBy.displayName] else [] end)) as $by
    | if $vote == 0 and ($by | length) > 0 then $by[0] else empty end' <<<"$pr")
  [ -n "$name" ] || return 0
  commented "$(jq -r .repository.id <<<"$pr")" "$(jq -r .pullRequestId <<<"$pr")" || printf '%s\n' "$name"
}
