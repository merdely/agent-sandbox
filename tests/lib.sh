# shellcheck shell=bash
# Test helpers: plain bash, no framework. Source from a test script.
set -u
TESTS_FAILED=0
TMPROOT=$(mktemp -d)
_srvs=()

# Body of the heredoc opened with <<'MARKER' in FILE
extract_heredoc() {
  awk -v m="<<'$2'" -v e="$2" '
    found && $0 == e { exit }
    found { print }
    index($0, m) { found = 1 }' "$1"
}

# Function NAME from FILE: "NAME() {" up to the first line that is "}"
extract_func() {
  awk -v s="$2() {" 'index($0, s) == 1 { f = 1 } f { print } f && $0 == "}" { exit }' "$1"
}

# A fresh tmux -L socket name, killed at exit
tmux_srv() {
  local n="t$$-$RANDOM"
  _srvs+=("$n")
  printf '%s\n' "$n"
}

# wait_for TIMEOUT CMD...: poll CMD every 0.1s
wait_for() {
  local t=$(( $1 * 10 )); shift
  while (( t-- > 0 )); do "$@" && return 0; sleep 0.1; done
  return 1
}

pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s: %s\n' "$1" "${2-}"; TESTS_FAILED=1; }

# check NAME CMD...: pass if CMD succeeds
check() { local n=$1; shift; if "$@"; then pass "$n"; else fail "$n"; fi; }

_cleanup() {
  local s
  for s in "${_srvs[@]}"; do tmux -L "$s" kill-server 2>/dev/null; done
  rm -rf -- "$TMPROOT"
}
trap _cleanup EXIT

finish() { exit "$TESTS_FAILED"; }
