#!/usr/bin/env bash
# shellcheck disable=SC2329,SC2034,SC2154,SC2016  # helpers run via check; vars used by eval'd functions
# The command the sandbox runs: in both modes the agent is a job of the
# agent.rc shell, so Ctrl+Z works with and without tmux.
# shellcheck source=tests/lib.sh disable=SC1091
. "$(dirname "$0")/lib.sh"
AGENT=$(dirname "$0")/../agent

f=$(extract_func "$AGENT" session_cmd)
[[ -n "$f" ]] || { fail extract "session_cmd not found in agent"; finish; }
eval "$f"
skel_mount=$TMPROOT/skel; mkdir -p "$skel_mount"
agent=claude
rcl=(bash --rcfile /opt/sandbox-config/agent.rc -i -s claude a "b c")

use_tmux=false; session_cmd a "b c"
check test_no_tmux_cmd [ "${cmd[*]}" = "${rcl[*]}" ]

use_tmux=true; session_cmd a "b c"
want=(tmux -f /opt/sandbox-config/tmux.conf new-session -s claude -n claude -- "${rcl[@]}")
check test_tmux_cmd_uses_rc [ "${cmd[*]}" = "${want[*]}" ]
check test_tmux_cmd_arg_kept [ "${cmd[${#cmd[@]}-1]}" = "b c" ]

touch "$skel_mount/.tmux.conf"; session_cmd a
check test_tmux_cmd_skel_conf [ "${cmd[*]}" = "tmux new-session -s claude -n claude -- bash --rcfile /opt/sandbox-config/agent.rc -i -s claude a" ]

# End to end: the inner tmux passes Ctrl+Z to the agent, the shell takes
# over, fg goes back, and the agent exiting ends the tmux session
conf=$TMPROOT/inner.conf rc=$TMPROOT/agent.rc fake=$TMPROOT/fake
extract_heredoc "$AGENT" TMUX_CONF_EOF > "$conf"
extract_heredoc "$AGENT" AGENT_RC_EOF > "$rc"
printf '#!/usr/bin/env bash\necho READY\nread -r line\nexit "${line:-0}"\n' > "$fake"; chmod +x "$fake"
out=$(tmux_srv) in=$(tmux_srv)
mkdir -p "$TMPROOT/home"
tmux -L "$out" -f /dev/null new -d -s out -x 120 -y 30 -- \
  env -u TMUX HOME="$TMPROOT/home" TERM=xterm-256color tmux -L "$in" -f "$conf" new -s agent -- \
  bash --rcfile "$rc" -i -s "$fake"
shows() { tmux -L "$out" capturep -p -t out | grep -qF -- "$1"; }
wait_for 5 shows READY || { fail start "agent did not start"; finish; }
tmux -L "$out" send -t out C-z
check test_tmux_ctrl_z_hint wait_for 3 shows 'agent suspended — fg to return'
tmux -L "$out" send -t out fg Enter; sleep 0.5
tmux -L "$out" send -t out 0 Enter
gone() { ! tmux -L "$in" has -t agent 2>/dev/null; }
check test_tmux_agent_exit_ends_session wait_for 3 gone

finish
