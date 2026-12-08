# Locating Claude Code conversations, shared by review-inbox and its
# history TUI (prepended to both scripts). Needs REVIEW_INBOX_REPO and
# REVIEW_INBOX_FOLLOW_UP_DAYS.

claude_sessions=$HOME/.claude/sessions # <pid>.json per running Claude process
claude_projects=$HOME/.claude/projects # <cwd with / and . as ->/<sessionId>.jsonl

# Running Claude processes: sessionId TAB name TAB tmux pane TAB status
# (idle, busy, ...). Each keeps ~/.claude/sessions/<pid>.json while alive.
live_sessions() {
  local f pid
  for f in "$claude_sessions"/*.json; do
    [ -e "$f" ] || continue
    pid=${f##*/}
    pid=${pid%.json}
    kill -0 "$pid" 2>/dev/null || continue
    jq -r '[.sessionId, (.name // "-"),
            ((.tmux // "") | sub("^.*\\."; "") | if . == "" then "-" else . end),
            (.status // "-")] | @tsv' "$f" 2>/dev/null || true
  done
}

# The pane and status of the process running a session: <pane> TAB <status>.
live_pane() {
  live_sessions | awk -F'\t' -v OFS='\t' -v s="$1" '$1 == s { print $3, $4; exit }'
}

transcript() {
  find "$claude_projects" -mindepth 2 -maxdepth 2 -name "$1.jsonl" 2>/dev/null | head -1
}

# The directory a session ran in; claude --resume finds it only from there.
session_cwd() {
  local file cwd=
  file=$(transcript "$1")
  [ -z "$file" ] || cwd=$(grep -m1 '"cwd"' "$file" | jq -r '.cwd // empty' 2>/dev/null || true)
  [ -d "$cwd" ] || cwd=$REVIEW_INBOX_REPO
  printf '%s\n' "$cwd"
}

# A conversation that already reviews PR <id>, whoever started it: a
# running one named review-<id>, else the newest transcript (touched within
# followUpDays) titled review-<id> or with a review command on the PR or
# its Slack link. Prints its session ID, or nothing.
find_conversation() {
  local id=$1 link=$2 sid file
  sid=$(live_sessions | awk -F'\t' -v n="review-$id" '$2 == n { print $1; exit }')
  if [ -n "$sid" ]; then
    printf '%s\n' "$sid"
    return
  fi
  find "$claude_projects" -mindepth 2 -maxdepth 2 -name '*.jsonl' \
      -mtime -"$REVIEW_INBOX_FOLLOW_UP_DAYS" -print0 2>/dev/null |
    xargs -0 -r grep -lF -e "review-$id" -e "pullrequest/$id" -e "$link" 2>/dev/null |
    xargs -r stat -c '%Y %n' | sort -rn | cut -d' ' -f2- |
    while read -r file; do
      if jq -n -e --arg title "review-$id" --arg id "$id" --arg link "$link" '
          first(inputs
            | select((.type == "custom-title" and .customTitle == $title)
                or (.type == "user" and (.message.content | type) == "string"
                    and (.message.content | test("<command-name>/(review-pr|prepare-review|review-pr-fixes)-g</command-name>"))
                    and ((try (.message.content | capture("<command-args>(?<a>[^<]*)").a) catch "")
                         | contains($link) or test("(^|[^0-9])" + $id + "([^0-9]|$)"))))
            | true) // false' "$file" >/dev/null 2>&1; then
        basename "$file" .jsonl
        break
      fi
    done || true
}
