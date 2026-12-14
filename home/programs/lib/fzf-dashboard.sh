# The frame the fzf dashboards share (prepended to their scripts): a
# modal, vim-style fzf over a cached row file that a background ticker
# rebuilds through fzf's --listen port.
#
# The script sets, before calling these:
#   self        the script itself; it must dispatch the subcommands
#               `rows` (rebuild $cache), `header`, `preview <field 1>`,
#               `_ticker <port>`, `_refresh <port>` and `_normal <port>`
#   cache       the row file fzf reads (tab-separated, field 1 the key)
#   refreshing  PID file of the refresh rebuilding the cache
#   keys        normal mode's single-key actions, comma-separated

# Seconds as 42s, 7m or 2h05m.
ago() {
  local s=$1
  if [ "$s" -lt 60 ]; then echo "${s}s"
  elif [ "$s" -lt 3600 ]; then echo "$((s / 60))m"
  else echo "$((s / 3600))h$(printf '%02d' $((s % 3600 / 60)))m"; fi
}

open_urls() {
  local url
  for url in "$@"; do
    [ "$url" = - ] || open "$url"
  done
}

# Replace the cache with <file> in one move. Rows may be rebuilt by
# several processes at once: each writes its own file beside the cache.
swap_cache() {
  local out
  out=$(mktemp "$cache.XXXXXX")
  cat "$1" >"$out" && mv "$out" "$cache"
}

# " · refreshing…" while a refresh runs, else how old the rows are.
rows_age() {
  if [ -s "$refreshing" ] && kill -0 "$(cat "$refreshing")" 2>/dev/null; then
    printf ' · \033[33mrefreshing…\033[0m'
  elif [ -s "$cache" ]; then
    printf ' · rows from %s' "$(date -d "@$(stat -c %Y "$cache")" +%H:%M)"
  fi
}

# Back to normal mode with an empty query. Sent through --listen, not
# returned by a transform: fzf 0.74 keeps the query when a transform's
# actions clear it and hide the input.
normal_mode() {
  curl -fsS -XPOST "localhost:$1" -d "clear-query+change-prompt(/ )+enable-search+hide-input+rebind($keys)" >/dev/null 2>&1 || true
}

# Rebuild the rows in the background (ADO calls take seconds), then swap
# them in from the cache, so the list never sits empty while they load.
refresh() {
  echo $$ >"$refreshing"
  curl -fsS -XPOST "localhost:$1" -d "transform-header($self header)" >/dev/null 2>&1 || true
  "$self" rows >/dev/null 2>&1 || true
  rm -f "$refreshing"
  curl -fsS -XPOST "localhost:$1" -d "reload-sync(cat $cache)+transform-header($self header)" >/dev/null 2>&1
}

# Refreshes the running fzf at once and then every 30s; stops when fzf is gone.
ticker() {
  refresh "$1" || return 0
  while sleep 30; do
    refresh "$1" || break
  done
}

# dashboard_fzf <footer> <enter action> [fzf options...]
# Vim-style and modal: it opens in normal mode with the search line
# hidden, where single keys act (j/k move...); `/` shows the search line
# and frees those keys for typing until enter (keep the filter) or esc
# (drop it). Enter in normal mode runs <enter action>. The options add
# the script's own binds and --with-nth; a later --bind for a key
# replaces the one here.
dashboard_fzf() {
  local footer=$1 enter=$2
  shift 2
  mkdir -p "${cache%/*}"
  [ -e "$cache" ] || : >"$cache"
  fzf <"$cache" \
    --ansi --delimiter='\t' --no-sort --tiebreak=index \
    --layout=reverse --info=inline-right --prompt='/ ' --no-input \
    --header="$("$self" header)" --header-first \
    --footer="$footer" \
    --preview="$self preview {1}" --preview-window='down,45%,wrap' \
    --listen \
    --bind "start:execute-silent($self _ticker \$FZF_PORT >/dev/null 2>&1 &)" \
    --bind 'j:down,k:up,g:first,G:last,d:half-page-down,u:half-page-up,ctrl-d:half-page-down,ctrl-u:half-page-up,q:abort' \
    --bind "/:show-input+unbind($keys)" \
    --bind "enter:transform:if [ \"\$FZF_INPUT_STATE\" = hidden ]; then echo \"$enter\"; else echo 'hide-input+rebind($keys)'; fi" \
    --bind "esc:transform:if [ \"\$FZF_INPUT_STATE\" != hidden ]; then echo \"execute-silent($self _normal \$FZF_PORT >/dev/null 2>&1 &)\"; elif [ -n \"\$FZF_QUERY\" ]; then echo clear-query; else echo abort; fi" \
    --bind "v:change-preview-window(right,42%,wrap|hidden|down,45%,wrap)" \
    --bind "r:execute-silent($self _refresh \$FZF_PORT >/dev/null 2>&1 &)" \
    "$@" || true
}
