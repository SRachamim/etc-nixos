# Azure DevOps REST helpers shared by the dashboards (prepended to their
# scripts). Needs ADO_ORG (organization name) and ADO_STATE_DIR (where
# ado_me caches the identity); ADO_PAT comes from ~/.secrets.

# ado <url> [curl options...]: the response body. Extra options make a
# write, e.g. -X PATCH -H 'Content-Type: application/json-patch+json' -d @-.
ado() {
  local url=$1
  shift
  if [ -z "${ADO_PAT:-}" ] && [ -r "$HOME/.secrets" ]; then
    set +u
    # shellcheck source=/dev/null
    source "$HOME/.secrets"
    set -u
  fi
  # Bounded: a poll must not hang for minutes when the network drops.
  curl -fsS --max-time 30 \
    -H "Authorization: Basic $(printf ':%s' "${ADO_PAT:?ADO_PAT is not set (expected in ~/.secrets)}" | base64 -w 0)" "$@" "$url"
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
