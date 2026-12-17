#!/usr/bin/env bash
# The inner tmux config: no prefix, C-F10 copy mode, C-F11 popup shell,
# C-F12 emergency prefix, detach unbound. Driven through an outer tmux,
# the way it runs in the sandbox.
# shellcheck source=tests/lib.sh disable=SC1091
. "$(dirname "$0")/lib.sh"
AGENT=$(dirname "$0")/../agent

ws=$TMPROOT/workspace; mkdir -p "$ws"
conf=$TMPROOT/inner.conf
extract_heredoc "$AGENT" TMUX_CONF_EOF | sed "s|/workspace|$ws|g" > "$conf"
[[ -s "$conf" ]] || { fail extract "TMUX_CONF_EOF heredoc not found in agent"; finish; }

out=$(tmux_srv) in=$(tmux_srv)
tmux -L "$out" -f /dev/null new -d -s out -x 120 -y 30 -c "$ws" -- \
  env -u TMUX TERM=xterm-256color tmux -L "$in" -f "$conf" new -s agent -- bash --norc
it() { tmux -L "$in" "$@"; }
ot() { tmux -L "$out" "$@"; }
wait_for 5 it has -t agent 2>/dev/null || { fail start "inner tmux did not start"; finish; }
sleep 0.3

# C-a must reach the program in the pane
ot send -t out 'cat -v' Enter; sleep 0.3
ot send -t out C-a; sleep 0.3
check test_ctrl_a_reaches_pane wait_for 2 bash -c "tmux -L $out capturep -p -t out | grep -q '\^A'"
ot send -t out C-c; sleep 0.2

check test_status_off [ "$(it show -gv status)" = off ]

ot send -t out C-F10; sleep 0.3
check test_c_f10_copy_mode [ "$(it display -p -t agent '#{pane_in_mode}')" = 1 ]
ot send -t out q; sleep 0.3
check test_c_f10_copy_mode_exit [ "$(it display -p -t agent '#{pane_in_mode}')" = 0 ]

ot send -t out C-F11
# shellcheck disable=SC2329  # called through wait_for
popup_up() { [ "$(it display -p -t shell '#{session_attached}' 2>/dev/null)" = 1 ]; }
check test_c_f11_opens_popup wait_for 3 popup_up
ot send -t out C-F11; sleep 0.5
check test_c_f11_closes_popup [ "$(it display -p -t shell '#{session_attached}')" = 0 ]
check test_c_f11_agent_still_attached [ "$(it display -p -t agent '#{session_attached}')" = 1 ]

ot send -t out C-F12; sleep 0.2; ot send -t out d; sleep 0.5
check test_detach_unbound [ "$(it display -p -t agent '#{session_attached}' 2>/dev/null)" = 1 ]

ot send -t out C-F12; sleep 0.2; ot send -t out c; sleep 0.5
check test_emergency_prefix [ "$(it display -p -t agent '#{session_windows}')" = 2 ]

finish
