# Shared harness for the Rex suites (*.test.sh here). Source it, define test
# functions named like t01_*, and end with run_tests. ONLY=t03 runs one test.
#
# Safety: the live Rex server is never touched. start_server runs a throwaway
# server: its own runtime dir (a short path under /tmp: agent sockets must stay
# under 103 bytes), its own state dir, --restore=false, autostart off, the config
# under test ($CFG). Before anything else, whoami must report that server's socket
# and pid, or the run aborts with exit 2; rx refuses to run until then, and pins
# every call to that socket. stop_server signals only that server's pid, and so
# does restart_server, which starts it again the same way (resume tests). Panes
# and actions get the server's environment, minus your tmux, with zsh pointed at
# an empty dir (see launch). Test panes start with --shell=none where they can:
# never type into a login shell.
#
# ok, bad, expect_eq and run_tests need no server.
set -uo pipefail
unset REX_SERVER REX_SESSION REX_BLOCK REX_CLIENT REX_CONFIG OSC7577_TOKEN   # never inherit the live server

LIB_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$LIB_DIR")
CFG=${CFG:-$ROOT/init.lua}
REX=${REX:-$(command -v rex || echo "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex")}
IDLE=(/bin/sleep 86400)   # pane command: a process that stays up and reads nothing
PASS=0
FAIL=0
RT=""           # the test server's runtime dir; also holds its state, log and stand-ins
SOCK=""
SERVER_PID=""
SERVER_CFG=""   # the config it was started on, for restart_server
GUARDED=""      # SERVER_PID, once whoami showed the CLI reaches that server

trap stop_server EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# --- reporting ----------------------------------------------------------------

ok()  { PASS=$((PASS + 1)); printf 'ok    %s\n' "$1"; }
bad() {
  FAIL=$((FAIL + 1))
  printf 'FAIL  %s\n      want: %s\n      got:  %s\n' "$1" "$2" "$3"
  diag
}
expect_eq() {   # expect_eq <description> <want> <got>
  if [[ $3 == "$2" ]]; then ok "$1"; else bad "$1" "$2" "$3"; fi
}

# Printed under every failure. A test file can redefine it.
diag() { :; }

# --- waiting ------------------------------------------------------------------

# Poll a command every 20ms until it succeeds or $1 seconds pass.
now_us() { echo "${EPOCHREALTIME/./}"; }
wait_for() {
  local deadline=$(($(now_us) + $1 * 1000000))
  shift
  while :; do
    "$@" && return 0
    (($(now_us) >= deadline)) && return 1
    sleep 0.02
  done
}

# --- the test server ----------------------------------------------------------

_rx() { REX_AUTOSTART=0 REX_RUNTIME_DIR="$RT" "$REX" -S "unix://$SOCK" --autostart=false "$@"; }

# The CLI, pinned to the test server, once the guard has passed.
rx() {
  [[ -n $SERVER_PID && $GUARDED == "$SERVER_PID" ]] ||
    { echo "harness: rx before start_server checked the endpoint; aborting" >&2; exit 2; }
  _rx "$@"
}

# A fresh server. RESTORE=1 start_server starts it with restore on (resume tests).
start_server() {
  stop_server
  [[ -x $REX ]] || { echo "harness: no Rex CLI at $REX" >&2; exit 2; }
  command -v jq >/dev/null || { echo "harness: needs jq" >&2; exit 2; }
  RT=$(mktemp -d /tmp/rx.XXXXXX) && RT=$(cd "$RT" && pwd -P) || { echo "harness: no temp dir" >&2; exit 2; }
  SOCK="$RT/server.sock"
  SERVER_CFG=$CFG
  mkdir -p "$RT/state" "$RT/zdot"
  local restore=false
  [[ ${RESTORE:-} == 1 ]] && restore=true
  launch "$restore"
}

# The same server again, as a restart finds it: it stops (its pid only, as
# stop_server does), then starts with restore on, on the same socket, state dir,
# config and runtime dir. Give it the environment start_server had (HOME=..., and
# the like): panes the restart brings back inherit it.
restart_server() {
  [[ -n $SERVER_PID && -n $RT ]] || { echo "harness: restart_server before start_server" >&2; exit 2; }
  kill "$SERVER_PID" 2>/dev/null
  wait_for 5 gone "$SERVER_PID" || kill -KILL "$SERVER_PID" 2>/dev/null
  wait "$SERVER_PID" 2>/dev/null
  SERVER_PID="" GUARDED=""
  launch true
}

# Starts the server in $RT, waits until it answers, and checks the endpoint.
launch() {   # launch <restore: true|false>
  # Every pane and rex.exec inherits this environment. No live tmux socket or pane;
  # NO_TMUX=1 is 55-tmux.zsh's opt-out. With ZDOTDIR an empty dir (and no
  # /etc/zshenv), zsh reads none of your files, and /etc/zshrc puts HISTFILE there.
  # Login shells keep it: rex starts them through login -p. env execs, so $! is the server.
  env -u TMUX -u TMUX_PANE NO_TMUX=1 ZDOTDIR="$RT/zdot" REX_AUTOSTART=0 REX_RUNTIME_DIR="$RT" \
    "$REX" server run --listen "unix://$SOCK" --state-dir "$RT/state" \
    --config "$SERVER_CFG" --restore="$1" >>"$RT/server.log" 2>&1 &
  SERVER_PID=$!
  wait_for 5 answers || { echo "harness: the test server never answered; its log:" >&2; tail -n 20 "$RT/server.log" >&2; exit 2; }
  guard
}
answers() { _rx whoami --json >/dev/null 2>&1; }

# Aborts the run unless whoami reports the test server's own socket and pid.
guard() {
  local who
  who=$(_rx whoami --json 2>&1)
  if [[ $(jq -r '.endpoint' <<<"$who" 2>/dev/null) != "unix://$SOCK" ||
    $(jq -r '.pid' <<<"$who" 2>/dev/null) != "$SERVER_PID" ]]; then
    printf 'harness: the CLI reached %s, not the test server (unix://%s, pid %s); aborting\n' \
      "$(jq -c '{endpoint, pid}' <<<"$who" 2>/dev/null || printf '%s' "$who")" "$SOCK" "$SERVER_PID" >&2
    exit 2
  fi
  GUARDED=$SERVER_PID
}

# Stops the test server by its own pid (never `rex server stop`) and removes its dir.
stop_server() {
  if [[ -n $SERVER_PID ]]; then
    kill "$SERVER_PID" 2>/dev/null
    wait_for 5 gone "$SERVER_PID" || kill -KILL "$SERVER_PID" 2>/dev/null
    wait "$SERVER_PID" 2>/dev/null
  fi
  [[ -n $RT && $RT == "$(cd /tmp && pwd -P)"/rx.* ]] && rm -rf "$RT"
  RT="" SOCK="" SERVER_PID="" SERVER_CFG="" GUARDED=""
  return 0
}
gone() { ! kill -0 "$1" 2>/dev/null; }

# --- sessions, tabs and panes -------------------------------------------------

# A session with one idle pane, in CWD if given. Prints its id once the pane runs.
new_session() {   # new_session <name> [cwd]
  local out
  out=$(rx new "$1" ${2:+--cwd "$2"} --shell=none --json -- "${IDLE[@]}") || return 1
  wait_for 3 running "$(jq -r '.initial_windows[0].block_ids[0]' <<<"$out")" ||
    echo "harness: the pane of session $1 never started" >&2
  jq -r '.session_id' <<<"$out"
}

# A tab (Rex window) labeled NAME with one idle pane, in CWD if given, left
# unfocused. Prints the pane's block id once it runs.
new_tab() {   # new_tab <session> <name> [cwd]
  local block
  block=$(rx window new -s "$1" "$2" ${3:+--cwd "$3"} --focus=false --shell=none --json -- "${IDLE[@]}" |
    jq -r '.block_ids[0]') || return 1
  wait_for 3 running "$block" || echo "harness: the pane of tab $2 never started" >&2
  printf '%s\n' "$block"
}
running() { rx block call -b "$1" process 2>/dev/null | jq -e '.foreground.pid' >/dev/null; }

# The first pane of the session's first tab.
first_block() {   # first_block <session>
  inspect "$1" | jq -r '[.windows[0].layers[] | select(.kind == "tiled")][0].blocks[0].block_id'
}

inspect() { rx session inspect "$1" --json; }   # inspect <session>

# Runs a config action the way a key press in BLOCK does. Prints its JSON result,
# or "Error: <message>" when it fails (util.message ends an action that way), and
# returns non-zero only then. Tests have no app: an action that queues a client
# action (session.select) runs to the end, then rex do says nothing took it and
# exits 1. That is not a failure here; `queued` says it happened.
act() {   # act <name> <session> <block> [k=v...]
  local name=$1 session=$2 block=$3 out status
  local note='but its client action was not delivered: no client is targeted'
  shift 3
  [[ -n $RT ]] || { echo "harness: act before start_server" >&2; return 2; }
  rm -f "$RT/act.err" "$RT/queued"
  out=$(rx do "$name" --origin key -s "$session" -b "$block" "$@" 2>"$RT/act.err")
  status=$?
  [[ -n $out ]] && printf '%s\n' "$out"
  if grep -qF -- "$note" "$RT/act.err"; then
    touch "$RT/queued"
    grep -vF -- "$note" "$RT/act.err" >&2
    return 0
  fi
  if ((status == 0)); then cat "$RT/act.err" >&2; else cat "$RT/act.err"; fi
  return "$status"
}
queued() { [[ -e $RT/queued ]]; }   # the last act asked the app for a client action

# --- agents -------------------------------------------------------------------

# A new tab running a stand-in named opencode (a copy of gsleep: macOS refuses to
# run a copy of /bin/sleep), with one OSC 7501 record in STATE: blocked, working
# and idle as opencode's own root record, done and error as the rex-attention
# plugin's record (id=done). Prints its block id.
fake_agent() {   # fake_agent <session> [state, default done]
  local session=$1 state=${2:-done} block record
  if [[ ! -x $RT/bin/opencode ]]; then
    mkdir -p "$RT/bin" && cp "$(command -v gsleep)" "$RT/bin/opencode" 2>/dev/null ||
      { echo "harness: fake_agent needs gsleep (brew install coreutils)" >&2; exit 2; }
  fi
  # By absolute path, never through PATH: a lookup that missed would start your real opencode.
  block=$(rx window new -s "$session" agent --focus=false --shell=none --json -- "$RT/bin/opencode" 86400 |
    jq -r '.block_ids[0]')
  wait_for 3 runs_stand_in "$block" || { echo "harness: $block is not running the fake opencode; aborting" >&2; exit 2; }
  case $state in
  done | error) record="state=$state:id=done:app=opencode" ;;
  *) record="state=$state:app=opencode" ;;
  esac
  emit "$block" $'\e]7501;'"$record"$'\e\\'
  wait_for 3 has_record "$block" "$state" || echo "harness: $block never showed a $state record" >&2
  printf '%s\n' "$block"
}
runs_stand_in() { [[ $(rx block call -b "$1" process 2>/dev/null | jq -r '.foreground.path') == "$RT/bin/opencode" ]]; }
has_record() { rx block call -b "$1" program_status 2>/dev/null | jq -e --arg s "$2" 'any(.records[]?; .state == $s)' >/dev/null; }

# Writes SEQUENCE to the tty of the program in front in BLOCK, as if it printed it.
emit() {   # emit <block> <sequence>
  local pid tty
  pid=$(rx block call -b "$1" process | jq -r '.foreground.pid // empty')
  tty=$(ps -o tty= -p "${pid:-0}" 2>/dev/null | tr -d ' ')
  [[ $tty == ttys* ]] || { echo "harness: no tty for block $1" >&2; return 1; }
  printf '%s' "$2" >"/dev/$tty"
}

# --- run ----------------------------------------------------------------------

# Runs every function named like t01_*, in name order, then stops the server.
# ONLY=t07 runs just the tests whose name starts with that prefix.
run_tests() {
  local t
  for t in $(declare -F | awk '{ print $3 }' | grep -E '^t[0-9][0-9]_'); do
    [[ -z ${ONLY:-} || $t == "$ONLY"* ]] && "$t"
  done
  stop_server
  printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
  ((FAIL == 0))
}
