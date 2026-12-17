#!/usr/bin/env bash
# shellcheck disable=SC2329  # helpers are called through check/wait_for
# No-tmux mode: the agent runs as a job of an interactive bash, so Ctrl+Z
# gives a shell in the sandbox and fg goes back; the shell exits with the
# agent's status when the agent ends.
# shellcheck source=tests/lib.sh disable=SC1091
. "$(dirname "$0")/lib.sh"
AGENT=$(dirname "$0")/../agent

rc=$TMPROOT/agent.rc
extract_heredoc "$AGENT" AGENT_RC_EOF > "$rc"
[[ -s "$rc" ]] || { fail extract "AGENT_RC_EOF heredoc not found in agent"; finish; }

fake=$TMPROOT/fake
cat > "$fake" <<'F'
#!/usr/bin/env bash
echo "READY n=$# $*"
read -r line
exit "${line:-0}"
F
chmod +x "$fake"

srv=$(tmux_srv)
t() { tmux -L "$srv" "$@"; }
t -f /dev/null new -d -s keep
t set -g remain-on-exit on

# start NAME [ENV=...]: run the rc with the fake agent in window NAME
start() {
  local name=$1; shift
  local home=$TMPROOT/home-$name; mkdir -p "$home"
  t neww -d -n "$name" -- env -i PATH="$PATH" TERM=xterm-256color HOME="$home" PS1='PROMPT$ ' "$@" \
    bash --rcfile "$rc" -i -s "$fake" a "b c"
}
screen() { t capturep -p -t "keep:$1"; }
shows() { screen "$1" | grep -qF -- "$2"; }
dead() { [ "$(t display -p -t "keep:$1" '#{pane_dead}')" = 1 ]; }
status() { t display -p -t "keep:$1" '#{pane_dead_status}'; }

start args
check test_args_passed wait_for 3 shows args 'READY n=2 a b c'

start direct
wait_for 3 shows direct READY
t send -t keep:direct 7 Enter
check test_exit_status_direct_dead wait_for 3 dead direct
check test_exit_status_direct_status [ "$(status direct)" = 7 ]
check test_exit_direct_no_prompt bash -c "! tmux -L $srv capturep -p -t keep:direct | grep -q 'PROMPT\\$'"

start susp
wait_for 3 shows susp READY
t send -t keep:susp C-z
check test_suspend_hint wait_for 3 shows susp 'agent suspended — fg to return'
t send -t keep:susp 'echo hi-from-shell' Enter
check test_suspend_shell_works wait_for 3 shows susp 'hi-from-shell'
check test_suspend_not_dead bash -c "[ \"\$(tmux -L $srv display -p -t keep:susp '#{pane_dead}')\" = 0 ]"
t send -t keep:susp fg Enter; sleep 0.5
t send -t keep:susp 3 Enter
check test_resume_then_exit_dead wait_for 3 dead susp
check test_resume_then_exit_status [ "$(status susp)" = 3 ]

mkdir -p "$TMPROOT/home-cont/.claude/projects/-workspace"
touch "$TMPROOT/home-cont/.claude/projects/-workspace/x.jsonl"
start cont SANDBOX_CLAUDE_CONTINUE=1
check test_claude_continue wait_for 3 shows cont 'READY n=3 --continue a b c'
start nocont SANDBOX_CLAUDE_CONTINUE=1
check test_claude_no_session_no_continue wait_for 3 shows nocont 'READY n=2 a b c'

finish
