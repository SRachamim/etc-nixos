# Titles a Claude Code session `review-<work item id>` when the prompt runs
# /review-pr-g with a PR ID or URL. The model cannot rename its own session;
# a UserPromptSubmit hook can, through hookSpecificOutput.sessionTitle.
# Never blocks: any failure (no PR in the prompt, no ADO_PAT, network) leaves
# the title alone.
[ "${AGENT_HOOK_AGENT:-}" = claude ] || exit 0

prompt=$(jq -r '.prompt // empty')
[[ $prompt =~ ^/review-pr-g([[:space:]]|$) ]] || exit 0
[[ $prompt =~ pullrequest/([0-9]+) ]] || [[ $prompt =~ ^/review-pr-g[[:space:]]+#?([0-9]+) ]] || exit 0
pr=${BASH_REMATCH[1]}

set +u
# shellcheck source=/dev/null
source "$HOME/.secrets" 2>/dev/null || true
set -u
[ -n "${ADO_PAT:-}" ] || exit 0

ado() { curl -sf --max-time 4 -u ":$ADO_PAT" "https://dev.azure.com/FundGuard/$1"; }

title="review-pr-$pr"
if details=$(ado "_apis/git/pullrequests/$pr?api-version=7.1"); then
  project=$(jq -r '.repository.project.id // empty' <<<"$details")
  repo=$(jq -r '.repository.id // empty' <<<"$details")
  if [ -n "$project" ] && [ -n "$repo" ] &&
    items=$(ado "$project/_apis/git/repositories/$repo/pullRequests/$pr/workitems?api-version=7.1"); then
    wi=$(jq -r '[.value[].id | tonumber] | min // empty' <<<"$items")
    [ -z "$wi" ] || title="review-$wi"
  fi
else
  exit 0
fi

jq -nc --arg t "$title" '{hookSpecificOutput: {hookEventName: "UserPromptSubmit", sessionTitle: $t}}'
