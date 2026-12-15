# Locating Claude Code conversations, shared by review-inbox and its
# history TUI (prepended to both scripts). Needs REVIEW_INBOX_REPO,
# REVIEW_INBOX_FOLLOW_UP_DAYS, GNU grep and GNU sed.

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

# The last review-pipeline command in a session's transcript and its
# arguments: <command> TAB <args>.
last_command() {
  last_matching "$1" 'prepare-review|review-pr|review-pr-fixes|triage-finding|draft-review|submit-review'
}

# "fixes" when session <sid>'s latest review step re-reviews the author's
# fixes, else "first". review-inbox sends /prepare-review-g for every
# round, and it runs review-pr-fixes-g when the conversation already
# reviewed the PR, so a second review step counts as a fixes round too.
review_round() {
  local file steps
  file=$(transcript "$1")
  [ -n "$file" ] || { echo first; return; }
  steps=$(grep '"type":"user"' "$file" |
    grep -oE '<command-name>/(prepare-review|review-pr|review-pr-fixes)-g</command-name>' || true)
  if [ "$(grep -c . <<<"$steps")" -gt 1 ] || [[ $(tail -1 <<<"$steps") == *review-pr-fixes-g* ]]; then
    echo fixes
  else
    echo first
  fi
}

# Whether session <sid>'s last /submit-review-g posted anything: an ADO
# comment, vote or thread update, or the Slack reaction or reply. The
# skill shows what it will post and waits for a yes (typed, or picked in
# a question), so nothing posted means it still waits.
submit_answered() {
  local file n
  file=$(transcript "$1")
  [ -n "$file" ] || return 1
  n=$(grep -n '<command-name>/submit-review-g' "$file" | grep '"type":"user"' | tail -1 | cut -d: -f1)
  [ -n "$n" ] || return 1
  tail -n +"$((n + 1))" "$file" | jq -e -s '
    any(.[]; .type == "assistant" and any(.message.content[]?;
      .type == "tool_use" and (.name | test(
        "(create|update)_pull_request_thread|vote_pull_request|reply_to_comment|create_pr_comment|reply_to_pr_thread|update_pr_thread_status|post_review_findings|reactions_add|conversations_add_message|slack_send_message|slack_add_reaction"))))' >/dev/null
}

# What session <sid>'s last /prepare-review-g drafted: `yes` when it
# drafted the re-review (draft-review-g, ending "Next: check the draft"),
# `empty` when that draft has nothing to post ("Nothing to submit this
# round"; also matched loosely for rounds from before that line), else
# `no`.
draft_state() {
  local file n after
  file=$(transcript "$1")
  [ -n "$file" ] || { echo no; return; }
  n=$(grep -n '<command-name>/prepare-review-g' "$file" | grep '"type":"user"' | tail -1 | cut -d: -f1)
  [ -n "$n" ] || { echo no; return; }
  after=$(tail -n +"$((n + 1))" "$file" | grep '"type":"assistant"')
  if grep -qiE "nothing to (submit|post) this round" <<<"$after"; then echo empty
  elif grep -q 'Next: check the draft' <<<"$after"; then echo yes
  else echo no; fi
}

# A command typed without arguments has no <command-args> part.
last_matching() {
  local file
  file=$(transcript "$1")
  [ -n "$file" ] || { printf '\t'; return; }
  grep '"type":"user"' "$file" |
    grep -oE '<command-name>/[a-z0-9-]*-g</command-name>(\\n<command-args>[^<]*)?' |
    grep -E "/($2)-g<" |
    tail -1 |
    sed -E 's|<command-name>/([a-z0-9-]*)</command-name>(\\n<command-args>)?(.*)|\1\t\3|' || printf '\t'
}

# A session whose last pipeline command is a review step.
is_reviewing_command() {
  case $1 in prepare-review-g | review-pr-g | review-pr-fixes-g) return 0 ;; *) return 1 ;; esac
}

# How many PR conversations (prs.tsv) are reviewing right now: running,
# not idle, and on a review step (not triage, drafting or submitting).
# review-inbox's parallel limit counts these, not open windows.
reviewing_count() {
  local live id sid n=0
  live=$(live_sessions)
  while IFS=$'\t' read -r id sid _; do
    [ -n "$sid" ] || continue
    awk -F'\t' -v s="$sid" '$1 == s && $4 != "idle" { found = 1 } END { exit !found }' <<<"$live" || continue
    is_reviewing_command "$(last_command "$sid" | cut -f1)" && n=$((n + 1))
  done <"$1"
  echo "$n"
}
