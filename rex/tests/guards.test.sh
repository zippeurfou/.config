#!/usr/bin/env bash
# Tests for the Rex guards in shared files: zsh/.zprofile (TERM override),
# zsh/rc.d/20-plugins.zsh (iTerm2 shell integration), aerospace/aerospace.toml
# (Rex's own workspace). iTerm2 and tmux must see no change.
# Run: bash ~/.config/rex/tests/guards.test.sh   (ONLY=t03 for one test)
# No Rex server, never your own shell: each guarded line runs in zsh -f with an
# empty env and a throwaway HOME. AeroSpace is only asked to validate (--dry-run).
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
CONF=$(dirname "$ROOT")   # ~/.config
ZPROFILE=${ZPROFILE:-$CONF/zsh/.zprofile}
PLUGINS=${PLUGINS:-$CONF/zsh/rc.d/20-plugins.zsh}
AEROSPACE=${AEROSPACE:-$CONF/aerospace/aerospace.toml}

# --- helpers --------------------------------------------------------------------

term_line()   { grep -F -- 'export TERM=' "$ZPROFILE"; }
iterm2_line() { grep -F -- '.iterm2_shell_integration.zsh' "$PLUGINS"; }

skip() { printf 'skip  %s\n      why:  %s\n' "$1" "$2"; }   # counted neither way

# Runs LINES in /bin/zsh (your login shell) started the way a terminal starts it:
# TERM=xterm-256color, TERM_PROGRAM as given (- for none), no rc files, and a fresh
# HOME whose .iterm2_shell_integration.zsh only counts how often it is sourced.
# Prints the TERM the shell exports and that count, after anything LINES printed.
shell_after() {   # shell_after <TERM_PROGRAM|-> <line>...
  local tp=$1 home out vars=(TERM=xterm-256color PATH=/usr/bin:/bin)
  local probe='print -r -- "TERM=$(printenv TERM) iterm2=$((ITERM2_SOURCED))"'
  shift
  home=$(mktemp -d "${TMPDIR:-/tmp}/rxguards.XXXXXX") || return 1
  echo 'ITERM2_SOURCED=$((ITERM2_SOURCED + 1))' >"$home/.iterm2_shell_integration.zsh"
  [[ $tp == - ]] || vars+=(TERM_PROGRAM="$tp")
  out=$(env -i HOME="$home" "${vars[@]}" /bin/zsh -f -c "$(printf '%s\n' "$@" "$probe")" 2>&1)
  rm -rf "$home"
  printf '%s\n' "$out"
}

# aerospace.toml read with tomllib, as JSON: Rex's rules, iTerm2's rules, the other
# apps sent to a workspace Rex is sent to, and the main-mode keys that switch to it.
aerospace_facts() {
  uv run --quiet --no-project --python '>=3.11' python -c '
import json, sys, tomllib

REX, ITERM2 = "com.superlogical.rex", "com.googlecode.iterm2"
with open(sys.argv[1], "rb") as f:
    cfg = tomllib.load(f)
rules = cfg.get("on-window-detected", [])


def app(rule):
    return rule.get("if", {}).get("app-id")


def moves_to(rule):
    run = rule.get("run", [])
    cmds = run if isinstance(run, list) else [run]
    return {c.split()[-1] for c in cmds if c.split()[:1] == ["move-node-to-workspace"]}


rex = [r for r in rules if app(r) == REX]
dest = set().union(*map(moves_to, rex))
keys = cfg.get("mode", {}).get("main", {}).get("binding", {})
print(json.dumps({
    "rex": rex,
    "iterm2": [r for r in rules if app(r) == ITERM2],
    "shared": sorted({app(r) for r in rules if app(r) != REX and moves_to(r) & dest}, key=str),
    "keys": sorted(k for k, v in keys.items() if v in ["workspace " + d for d in dest]),
}, sort_keys=True))
' "$AEROSPACE"
}

# --- tests: each names the break it catches -------------------------------------

# Break: .zprofile forces TERM=screen-256color in Rex panes too (Rex's terminal
# detection breaks), or the guard is too wide and iTerm2 or tmux lose the override.
t01_term_override_skips_rex_only() {
  local line
  line=$(term_line)
  expect_eq ".zprofile guards the override, the original line intact after ||" \
    "[[ \$TERM_PROGRAM == rex ]] || export TERM='screen-256color'" "$line"
  expect_eq "a Rex pane keeps xterm-256color" "TERM=xterm-256color iterm2=0" "$(shell_after rex "$line")"
  expect_eq "iTerm2 still exports screen-256color" "TERM=screen-256color iterm2=0" "$(shell_after iTerm.app "$line")"
  expect_eq "tmux still exports screen-256color" "TERM=screen-256color iterm2=0" "$(shell_after tmux "$line")"
}

# Break: Rex panes load iTerm2's shell integration (escape codes meant for iTerm2),
# or the guard is too wide and iTerm2 or tmux shells lose it.
t02_iterm_integration_skips_rex_only() {
  local line
  line=$(iterm2_line)
  expect_eq "20-plugins.zsh guards the integration, the original line intact after ||" \
    '[[ $TERM_PROGRAM == rex ]] || source "${HOME}/.iterm2_shell_integration.zsh"' "$line"
  expect_eq "a Rex pane skips it" "TERM=xterm-256color iterm2=0" "$(shell_after rex "$line")"
  expect_eq "iTerm2 still sources it" "TERM=xterm-256color iterm2=1" "$(shell_after iTerm.app "$line")"
  expect_eq "tmux still sources it" "TERM=xterm-256color iterm2=1" "$(shell_after tmux "$line")"
}

# Break: new Rex windows land in Terminal beside iTerm2 (AeroSpace tiles them and
# resizes your tmux window), in a workspace no key reaches, or nowhere; or the edit
# reroutes iTerm2. AeroSpace's own parser checks the file when it is the live config.
t03_aerospace_routes_rex_to_its_own_workspace() {
  local facts live out status
  facts=$(aerospace_facts 2>/dev/null)
  if ! jq -e 'type == "object"' <<<"$facts" >/dev/null 2>&1; then
    bad "aerospace.toml parses (tomllib)" "a parsed config" "$(aerospace_facts 2>&1 | tail -n 1)"
    return
  fi
  ok "aerospace.toml parses (tomllib)"
  expect_eq "new Rex windows move to workspace 6" \
    '[{"if":{"app-id":"com.superlogical.rex"},"run":"move-node-to-workspace 6"}]' "$(jq -c .rex <<<"$facts")"
  expect_eq "no other app moves into it" '[]' "$(jq -c .shared <<<"$facts")"
  expect_eq "alt-6 switches to it" '["alt-6"]' "$(jq -c .keys <<<"$facts")"
  expect_eq "iTerm2 windows still move to Terminal" \
    '[{"if":{"app-id":"com.googlecode.iterm2"},"run":"move-node-to-workspace Terminal"}]' "$(jq -c .iterm2 <<<"$facts")"
  if live=$(aerospace config --config-path 2>/dev/null) && [[ $live -ef $AEROSPACE ]]; then
    out=$(aerospace reload-config --dry-run --no-gui 2>/dev/null)
    status=$?
    expect_eq "AeroSpace finds no error in it (reload-config --dry-run)" "exit 0" "exit $status${out:+: $out}"
  else
    skip "AeroSpace finds no error in it" "the running AeroSpace does not read $AEROSPACE"
  fi
}

# Break: a guard changes what iTerm2 and tmux shells get from these lines: TERM
# exported as screen-256color, then iTerm2's integration sourced once. Same with no
# TERM_PROGRAM at all (ssh, other terminals).
t04_iterm_paths_unchanged() {
  local term iterm2
  term=$(term_line)
  iterm2=$(iterm2_line)
  expect_eq "iTerm2: both lines as before" "TERM=screen-256color iterm2=1" "$(shell_after iTerm.app "$term" "$iterm2")"
  expect_eq "tmux: both lines as before" "TERM=screen-256color iterm2=1" "$(shell_after tmux "$term" "$iterm2")"
  expect_eq "no TERM_PROGRAM: both lines as before" "TERM=screen-256color iterm2=1" "$(shell_after - "$term" "$iterm2")"
}

run_tests
