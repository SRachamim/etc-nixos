# Drops empty unnamed sessions from a resurrect save, so restore stops
# bringing them back. Run as @resurrect-hook-post-save-layout, which gets
# the save file as $1 before resurrect links it as `last`; live sessions
# are left alone.
#
# Empty: a numeric (tmux-assigned) name, one window, and only shells or a
# workmux sidebar in its panes. A session a client is attached to, or that
# the save's state or grouped_session lines name, is kept.

save=${1:?usage: prune-empty-sessions <resurrect save file>}
[ -f "$save" ] || exit 0

attached=$(tmux list-sessions -F '#{session_attached} #{session_name}' 2>/dev/null |
  awk '$1 > 0 { print $2 }') || attached=''

# Two passes over the file: the first collects each session's windows,
# panes and references, the second prints every line not of an empty one.
awk -F'\t' -v attached="$attached" '
  BEGIN { n = split(attached, a, "\n"); for (i = 1; i <= n; i++) keep[a[i]] = 1 }
  NR == FNR {
    if ($1 == "pane") { if ($10 !~ /^-?(zsh|bash|fish|sh|workmux)$/) busy[$2] = 1 }
    else if ($1 == "window") windows[$2]++
    else if ($1 == "state") { keep[$2] = 1; keep[$3] = 1 }
    else if ($1 == "grouped_session") { keep[$2] = 1; keep[$3] = 1 }
    next
  }
  ($1 == "pane" || $1 == "window") && $2 ~ /^[0-9]+$/ &&
    windows[$2] == 1 && !($2 in busy) && !($2 in keep) { next }
  { print }
' "$save" "$save" >"$save.tmp"
mv "$save.tmp" "$save"
