# Brings each tmux pane back to its own Claude Code conversation after a
# resurrect restore. `claude --continue` resumes the newest conversation
# in the pane's directory, so panes sharing a directory all got the same
# one (and wrote to one transcript).
#
#   claude-restore save   resurrect post-save hook: record the session
#                         each pane runs, by session/window/pane position
#   claude-restore        run by resurrect in a restored pane: resume the
#                         session recorded for its position, else --continue

# Next to resurrect's saves (@resurrect-dir in home/shared.nix).
map=$HOME/.local/share/tmux/resurrect/claude-sessions.tsv
position='#{session_name}	#{window_index}	#{pane_index}'

# Every running Claude process keeps ~/.claude/sessions/<pid>.json with its
# session ID and tmux pane (session:@window.%pane).
save() {
  local f pid sid pane pos
  mkdir -p "${map%/*}"
  : >"$map.tmp"
  for f in "$HOME"/.claude/sessions/*.json; do
    [ -e "$f" ] || continue
    pid=${f##*/}
    pid=${pid%.json}
    kill -0 "$pid" 2>/dev/null || continue
    IFS=$'\t' read -r sid pane < <(jq -r '[.sessionId, ((.tmux // "") | sub("^.*\\."; ""))] | @tsv' "$f" 2>/dev/null) || continue
    [[ $pane == %* ]] || continue
    pos=$(tmux display-message -p -t "$pane" "$position" 2>/dev/null) || continue
    printf '%s\t%s\n' "$pos" "$sid" >>"$map.tmp"
  done
  mv "$map.tmp" "$map"
}

resume() {
  local pos f sid=''
  if [ -n "${TMUX_PANE:-}" ] && [ -f "$map" ]; then
    pos=$(tmux display-message -p -t "$TMUX_PANE" "$position")
    sid=$(awk -F'\t' -v p="$pos" '($1 "\t" $2 "\t" $3) == p { print $4; exit }' "$map")
  fi
  # Only a conversation still on disk; a deleted one would fail to resume.
  if [ -n "$sid" ]; then
    for f in "$HOME"/.claude/projects/*/"$sid".jsonl; do
      [ -e "$f" ] && exec claude --resume "$sid"
    done
  fi
  exec claude --continue
}

case ${1:-} in
  save) save ;;
  "") resume ;;
  *) echo "usage: claude-restore [save]" >&2; exit 2 ;;
esac
