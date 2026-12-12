#!/usr/bin/env bash
# Tests for the resume rules in init.lua: what a server restart starts again.
# Run: bash ~/.config/rex/tests/resume.test.sh   (ONLY=t02 for one test)
# Throwaway Rex servers only; see lib.sh. One server with restore on, restarted
# once with restart_server, serves every test here.
#
# The panes run a stand-in named nvim (a copy of gcat), never your nvim. Rex 1.0.1
# starts a saved program again by its name, through the shell it restores. A pane
# started straight on a program (--shell=none) comes back as a non-login shell
# with that pane's PATH, here the stand-in's dir and the system's, so nvim finds
# the stand-in; a login shell would find Homebrew's nvim first (path_helper). In
# case that ever changes, the server's HOME, XDG dirs and NVIM_APPNAME point into
# a temp dir, so no nvim could read or write anything of yours. Nothing types
# into the restored shells.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

JAIL=""                # the server's HOME and XDG dirs
READY=""               # set once the server has restarted
BARE="" WITH_FILE=""   # the panes: nvim, and nvim notes.md, both in ~/proj
OLD_PID="" PANES_BEFORE=""

trap 'stop_server; [[ -n $JAIL ]] && rm -rf "$JAIL"' EXIT

# --- helpers --------------------------------------------------------------------

# Runs a command with HOME, the XDG dirs and NVIM_APPNAME pointed into JAIL: the
# server's environment, at its start and at its restart.
jailed() {
  HOME="$JAIL/home" XDG_CONFIG_HOME="$JAIL/config" XDG_DATA_HOME="$JAIL/data" \
    XDG_STATE_HOME="$JAIL/state" XDG_CACHE_HOME="$JAIL/cache" NVIM_APPNAME=standin "$@"
}

# What runs in front in BLOCK, as "<path> <dir>". Nothing for an empty id: the
# CLI reads "-b ''" as the focused pane.
in_front() { [[ -n $1 ]] && rx block call -b "$1" process 2>/dev/null | jq -r '"\(.foreground.path) \(.foreground.cwd)"'; }
runs_standin() { [[ $(in_front "$1") == "$RT/bin/nvim "* ]]; }
# The command a restart would run in BLOCK: the record Rex trusts there.
resumes() {
  [[ -n $1 ]] && rx block call -b "$1" program_resume_records 2>/dev/null |
    jq -r '[.records[]? | select(.trusted == true) | .command | join(" ")] | join("; ")'
}
recorded() { [[ -n $(resumes "$1") ]]; }

# Every pane on the server, by session, sorted.
all_panes() {
  local s
  for s in $(rx ls --json | jq -r '.sessions[].session_id'); do
    inspect "$s" | jq -r --arg s "$s" '.windows[].layers[].blocks[] | "\($s) \(.block_id)"'
  done | sort | paste -sd ' ' -
}

# A pane in ~/proj running the stand-in as nvim ARGS, by absolute path (a lookup
# that missed would start your nvim). Prints its block id once it runs.
nvim_pane() {   # nvim_pane [args...]
  local block
  block=$(rx new nvim --cwd "$JAIL/home/proj" --shell=none --env "PATH=$RT/bin:/usr/bin:/bin" --json -- \
    "$RT/bin/nvim" "$@" | jq -r '.initial_windows[0].block_ids[0]')
  wait_for 3 runs_standin "$block" && printf '%s\n' "$block"
}

# Once per run: a server with restore on, two nvim panes, then a restart.
restarted() {
  [[ -n $READY ]] && return 0
  READY=1
  JAIL=$(mktemp -d /tmp/rxjail.XXXXXX) && JAIL=$(cd "$JAIL" && pwd -P) && mkdir -p "$JAIL/home/proj" ||
    { echo "harness: no temp dir" >&2; exit 2; }
  mkfifo "$JAIL/home/proj/notes.md"   # nvim notes.md: the stand-in waits on it for ever, nothing writes to it
  RESTORE=1 jailed start_server
  mkdir -p "$RT/bin" && cp "$(command -v gcat)" "$RT/bin/nvim" 2>/dev/null ||
    { echo "harness: the nvim stand-in needs gcat (brew install coreutils)" >&2; exit 2; }
  BARE=$(nvim_pane) && WITH_FILE=$(nvim_pane notes.md) ||
    { echo "harness: a pane is not running the nvim stand-in; aborting" >&2; exit 2; }
  wait_for 3 recorded "$BARE"
  wait_for 3 recorded "$WITH_FILE"
  OLD_PID=$SERVER_PID PANES_BEFORE=$(all_panes)
  jailed restart_server
}

# --- tests: each names the break it catches -------------------------------------

# Break: restart_server loses what the server saved (another state dir, restore
# off), leaves the old server running, or lets tests reach the new one before
# the guard checked it.
t01_restart_keeps_every_pane() {
  restarted
  if gone "$OLD_PID"; then
    ok "the old server is gone"
  else
    bad "the old server is gone" "no process $OLD_PID" "$(ps -o pid=,command= -p "$OLD_PID")"
  fi
  local who
  who=$(_rx whoami --json | jq -r --arg old "$OLD_PID" '"\(.endpoint) \(if (.pid | tostring) == $old then "old" else .pid end)"')
  expect_eq "a new one answers on the same socket, checked by the guard" "unix://$SOCK $SERVER_PID $SERVER_PID" \
    "$who $GUARDED"
  expect_eq "with every pane it had" "$PANES_BEFORE" "$(all_panes)"
}

# Break: no nvim rule, a typo in it, or no detect (nvim never reports for itself),
# so after a restart the pane is a bare shell and auto-session never gets to
# restore the session there.
t02_nvim_comes_back() {
  restarted
  wait_for 5 runs_standin "$BARE"
  expect_eq "the pane runs nvim again, in its directory" "$RT/bin/nvim $JAIL/home/proj" "$(in_front "$BARE")"
  expect_eq "with no arguments, as it started" nvim "$(resumes "$BARE")"
}

# Break: nvim on a file comes back as a bare shell (no rule for it, or one that
# misses a path relative to the pane), where tmux-resurrect restarted it as it was.
t03_nvim_with_a_file_comes_back() {
  restarted
  wait_for 5 runs_standin "$WITH_FILE"
  expect_eq "the pane runs nvim again, in its directory" "$RT/bin/nvim $JAIL/home/proj" "$(in_front "$WITH_FILE")"
  expect_eq "on the same file" "nvim notes.md" "$(resumes "$WITH_FILE")"
}

run_tests
