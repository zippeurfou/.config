#!/usr/bin/env bash
# Tests for keys.lua (the Cmd layer, Ctrl+1..9, the C-b prefix) and help.lua (the
# C-b ? cheatsheet). The spec is the Keys table of ../README.md, copied into KEYS.
# Run: bash ~/.config/rex/tests/keys.test.sh   (ONLY=t03 for one test)
# Throwaway Rex servers only; see lib.sh for how the live server stays untouched.
# A key press needs the app: these tests read what the server binds each chord to
# (rex keymap) and run the cheatsheet the way a key press does.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# --- the spec -------------------------------------------------------------------

# README's Keys table, one binding per line, in rex.bind spelling: a shifted key is
# written unshifted (C-b $ is ctrl+b>shift+4, C-b N is ctrl+b>shift+n). Columns:
# key after C-b | Cmd or Ctrl key | action | args | cheatsheet label of each chord
KEYS=$(cat <<'EOF'
c|cmd+t|new_tab_named||C-b c|Cmd+T
q|cmd+w|pane.close||C-b q|Cmd+W
v|cmd+d|split_here|{"direction":"right"}|C-b v|Cmd+D
s|shift+cmd+d|split_here|{"direction":"down"}|C-b s|Cmd+Shift+D
1|ctrl+1|client.tab.goto|{"index":1}|C-b 1|Ctrl+1
2|ctrl+2|client.tab.goto|{"index":2}|C-b 2|Ctrl+2
3|ctrl+3|client.tab.goto|{"index":3}|C-b 3|Ctrl+3
4|ctrl+4|client.tab.goto|{"index":4}|C-b 4|Ctrl+4
5|ctrl+5|client.tab.goto|{"index":5}|C-b 5|Ctrl+5
6|ctrl+6|client.tab.goto|{"index":6}|C-b 6|Ctrl+6
7|ctrl+7|client.tab.goto|{"index":7}|C-b 7|Ctrl+7
8|ctrl+8|client.tab.goto|{"index":8}|C-b 8|Ctrl+8
9|ctrl+9|client.tab.goto|{"index":9}|C-b 9|Ctrl+9
b|shift+cmd+[|client.tab.previous||C-b b|Cmd+Shift+[
n|shift+cmd+]|client.tab.next||C-b n|Cmd+Shift+]
shift+,|ctrl+shift+up|client.tab.move.backward||C-b <|Ctrl+Shift+Up
shift+.|ctrl+shift+down|client.tab.move.forward||C-b >|Ctrl+Shift+Down
k|cmd+i|pane.focus|{"direction":"up"}|C-b k|Cmd+I
h|cmd+j|pane.focus|{"direction":"left"}|C-b h|Cmd+J
j|cmd+k|pane.focus|{"direction":"down"}|C-b j|Cmd+K
l|cmd+l|pane.focus|{"direction":"right"}|C-b l|Cmd+L
m|cmd+enter|pane.zoom||C-b m|Cmd+Return
f|cmd+p|projects||C-b f|Cmd+P
tab|cmd+o|sessions||C-b Tab|Cmd+O
p|cmd+/|scratch_toggle||C-b p|Cmd+/
shift+p||scratch_menu||C-b P|
left|cmd+left|history_back||C-b Left|Cmd+Left
right|cmd+right|history_forward||C-b Right|Cmd+Right
up|cmd+up|jump_waiting||C-b Up|Cmd+Up
shift+h||pane.resize|{"direction":"left","amount":5}|C-b H|
shift+j||pane.resize|{"direction":"down","amount":5}|C-b J|
shift+k||pane.resize|{"direction":"up","amount":5}|C-b K|
shift+l||pane.resize|{"direction":"right","amount":5}|C-b L|
o||pane.close_others||C-b o|
,||rename_tab||C-b ,|
shift+4||rename_session||C-b $|
shift+7||client.tab.close||C-b &|
shift+9||session.previous||C-b (|
shift+0||session.next||C-b )|
shift+n||session_here||C-b N|
shift+8||pane.new_floating||C-b *|
[||pane.copy_mode.enter||C-b [|
shift+/||cheatsheet||C-b ?|
r||client.config.reload||C-b r|
ctrl+b||pane.send_key|{"key":"ctrl+b"}|C-b C-b|
EOF
)

# KEYS as "chord|action|args" lines: every C-b chord, or every Cmd/Ctrl key.
prefix_chords() { awk -F'|' '{ print "ctrl+b>" $1 "|" $3 "|" $4 }' <<<"$KEYS"; }
direct_keys()   { awk -F'|' '$2 != "" { print $2 "|" $3 "|" $4 }' <<<"$KEYS"; }

# --- helpers --------------------------------------------------------------------

# A fresh server on the config under test, and what it binds (KEYMAP). The cheatsheet's
# less keeps no history there: quitting it would rewrite your ~/.lesshst.
start_keys() {
  LESSHISTFILE=- start_server
  KEYMAP=$(rx keymap --json)
}

# What CHORD (rex.bind spelling, sequences joined by >) runs outside any mode, as
# {"action","args"} with sorted keys; nothing when it is unbound. The keymap lists
# the binding a press runs first.
binding_of() {   # binding_of <chord>
  jq -cS --arg k "$1" \
    'first(.bindings[] | select(.mode == null and (.keys | join(">")) == $k)) | {action, args: (.args // null)}' \
    <<<"$KEYMAP"
}

# One result for a set of "chord|action|args" lines: every chord bound that way.
expect_binds() {   # expect_binds <description> <lines>
  local chord action args want got wrong=()
  while IFS='|' read -r chord action args; do
    [[ -n $chord ]] || continue
    want=$(jq -cnS --arg a "$action" --argjson x "${args:-null}" '{action: $a, args: $x}')
    got=$(binding_of "$chord")
    [[ $got == "$want" ]] || wrong+=("$chord: want $want, got ${got:-nothing}")
  done <<<"$2"
  if ((${#wrong[@]} == 0)); then ok "$1"; else bad "$1" "every chord as in KEYS" "$(printf '\n        %s' "${wrong[@]}")"; fi
}

# expect_eq for two sets of lines, in any order, blank lines aside. A failure lists only
# the lines GOT lacks (-) and the ones it should not have (+), escape codes shown as \e.
expect_lines() {   # expect_lines <description> <want> <got>
  local d
  d=$(diff <(sed '/^$/d' <<<"$2" | sort) <(sed '/^$/d' <<<"$3" | sort) |
    sed -n -e 's/^< /- /p' -e 's/^> /+ /p' | sed $'s/\e/\\\\e/g')
  if [[ -z $d ]]; then ok "$1"; else bad "$1" "the same lines" "$(printf '\n        %s' "${d//$'\n'/$'\n        '}")"; fi
}

strip_ansi() { sed $'s/\e\\[[0-9;]*m//g'; }

# keys.BINDINGS as JSON, from keys.lua loaded the way init.lua loads it, in a rex do
# script (where its rex.bind calls do nothing).
bindings_json() {
  rx do -e "package.path = rex.args.dir .. '/?.lua;' .. package.path
return { bindings = require('keys').BINDINGS }" --args "$(jq -n --arg dir "${CFG%/*}" '$ARGS.named')" |
    jq -c '.bindings'
}

# The lines the cheatsheet shows under its header: each KEYS row's two chord labels in
# bold cyan, padded to 16 columns, then the note keys.BINDINGS gives that action+args.
sheet_want() {
  local bindings prefix key action args plabel klabel note
  bindings=$(bindings_json)
  while IFS='|' read -r prefix key action args plabel klabel; do
    note=$(jq -r --arg a "$action" --argjson x "${args:-null}" \
      'first(.[]? | select(.action == $a and .args == $x)) | .note' <<<"$bindings" 2>/dev/null)
    printf '  \e[1;36m%-16s\e[0m \e[1;36m%-16s\e[0m %s\n' "$plabel" "$klabel" "$note"
  done <<<"$KEYS"
}

# The terminal in BLOCK shows a line that reads exactly TEXT (colors are not text).
shows_line() { rx block call -b "$1" format 2>/dev/null | jq -r '.content' | sed 's/ *$//' | grep -qxF -- "$2"; }
floating_layers() { inspect "$1" | jq -c '[.windows[].layers[] | select(.kind == "floating") | {layer_id, bounds}]'; }
no_floating_layer() { [[ $(floating_layers "$1") == "[]" ]]; }
shows_end() { rx block call -b "$1" format 2>/dev/null | jq -r '.content' | grep -qF '(END)'; }

# $RT/events, written by rex events -s: following once a title PANE sets (each
# try a new one) arrives there. rang: it holds a bell from BLOCK.
TITLES=0
following() {   # following <pane>
  TITLES=$((TITLES + 1))
  emit "$1" $'\e]2;keys-test-'"$TITLES"$'\e\\'
  grep -qF "keys-test-$TITLES" "$RT/events" 2>/dev/null
}
rang() { grep -F "\"$1\"" "$RT/events" | grep -qF '"name":"bell"'; }   # rang <block>

# --- tests: each names the break it catches -------------------------------------

# Break: a Cmd shortcut does something else than under iTerm2 + tmux (a Rex default
# left in place, such as Cmd+K opening the session switcher, or a typo in an action).
t01_every_cmd_key_resolves() {
  start_keys
  expect_binds "every Cmd key runs its action" "$(direct_keys | awk -F'|' '$1 ~ /cmd/')"
}

# Break: a C-b chord does nothing or the wrong thing: a missing line, a shifted key
# written as typed (C-b $ must be shift+4, C-b N shift+n: Rex ignores case).
t02_every_prefix_key_resolves() {
  start_keys
  expect_binds "every C-b chord runs its action" "$(prefix_chords)"
}

# Break: Ctrl+1..9 stop selecting tabs (bound to the wrong index, or left to the shell),
# so the tmux muscle memory for windows 1-9 is gone.
t03_ctrl_digits_select_tabs() {
  start_keys
  expect_binds "Ctrl+1..9 go to tab 1..9" "$(direct_keys | awk -F'|' '$1 ~ /^ctrl\+[1-9]$/')"
}

# Break: remote tmux (ssh) never gets its prefix: C-b C-b sends nothing, or C-b alone
# is bound, which runs at once and keeps every C-b sequence from starting.
t04_prefix_passthrough() {
  start_keys
  expect_binds "C-b C-b sends C-b to the program" "$(prefix_chords | awk -F'|' '$1 == "ctrl+b>ctrl+b"')"
  expect_eq "C-b alone is not bound" "" "$(binding_of ctrl+b)"
}

# Break: C-b H/J/K/L resize the wrong way or by another amount, or a resize key mode
# stays on after them: Rex modes have no timeout, so H/J/K/L typed later (in nvim)
# would resize instead. Each press resizes once; press C-b again to repeat.
t05_resize_by_5_without_a_sticky_mode() {
  start_keys
  expect_binds "C-b H/J/K/L resize the pane by 5" "$(prefix_chords | awk -F'|' '$2 == "pane.resize"')"
  expect_eq "no key mode, and nothing enters one" "[] []" \
    "$(jq -c '[.modes[]?.name]' <<<"$KEYMAP") $(jq -c '[.bindings[] | select(.mode != null or .action == "client.mode.enter") | .keys | join(">")]' <<<"$KEYMAP")"
}

# Break: the server skips or shadows a binding: a chord it cannot parse, a sequence
# that cannot start, an unbind of a key nothing binds.
t06_no_diagnostics() {
  start_keys
  expect_eq "rex keymap reports no problem" "[]" "$(jq -c '.diagnostics' <<<"$KEYMAP")"
}

# Break: the cheatsheet drifts from the keys: a binding or its note missing, a chord
# written wrong (C-b shift+4 for C-b $), chords not bold cyan in 16 columns. Or a test
# run writes it into your own temp dir, which the live server shares.
t07_cheatsheet_lists_every_binding() {
  start_keys
  local s out file
  s=$(new_session k)
  out=$(act cheatsheet "$s" "$(first_block "$s")")
  file=$(jq -r '.file // empty' <<<"$out" 2>/dev/null)
  if [[ -z $file || ! -s $file ]]; then
    bad "the cheatsheet writes its text to a file" "a file with the text" "${out:-nothing}"
    return
  fi
  expect_eq "the file is in the test server's runtime dir" "$RT" "${file%/*}"
  expect_eq "the header in bold magenta, then a blank line" $'\e[1;35m  rex: prefix (C-b) and Cmd keys\e[0m|' \
    "$(head -n 2 "$file" | paste -sd'|' -)"
  expect_lines "one line per binding: its chords, then its note" "$(sheet_want)" "$(tail -n +3 "$file")"
}

# Break: C-b r reloads into fewer keys, or none (a module failing on a second load,
# require serving a cached keys.lua that binds nothing), or is not Rex's own reload.
t08_reload_keeps_every_key() {
  start_keys
  local before out
  expect_binds "C-b r runs Rex's Reload Config" "$(prefix_chords | awk -F'|' '$1 == "ctrl+b>r"')"
  before=$(jq -cS '[.bindings[] | {keys, mode, action, args}] | sort' <<<"$KEYMAP")
  out=$(rx config reload --json 2>&1)
  expect_eq "the server reads the config again, without a problem" '{"diagnostics":[],"generation":2}' \
    "$(jq -cS '{generation, diagnostics}' <<<"$out" 2>/dev/null || printf '%s' "$out")"
  expect_eq "every binding is as it was" "$before" "$(rx keymap --json | jq -cS '[.bindings[] | {keys, mode, action, args}] | sort')"
}

# Break: the cheatsheet opens elsewhere (a tab, a split) or another size, without focus
# (q then reaches the shell behind it), shows color codes as text (no less -R), or
# stays on screen after less quits. Or the test's less rewrites your ~/.lesshst.
t09_cheatsheet_floats_and_closes_with_less() {
  local s first out file layer block header hist
  hist=$(stat -f '%m %z' "$HOME/.lesshst" 2>&1)
  start_keys
  s=$(new_session k)
  first=$(first_block "$s")
  out=$(act cheatsheet "$s" "$first")
  file=$(jq -r '.file // empty' <<<"$out" 2>/dev/null)
  layer=$(jq -r '.layer_id // empty' <<<"$out" 2>/dev/null)
  block=$(jq -r '.block_id // empty' <<<"$out" 2>/dev/null)
  if [[ -z $layer || -z $block ]]; then
    bad "the cheatsheet opens a floating layer" "its layer and block" "${out:-nothing}"
    return
  fi
  expect_eq "one floating layer, 80% x 80% centered" "[{\"layer_id\":\"$layer\",\"bounds\":[0.1,0.1,0.8,0.8]}]" \
    "$(floating_layers "$s")"
  expect_eq "focused, so your keys reach less" "$block" \
    "$(inspect "$s" | jq -r '.active_window_id as $w | .windows[] | select(.window_id == $w) | .focused_block_id')"
  expect_eq "running less" less "$(rx block call -b "$block" process | jq -r '.foreground.name')"
  header=$(head -n 1 "$file" | strip_ansi)
  if wait_for 3 shows_line "$block" "$header"; then
    ok "less shows the header in color, not its codes (-R)"
  else
    bad "less shows the header in color, not its codes (-R)" "a line reading '$header'" \
      "$(rx block call -b "$block" format | jq -r '.content' | sed -n '/./{p;q;}')"
  fi
  rx send-key -b "$block" q
  wait_for 3 no_floating_layer "$s"
  expect_eq "q quits less and the layer goes, focus back on the pane" "[] $first" \
    "$(floating_layers "$s") $(inspect "$s" | jq -r '.windows[0].focused_block_id')"
  expect_eq "and ~/.lesshst is untouched (mtime, size)" "$hist" "$(stat -f '%m %z' "$HOME/.lesshst" 2>&1)"
}

# Break: the cheatsheet's less rings the bell when you scroll past its end (less
# without -Q), and Rex counts a bell: nothing this config adds may ring one.
t11_cheatsheet_never_rings_the_bell() {
  local s first out block events
  start_keys
  s=$(new_session k)
  first=$(first_block "$s")
  out=$(act cheatsheet "$s" "$first")
  block=$(jq -r '.block_id // empty' <<<"$out" 2>/dev/null)
  if [[ -z $block ]]; then
    bad "the cheatsheet opens" "its block" "${out:-nothing}"
    return
  fi
  rx events -s "$s" --json >"$RT/events" 2>/dev/null &
  events=$!
  wait_for 5 following "$first" || echo "      (harness: rex events never started)"
  rx send-key -b "$block" shift+g   # G: send-key reads a bare G as g
  wait_for 3 shows_end "$block" || echo "      (harness: less never reached (END))"
  rang "$block" && echo "      (harness: less rang before (END))"
  rx send-key -b "$block" j
  if wait_for 2 rang "$block"; then
    bad "scrolling past (END) rings no bell" "no bell event" "$(grep -F '"bell"' "$RT/events")"
  else
    ok "scrolling past (END) rings no bell"
  fi
  kill "$events" 2>/dev/null
}

# Break: a key outside the table is bound: a stray rex.bind the cheatsheet cannot show,
# a leftover draft line, a Rex default the README keeps (Cmd+1..9, Cmd+C) taken over.
t10_nothing_else_is_bound() {
  start_keys
  expect_lines "the keymap holds exactly the KEYS chords" \
    "$( (prefix_chords; direct_keys) | cut -d'|' -f1)" \
    "$(jq -r '.bindings[] | (if .mode then .mode + "/" else "" end) + (.keys | join(">"))' <<<"$KEYMAP")"
}

# Break: Ctrl+Shift+Up / Down stop moving the tab (another action, or the two swapped),
# so they no longer do what C-b < / > do, or what they do under iTerm2 + tmux.
t12_ctrl_shift_up_down_move_the_tab() {
  start_keys
  expect_binds "Ctrl+Shift+Up / Down move the tab left / right" "$(direct_keys | awk -F'|' '$1 ~ /^ctrl\+shift\+/')"
}

run_tests
