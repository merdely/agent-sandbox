#!/usr/bin/env bash
# shellcheck disable=SC2329,SC2034  # helpers run via check; vars used by eval'd functions
# agent names the outer tmux window after the project and records it in
# @agent_project/@agent_mode; it puts the window back when it ends, and
# never fails a launch over tmux.
# shellcheck source=tests/lib.sh disable=SC1091
. "$(dirname "$0")/lib.sh"
AGENT=$(dirname "$0")/../agent

funcs=$(extract_func "$AGENT" tmux_window_mark; extract_func "$AGENT" tmux_window_unmark)
[[ "$funcs" == *tmux_window_unmark* ]] || { fail extract "tmux_window_mark/unmark not found in agent"; finish; }
eval "$funcs"

srv=$(tmux_srv)
t() { tmux -L "$srv" "$@"; }
t -f /dev/null new -d -s s -n w
pane=$(t display -p -t s:w '#{pane_id}')
sock=$(t display -p '#{socket_path}')
name() { t display -p -t "$pane" '#{window_name}'; }
opt() { t show -wv -t "$pane" "$1" 2>/dev/null; }
reset() { window_marked=false; t rename-window -t "$pane" w; t set -wu -t "$pane" @agent_project; t set -wu -t "$pane" @agent_mode; }

tmux_window_name=true
export TMUX="$sock,1,0" TMUX_PANE=$pane

tmux_window_mark "/tmp/my proj" tmux
check test_mark_name [ "$(name)" = "my proj" ]
check test_mark_project [ "$(opt @agent_project)" = "/tmp/my proj" ]
check test_mark_mode [ "$(opt @agent_mode)" = tmux ]

tmux_window_unmark
check test_unmark_project [ -z "$(opt @agent_project)" ]
check test_unmark_mode [ -z "$(opt @agent_mode)" ]
check test_unmark_automatic_rename [ "$(opt automatic-rename)" = on ]

reset
out=$(TMUX='' tmux_window_mark /tmp/x none 2>&1); rc=$?
check test_no_tmux_env_quiet [ -z "$out" ] && check test_no_tmux_env_rc [ "$rc" = 0 ]
check test_no_tmux_env_unchanged [ "$(name)" = w ]

reset
out=$(tmux_window_name=false tmux_window_mark /tmp/x none 2>&1); rc=$?
check test_disabled_rc [ "$rc" = 0 ]
check test_disabled_unchanged [ "$(name)" = w ]

reset
out=$(TMUX="$TMPROOT/nosock,1,0" tmux_window_mark /tmp/x none 2>&1); rc=$?
check test_dead_server_quiet [ -z "$out" ]
check test_dead_server_rc [ "$rc" = 0 ]

reset
out=$(tmux_window_unmark 2>&1); rc=$?
check test_unmark_without_mark_noop [ "$rc" = 0 ] && check test_unmark_without_mark_quiet [ -z "$out" ]

finish
