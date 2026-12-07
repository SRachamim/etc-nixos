# Review requests from Azure DevOps: active PRs that list the user, or one
# of REVIEW_INBOX_ADO_TEAMS, as a reviewer and still wait for the user.
# Prints the review-inbox source contract: <prId> TAB <prUrl> TAB <slackLink>.

source ~/.secrets 2>/dev/null || true
: "${ADO_PAT:?ADO_PAT is not set (expected in ~/.secrets)}"

org=$REVIEW_INBOX_ADO_ORG
project=$REVIEW_INBOX_ADO_PROJECT
auth="Authorization: Basic $(printf ':%s' "$ADO_PAT" | base64 -w 0)"
since=$(($(date +%s) - REVIEW_INBOX_MAX_AGE_DAYS * 86400))

api() { curl -fsS -H "$auth" "$1"; }

me=$(api "https://dev.azure.com/$org/_apis/connectionData" | jq -r .authenticatedUser.id)

# One PR query per reviewer identity. For a team, skip PRs another member
# already approved on the team's behalf (team vote >= 5).
requests_for() {
  local reviewer=$1 team=${2:-}
  api "https://dev.azure.com/$org/$project/_apis/git/pullrequests?searchCriteria.status=active&searchCriteria.reviewerId=$reviewer&\$top=500&api-version=7.1" |
    jq -r --arg org "$org" --arg me "$me" --arg team "$team" --argjson since "$since" '
      def vote($id): [.reviewers[]? | select(.id == $id) | .vote] | first // 0;
      .value[]
      | select((.isDraft | not) and .createdBy.id != $me)
      | select(vote($me) == 0)
      | select($team == "" or vote($team) < 5)
      | select((.creationDate | sub("\\.[0-9]+"; "") | fromdateiso8601) >= $since)
      | [ .pullRequestId,
          "https://dev.azure.com/\($org)/\(.repository.project.name)/_git/\(.repository.name)/pullrequest/\(.pullRequestId)",
          "" ]
      | @tsv'
}

requests_for "$me"

if [ -n "$REVIEW_INBOX_ADO_TEAMS" ]; then
  teams=$(api "https://dev.azure.com/$org/_apis/projects/$project/teams?\$top=1000&api-version=7.1")
  while IFS= read -r name; do
    id=$(jq -r --arg name "$name" '.value[] | select(.name == $name) | .id' <<<"$teams")
    if [ -z "$id" ]; then
      echo "review-inbox: ADO team not found: $name" >&2
      continue
    fi
    requests_for "$id" "$id"
  done <<<"$REVIEW_INBOX_ADO_TEAMS"
fi
