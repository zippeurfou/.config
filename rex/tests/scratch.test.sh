#!/usr/bin/env bash
# Tests for scratch.lua: Cmd+/ (scratch_toggle) and C-b P (scratch_menu).
# Run: bash ~/.config/rex/tests/scratch.test.sh   (ONLY=t03 for one test)
# Throwaway Rex servers only; see lib.sh for how the live server stays untouched.
# The scratch runs a real login shell, as yours will: the server's environment
# keeps zsh off your files (lib.sh, harness t13). The toggle types its cd there,
# and t03, t07, t08 and t09 type commands there to set it up; that shell's history
# goes to the test server's ZDOTDIR. The menu's picker needs the app: tests pass
# choice=.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# --- helpers --------------------------------------------------------------------

# act, keeping what it printed: a failure then shows the action's own error.
LAST=""
press() { LAST=$(act "$@" 2>&1); }
diag() { [[ -n $LAST ]] && printf '      the action said: %s\n' "$LAST"; return 0; }

# Every pane labeled scratch in the session, one per line:
# "<block> <tab> <layer kind> <layer state> <x> <y> <w> <h>".
scratches() {   # scratches <session>
  inspect "$1" | jq -r '.windows[] | .window_id as $w | .layers[] | . as $l | .blocks[]
    | select(.label == "scratch")
    | "\(.block_id) \($w) \($l.kind) \($l.state // "normal") \($l.bounds | map(tostring) | join(" "))"'
}
scratch_block() { scratches "$1" | awk 'NR == 1 { print $1 }'; }
state_of() { scratches "$1" | awk 'NR == 1 { print $4 }'; }
bounds_of() { scratches "$1" | awk 'NR == 1 { print $5, $6, $7, $8 }'; }

window_of() { inspect "$1" | jq -r --arg b "$2" '.windows[] | select(any(.layers[].blocks[]; .block_id == $b)) | .window_id'; }
focused_in() { inspect "$1" | jq -r --arg w "$2" '.windows[] | select(.window_id == $w) | .focused_block_id // empty'; }
active_tab() { inspect "$1" | jq -r '.active_window_id // empty'; }
panes_in() { inspect "$1" | jq -r --arg w "$2" '[.windows[] | select(.window_id == $w) | .layers[].blocks[].block_id] | join(" ")'; }

# The processes of a pane. These give nothing for an empty id: the CLI reads
# "-b ''" as the focused pane, which could pass a check meant for a scratch that
# was never made.
proc() { [[ -n $1 ]] && rx block call -b "$1" process 2>/dev/null; }
pid_of() { proc "$1" | jq -r '.child.pid // empty'; }   # the process the pane started
cwd_of() { proc "$1" | jq -r '.foreground.cwd // empty'; }
fg_of() { proc "$1" | jq -r '"\(.foreground.name) \(.foreground.cwd)"'; }
in_dir() { [[ $(cwd_of "$1") == "$2" ]]; }
runs() { [[ $(proc "$1" | jq -r '.foreground.name // empty') == "$2" ]]; }   # runs <block> <program>
canonical() { [[ -n $1 ]] && rx block call -b "$1" input_mode 2>/dev/null | jq -e --argjson c "$2" '.canonical == $c' >/dev/null; }
signals() { [[ -n $1 ]] && rx block call -b "$1" input_mode 2>/dev/null | jq -e --argjson s "$2" '.signals == $s' >/dev/null; }   # Ctrl+C sends SIGINT
# zsh in front with its line editor reading: at its prompt. zsh in front reading
# line by line: busy with a builtin such as read. cat in front, reading raw.
# PROGRAM in front, reading keys as they come with Ctrl+C a signal: to
# input_mode, a shell at its prompt.
at_prompt() { runs "$1" zsh && canonical "$1" false; }
reading_a_line() { runs "$1" zsh && canonical "$1" true; }
raw_cat() { runs "$1" cat && canonical "$1" false; }
keys_front() { runs "$1" "$2" && canonical "$1" false && signals "$1" true; }   # keys_front <block> <program>

# The pane's screen shows TEXT: what zsh's line editor holds is drawn there.
on_screen() { [[ -n $1 ]] && rx block call -b "$1" format 2>/dev/null | jq -r '.content // empty' | grep -qF -- "$2"; }
holds() { [[ $(cat "$1" 2>/dev/null) == "$2" ]]; }   # holds <file> <text>
matches() { compgen -G "$1" >/dev/null; }   # matches <glob>: a file matches it

# Types TEXT into BLOCK, as if you typed it there.
type_in() {   # type_in <session> <block> <text>
  rx api call block.method "$(jq -nc --arg s "$1" --arg b "$2" --arg d "$3" \
    '{session_id: $s, block_id: $b, method: "write", args: {data: $d}}')" >/dev/null
}

# Runs COMMAND in the scratch's shell, and waits until it has.
run_in() {   # run_in <session> <block> <command>
  rm -f "$RT/setup-done"
  type_in "$1" "$2" "$3; : >'$RT/setup-done'"$'\r'
  wait_for 5 test -e "$RT/setup-done" || echo "      (harness: '$3' never ran in the scratch)"
}

# A session whose scratch shell gives its place to COMMAND (exec), reading keys
# as they come with Ctrl+C still a signal, which it ignores (trap ''), as a REPL
# survives it. Once Rex shows FRONT in front, Cmd+/ hides the scratch, then opens
# it from a pane in another directory.
exec_then_reopen() {   # exec_then_reopen <session name> <command> <front>
  local s a b sc
  s=$(new_session "$1" "$RT/work/a")
  a=$(first_block "$s")
  b=$(split_in "$s" "$a" "$RT/work/b")
  press scratch_toggle "$s" "$a"
  sc=$(scratch_block "$s")
  wait_for 5 at_prompt "$sc"
  type_in "$s" "$sc" "stty -icanon -echo; trap '' INT; exec $2"$'\r'
  wait_for 5 keys_front "$sc" "$3" || echo "      (harness: $3 never came in front of the scratch, reading keys)"
  press scratch_toggle "$s" "$sc"
  press scratch_toggle "$s" "$b"
}

# An idle pane below PANE, in DIR, in the same tab, started the way --shell=none
# starts one (not through login, whose directory Rex can't read). Prints its id
# once it runs there.
split_in() {   # split_in <session> <pane> <dir>
  local block
  block=$(rx api call session.new_split "$(jq -nc --arg s "$1" --arg b "$2" --arg d "$3" '{session_id: $s, anchor_id: $b,
    direction: "vertical", side: "after", focus: false,
    layout: {block: {flavor: "com.superlogical.terminal.shell",
      options: {command: ["/bin/sleep", "86400"], shell: "none", login: false, cwd: $d}}}}')" |
    jq -r '.block_ids[0]')
  wait_for 3 in_dir "$block" "$3" || echo "harness: the pane in $3 never started there" >&2
  printf '%s\n' "$block"
}

# --- tests: each names the break it catches -------------------------------------

# Break: each Cmd+/ starts another shell (a new layer or pane every time); the
# scratch is not the pane labeled scratch in an 80% x 80% centered floating
# layer; it opens over the active tab instead of the pressing pane's, in your
# home instead of the pressing pane's directory, or without focus.
t01_toggle_creates_then_hides_then_shows_same_shell() {
  start_server
  mkdir -p "$RT/work/a" "$RT/work/b"
  local s b w sc pid
  s=$(new_session t "$RT/work/a")
  b=$(new_tab "$s" second "$RT/work/b")   # not the active tab, so it can't pass by luck
  w=$(window_of "$s" "$b")
  press scratch_toggle "$s" "$b"
  sc=$(scratch_block "$s")
  expect_eq "Cmd+/ opens one pane labeled scratch, floating over the pressing pane's tab, 80% x 80% centered" \
    "${sc:-<none>} $w floating normal 0.1 0.1 0.8 0.8" "$(scratches "$s")"
  expect_eq "it has focus, in the active tab" "$w ${sc:-<none>}" "$(active_tab "$s") $(focused_in "$s" "$w")"
  wait_for 5 at_prompt "$sc"
  expect_eq "it runs your shell, in the pressing pane's directory" "zsh $RT/work/b" "$(fg_of "$sc")"
  pid=$(pid_of "$sc")
  press scratch_toggle "$s" "$sc"   # pressed inside it
  expect_eq "Cmd+/ inside hides it" minimized "$(state_of "$s")"
  press scratch_toggle "$s" "$b"
  expect_eq "Cmd+/ outside shows that same pane again, and nothing new" \
    "${sc:-<none>} $w floating normal 0.1 0.1 0.8 0.8" "$(scratches "$s")"
  expect_eq "with focus" "${sc:-<none>}" "$(focused_in "$s" "$w")"
  expect_eq "running the same shell" "${pid:-<no pid>}" "$(pid_of "$sc")"
}

# Break: Cmd+/ inside the scratch closes its shell, or detaches its pane (out of
# every tab, history and the agent jump no longer see it as scratch), or leaves
# focus in the hidden layer instead of the pane you came from.
t02_toggle_from_inside_hides() {
  start_server
  local s b w sc pid
  s=$(new_session t)
  b=$(first_block "$s")
  w=$(window_of "$s" "$b")
  press scratch_toggle "$s" "$b"
  sc=$(scratch_block "$s")
  wait_for 5 at_prompt "$sc"
  pid=$(pid_of "$sc")
  press scratch_toggle "$s" "$sc"
  expect_eq "its layer is minimized, still in its tab" "${sc:-<none>} $w floating minimized" \
    "$(scratches "$s" | cut -d' ' -f1-4)"
  expect_eq "its shell still runs" "${pid:-<no pid>}" "$(pid_of "$sc")"
  expect_eq "and focus is back on the pane you came from" "$b" "$(focused_in "$s" "$w")"
}

# Break: opening the scratch from a pane in another directory leaves it where it
# was (no cd), types a cd that a space or a quote in the path breaks, or types
# into whatever has the scratch's input: a program in front (the text becomes
# its input), or the shell itself while busy with a builtin, not at its prompt.
t03_follows_directory_at_a_prompt() {
  start_server
  local there="$RT/work/it's here" s a b sc
  mkdir -p "$RT/work/a" "$there"
  s=$(new_session t "$RT/work/a")
  a=$(first_block "$s")
  b=$(split_in "$s" "$a" "$there")
  press scratch_toggle "$s" "$a"
  sc=$(scratch_block "$s")
  wait_for 5 at_prompt "$sc"
  press scratch_toggle "$s" "$sc"
  press scratch_toggle "$s" "$b"
  wait_for 5 in_dir "$sc" "$there"
  expect_eq "opened from another directory at a prompt, it types a cd there" "$there" "$(cwd_of "$sc")"

  # A program in front, reading keys raw as nvim does: cat, which writes
  # whatever reaches it into a file.
  wait_for 5 at_prompt "$sc"
  type_in "$s" "$sc" "stty raw -echo; cat >'$RT/typed'"$'\r'
  wait_for 5 raw_cat "$sc"
  press scratch_toggle "$s" "$sc"
  press scratch_toggle "$s" "$a"
  if wait_for 1 test -s "$RT/typed"; then
    bad "a program in front gets nothing typed" "nothing in $RT/typed" "$(cat "$RT/typed")"
  else
    ok "a program in front gets nothing typed"
  fi
  expect_eq "and the scratch stays in its directory" "$there" "$(cwd_of "$sc")"

  # The shell itself in front, busy: read takes the next line typed.
  raw_cat "$sc" && kill "$(proc "$sc" | jq -r '.foreground.pid')"   # ends cat: back at the prompt
  wait_for 5 at_prompt "$sc"
  type_in "$s" "$sc" "stty sane; read -r line; print -r -- \"\$line\" >'$RT/read'"$'\r'
  wait_for 5 reading_a_line "$sc"
  press scratch_toggle "$s" "$sc"
  press scratch_toggle "$s" "$a"
  if wait_for 1 test -e "$RT/read"; then
    bad "the shell busy with read gets nothing typed either" "no line read" "$(cat "$RT/read")"
  else
    ok "the shell busy with read gets nothing typed either"
  fi
}

# Break: C-b P's sizes are wrong: a step other than 5% a side, an edge pushed out
# of the tab, a size down to nothing (the server refuses it), reset or full
# screen other than 80% centered and the whole tab; a size is lost when the
# scratch hides and shows; an unknown choice resizes anyway; no answer to the
# picker changes something.
t04_menu_resizes_and_resets() {
  start_server
  local s b sc row choice want what i status
  s=$(new_session t)
  b=$(first_block "$s")
  press scratch_toggle "$s" "$b"
  sc=$(scratch_block "$s")
  for row in \
    "up|0.05 0.05 0.9 0.9|size up: 5% out on every side" \
    "up|0 0 1 1|again: the whole tab" \
    "up|0 0 1 1|again: never past the tab's edges" \
    "reset|0.1 0.1 0.8 0.8|reset: 80% x 80% centered" \
    "down|0.15 0.15 0.7 0.7|size down: 5% in on every side" \
    "full|0 0 1 1|full screen: the whole tab" \
    "down|0.05 0.05 0.9 0.9|size down from full screen" \
    "reset|0.1 0.1 0.8 0.8|reset again"; do
    IFS='|' read -r choice want what <<<"$row"
    press scratch_menu "$s" "$sc" "choice=$choice"
    expect_eq "$what" "$want" "$(bounds_of "$s")"
  done
  for i in 1 2 3 4 5 6 7; do press scratch_menu "$s" "$sc" choice=down; done
  expect_eq "size down goes to 10% of the tab, centered" "0.45 0.45 0.1 0.1" "$(bounds_of "$s")"
  press scratch_menu "$s" "$sc" choice=down
  status=$?
  expect_eq "and no further, quietly" "0 0.45 0.45 0.1 0.1" "$status $(bounds_of "$s")"
  press scratch_menu "$s" "$sc" choice=up
  press scratch_toggle "$s" "$sc"
  press scratch_toggle "$s" "$b"
  expect_eq "a size stays when the scratch hides and shows" "normal 0.4 0.4 0.2 0.2" \
    "$(state_of "$s") $(bounds_of "$s")"
  press scratch_menu "$s" "$sc"   # no choice: it asks, and no app is there to answer
  status=$?
  expect_eq "no answer changes nothing, quietly" "0 0.4 0.4 0.2 0.2" "$status $(bounds_of "$s")"
  press scratch_menu "$s" "$sc" choice=huge
  status=$?
  expect_eq "an unknown choice fails and changes nothing" "1 0.4 0.4 0.2 0.2" "$status $(bounds_of "$s")"
}

# Break: Cmd+/ in another tab starts a second shell there, or shows the scratch
# in its old tab, out of sight; or the move drops the size the menu gave it,
# leaves the old tab an empty layer, or leaves focus behind.
t05_toggle_brings_the_shell_to_your_tab() {
  start_server
  local s a b wa wb sc pid
  s=$(new_session t)
  a=$(first_block "$s")
  wa=$(window_of "$s" "$a")
  b=$(new_tab "$s" second)
  wb=$(window_of "$s" "$b")
  press scratch_toggle "$s" "$a"
  sc=$(scratch_block "$s")
  wait_for 5 at_prompt "$sc"
  pid=$(pid_of "$sc")
  press scratch_menu "$s" "$sc" choice=up
  press scratch_toggle "$s" "$sc"   # hidden, in the first tab
  press scratch_toggle "$s" "$b"    # Cmd+/ in the second tab
  expect_eq "the same pane floats over your tab, with its size" "${sc:-<none>} $wb floating normal 0.05 0.05 0.9 0.9" \
    "$(scratches "$s")"
  expect_eq "running the same shell" "${pid:-<no pid>}" "$(pid_of "$sc")"
  expect_eq "your tab is active, the scratch focused" "$wb ${sc:-<none>}" "$(active_tab "$s") $(focused_in "$s" "$wb")"
  expect_eq "and the first tab keeps only its own pane" "$a" "$(panes_in "$s" "$wa")"
}

# Break: the scratch is one for every session: Cmd+/ in a second session reaches
# for the first one's shell (and fails, or changes it) instead of opening its own.
t06_each_session_has_its_own_scratch() {
  start_server
  local one two first second
  one=$(new_session one)
  two=$(new_session two)
  press scratch_toggle "$one" "$(first_block "$one")"
  first=$(scratch_block "$one")
  press scratch_toggle "$two" "$(first_block "$two")"
  second=$(scratch_block "$two")
  expect_eq "the second session opens a scratch of its own" "1 new" \
    "$(scratches "$two" | grep -c .) $([[ -n $second && $second != "$first" ]] && echo new || echo "${second:-none}")"
  expect_eq "and the first keeps its own, as it was" "${first:-<none>} normal" "$(scratch_block "$one") $(state_of "$one")"
}

# Break: opening the scratch from another directory runs a line left half typed
# at its prompt, with the cd added as its last arguments (rm -rf build cd '<dir>'
# deletes that dir), in every zle mode: emacs, vi insert, and vi command, where
# the typed cd becomes vi commands. Ctrl+C must drop that line first.
t07_half_typed_line_never_runs() {
  start_server
  local s a sc mode
  local vi="bindkey -v; KEYTIMEOUT=1; zle-keymap-select() { print -rn -- \$KEYMAP >'$RT/keymap'; }"
  local -A pane
  mkdir -p "$RT/work/a"
  s=$(new_session t "$RT/work/a")
  a=$(first_block "$s")
  for mode in emacs viins vicmd; do   # a pane in a directory of its own for each case
    mkdir -p "$RT/work/$mode"
    pane[$mode]=$(split_in "$s" "$a" "$RT/work/$mode")
  done
  press scratch_toggle "$s" "$a"
  sc=$(scratch_block "$s")
  wait_for 5 at_prompt "$sc"
  for mode in emacs viins vicmd; do
    case $mode in
    emacs) run_in "$s" "$sc" "bindkey -e" ;;   # zsh picked vi from EDITOR=nvim
    viins) run_in "$s" "$sc" "$vi; zle -N zle-keymap-select" ;;   # it reports each keymap it enters
    esac
    type_in "$s" "$sc" "touch '$RT/ran-$mode'"
    wait_for 5 on_screen "$sc" "touch '$RT/ran-$mode'"
    if [[ $mode == vicmd ]]; then
      rm -f "$RT/keymap"
      type_in "$s" "$sc" $'\e'
      wait_for 5 holds "$RT/keymap" vicmd || echo "      (harness: zle never entered vi command mode)"
    fi
    press scratch_toggle "$s" "$sc"
    press scratch_toggle "$s" "${pane[$mode]}"
    wait_for 5 in_dir "$sc" "$RT/work/$mode"
    expect_eq "$mode: the half-typed line never runs, and the cd does" "no file, $RT/work/$mode" \
      "$([[ -e $RT/ran-$mode ]] && echo ran || echo no file), $(cwd_of "$sc")"
  done
}

# Break: a scratch whose shell was replaced by a program that reads keys with
# Ctrl+C still a signal (exec python3, a REPL) gets keys typed into it: to
# input_mode that is a shell at its prompt, so only the shell-name check keeps
# the cd out. (nvim and ssh turn signals off: input_mode alone stops those.)
t08_exec_into_a_program_gets_nothing() {
  start_server
  mkdir -p "$RT/work/a" "$RT/work/b"
  # A plain exec: zsh hands the terminal back to login first, so Rex shows login
  # in front. cat writes what reaches it to a file.
  exec_then_reopen one "/bin/cat >'$RT/typed-cat'" login
  # A program that takes the terminal for itself, as a shell would (another
  # shell, a REPL): only the shell-name check keeps keys out of it.
  cat >"$RT/holder.pl" <<'EOF'
use POSIX;
use IO::Handle;
$SIG{TTOU} = "IGNORE";
setpgid(0, 0);
tcsetpgrp(0, $$);
open(my $out, ">", $ARGV[0]) or die;
$out->autoflush(1);
print $out $c while sysread(STDIN, $c, 1);
EOF
  exec_then_reopen two "$(command -v perl) '$RT/holder.pl' '$RT/typed-perl'" perl
  local what
  for what in cat perl; do
    if wait_for 1 test -s "$RT/typed-$what"; then
      bad "$what in the shell's place gets nothing typed" "an empty $RT/typed-$what" \
        "$(od -c "$RT/typed-$what" | head -n 3)"
    else
      ok "$what in the shell's place gets nothing typed"
    fi
  done
}

# Break: with Ctrl+C sending no signal in the scratch (stty -isig left there),
# opening it from another directory types the Ctrl+C as a plain key, which zle
# inserts or rings the bell on, then the cd: a line left half typed runs with
# the cd added to it. Nothing may be typed then, not even the cd.
t09_no_signals_gets_nothing_typed() {
  start_server
  local s a b sc
  mkdir -p "$RT/work/a" "$RT/work/b"
  s=$(new_session t "$RT/work/a")
  a=$(first_block "$s")
  b=$(split_in "$s" "$a" "$RT/work/b")
  press scratch_toggle "$s" "$a"
  sc=$(scratch_block "$s")
  wait_for 5 at_prompt "$sc"
  run_in "$s" "$sc" "stty -isig"
  wait_for 5 signals "$sc" false || echo "      (harness: Ctrl+C still sends a signal in the scratch)"
  type_in "$s" "$sc" "touch '$RT/ran'"
  wait_for 5 on_screen "$sc" "touch '$RT/ran'"
  press scratch_toggle "$s" "$sc"
  press scratch_toggle "$s" "$b"
  if wait_for 1 matches "$RT/ran*"; then
    bad "the half-typed line never runs" "no $RT/ran*" "$(cd "$RT" && ls -b ran*)"
  else
    ok "the half-typed line never runs"
  fi
  if wait_for 1 on_screen "$sc" "cd '"; then
    bad "nothing is typed, not even the cd" "no cd on the scratch's screen" \
      "$(rx block call -b "$sc" format | jq -r '.content' | grep -F "cd '")"
  else
    ok "nothing is typed, not even the cd"
  fi
  expect_eq "and the scratch stays in its directory" "$RT/work/a" "$(cwd_of "$sc")"
}

run_tests
