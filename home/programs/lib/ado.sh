# Azure DevOps REST helpers shared by the dashboards (prepended to their
# scripts). Needs ADO_ORG (organization name) and ADO_STATE_DIR (where
# ado_me caches the identity); ADO_PAT comes from ~/.secrets.

# Sets ADO_AUTH, the Authorization header, sourcing ~/.secrets into
# this shell (not a subshell) when ADO_PAT is unset.
ado_auth() {
  if [ -z "${ADO_PAT:-}" ] && [ -r "$HOME/.secrets" ]; then
    set +u
    # shellcheck source=/dev/null
    source "$HOME/.secrets"
    set -u
  fi
  ADO_AUTH="Authorization: Basic $(printf ':%s' "${ADO_PAT:?ADO_PAT is not set (expected in ~/.secrets)}" | base64 -w 0)"
}

# ado <url> [curl options...]: the response body. Extra options make a
# write, e.g. -X POST -H 'Content-Type: application/json' -d @-.
ado() {
  local url=$1
  shift
  ado_auth
  # Bounded: a poll must not hang for minutes when the network drops.
  curl -fsS --max-time 30 -H "$ADO_AUTH" "$@" "$url"
}

# ado_patch <url>: apply the JSON Patch on stdin to a work item. On an
# HTTP error, ADO's own message (e.g. a field the new state requires)
# goes to stderr instead of curl's bare status.
ado_patch() {
  local body
  ado_auth
  if ! body=$(curl -sS --fail-with-body --max-time 30 -H "$ADO_AUTH" -X PATCH \
    -H 'Content-Type: application/json-patch+json' -d @- "$1"); then
    jq -r '.message // empty' <<<"$body" >&2 2>/dev/null || printf '%s\n' "$body" >&2
    return 1
  fi
  printf '%s\n' "$body"
}

# The user's ADO identity ID, cached.
ado_me() {
  local file=$ADO_STATE_DIR/ado-me
  if [ ! -s "$file" ]; then
    mkdir -p "${file%/*}"
    ado "https://dev.azure.com/$ADO_ORG/_apis/connectionData" |
      jq -r .authenticatedUser.id >"$file.tmp" && mv "$file.tmp" "$file"
  fi
  cat "$file"
}
