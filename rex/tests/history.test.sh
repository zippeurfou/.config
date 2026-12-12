#!/usr/bin/env bash
# Tests for history.lua: Cmd+Left / Cmd+Right, back and forward by tab.
# Run: bash ~/.config/rex/tests/history.test.sh   (ONLY=t03 for one test)
# Throwaway Rex servers only; see lib.sh for how the live server stays untouched.
# Ports tmux/tests/nav-history.test.sh. There is no app here. A move you make with
# the app (a click, Ctrl+N, a session switch) is a focus call on the server, which
# records it in its focus history the way it records the app's; history.lua hears
# nothing of it. A key press runs the action from the pane you are in. Where a
# press took you is read on the server: the tab the action asked the app to show,
# active in its session, and the pane focused in that tab.
#
# The server records more than focus calls: any change to a session, a read with
# session.view or session.list_blocks, and the CLI's -s/-b targeting (rx session
# inspect, rx block call, rx block ls) count as a visit to that session. So checks
# read sessions with session.attach and block.method, which record nothing, never
# with lib.sh's inspect.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# --- helpers --------------------------------------------------------------------

declare -A NAME   # pane id -> a1, b1, ..., for readable checks
AT_S="" AT_B=""   # where you are: session and pane
LAST=""           # what the last action printed

diag() { [[ -n $LAST ]] && printf '      the action said: %s\n' "$LAST"; return 0; }

name_of() { printf '%s' "${NAME[$1]:-${1:-none}}"; }
view_of() { rx api call session.attach "$(jq -nc --arg s "$1" '{session_id: $s}')" | jq -c '.view'; }
win_of() { view_of "$1" | jq -r --arg b "$2" '.windows[] | select(any(.layers[].blocks[]; .block_id == $b)) | .window_id'; }
focused_in() { view_of "$1" | jq -r --arg w "$2" '.windows[] | select(.window_id == $w) | .focused_block_id // empty'; }
shown_tab() { view_of "$1" | jq -r '.active_window_id // empty'; }
first_pane() { view_of "$1" | jq -r '[.windows[0].layers[] | select(.kind == "tiled")][0].blocks[0].block_id'; }

# A throwaway server and no names yet.
fresh() {
  start_server
  NAME=() LAST="" AT_S="" AT_B=""
}

# Sessions a (tabs a1, a2), b (b1), c (c1), as in the tmux suite. You are on a1,
# as the app recorded when it showed it to you.
fixture() {
  fresh
  A=$(new_session a); A1=$(first_pane "$A"); NAME[$A1]=a1
  A2=$(new_tab "$A" a2); NAME[$A2]=a2
  B=$(new_session b); B1=$(first_pane "$B"); NAME[$B1]=b1
  C=$(new_session c); C1=$(first_pane "$C"); NAME[$C1]=c1
  go "$A" "$A1"
}

# Sessions a (a1, with a split a1.right) and b (b1), and nothing else, so a1 is
# the oldest place once both are visited. Sets A, A1, B, B1 and the caller's right.
two_sessions_with_a_split() {
  fresh
  A=$(new_session a); A1=$(first_pane "$A"); NAME[$A1]=a1
  B=$(new_session b); B1=$(first_pane "$B"); NAME[$B1]=b1
  right=$(split_of "$A" "$A1"); NAME[$right]=a1.right
}

# You move with the app to PANE: the server records it, history.lua hears nothing.
go() {   # go <session> <pane>
  rx api call session.focus_block "$(jq -nc --arg s "$1" --arg b "$2" '{session_id: $s, block_id: $b}')" >/dev/null
  AT_S=$1 AT_B=$2
}

# The app shows you PANE and the server never hears of it: a session switch made
# some way its focus history didn't see.
shown() { AT_S=$1 AT_B=$2; }   # shown <session> <pane>

# Presses a history key in the pane you are in. After a move you are where it
# took you: the session it asked the app to show, on the pane focused in that tab.
# Every move must ask the app to show it, or the app stays where it was.
press() {   # press <action>
  local status s w
  LAST=$(act "$1" "$AT_S" "$AT_B" 2>&1)
  status=$?
  s=$(jq -r '.session_id // empty' <<<"$LAST" 2>/dev/null)
  w=$(jq -r '.window_id // empty' <<<"$LAST" 2>/dev/null)
  if ((status == 0)) && [[ -n $s && -n $w ]]; then
    AT_S=$s AT_B=$(focused_in "$s" "$w")
    queued || bad "$1 asks the app to show where it took you" "a queued session.select" "nothing queued"
  fi
  return "$status"
}
back() { press history_back; }
fwd() { press history_forward; }

# Where the last action took you, by name: the pane focused in the tab it asked
# the app to show, provided the server shows that tab in its session.
landed() {
  local s w
  s=$(jq -r '.session_id // empty' <<<"$LAST" 2>/dev/null)
  w=$(jq -r '.window_id // empty' <<<"$LAST" 2>/dev/null)
  [[ -n $s && -n $w ]] || { printf 'nowhere'; return; }
  [[ $(shown_tab "$s") == "$w" ]] || { printf 'a tab its session does not show'; return; }
  name_of "$(focused_in "$s" "$w")"
}
expect_at() { expect_eq "$1" "$2" "$(landed)"; }   # expect_at <description> <pane name>

# Every session's shown tab, by the name of the pane focused there: a press that
# must move nobody leaves this as it was.
state() {
  local s v
  for s in $(rx ls --json | jq -r '.sessions[].session_id'); do
    v=$(view_of "$s")
    printf '%s:%s ' "$(jq -r .label <<<"$v")" \
      "$(name_of "$(jq -r '.active_window_id as $w | .windows[] | select(.window_id == $w) | .focused_block_id // empty' <<<"$v")")"
  done
}

# Presses a history key that must only say MESSAGE: the action fails with that
# text and no session's tab or pane changes.
expect_stays() {   # expect_stays <description> <action> <message>
  local before
  before=$(state)
  press "$2"
  expect_eq "$1" "Error: $3 | $before" "$LAST | $(state)"
}

# A second pane right of PANE in its tab, left unfocused, as a split made in the
# app would be. Prints its id.
split_of() {   # split_of <session> <pane>
  rx api call session.new_split "$(jq -nc --arg s "$1" --arg b "$2" '{session_id: $s, anchor_id: $b,
    direction: "horizontal", side: "after", focus: false,
    layout: {block: {flavor: "com.superlogical.terminal.shell", options: {command: ["/bin/sleep", "86400"], shell: "none"}}}}')" |
    jq -r '.block_ids[0]'
}

# The scratch shell as scratch.lua makes it: a pane labeled scratch in a floating
# layer over a tab, opened with focus, so you are in it. Sets SCRATCH and
# SCRATCH_LAYER.
open_scratch() {   # open_scratch <session> <window>
  local out
  out=$(rx api call session.new_layer "$(jq -nc --arg s "$1" --arg w "$2" '{session_id: $s, window_id: $w,
    bounds: [0.1, 0.1, 0.8, 0.8], focus: true,
    layout: {block: {flavor: "com.superlogical.terminal.shell", options: {command: ["/bin/sleep", "86400"], shell: "none"}}}}')")
  SCRATCH=$(jq -r '.block_ids[0]' <<<"$out")
  SCRATCH_LAYER=$(jq -r '.layer_id' <<<"$out")
  rx api call session.set_block_label "$(jq -nc --arg s "$1" --arg b "$SCRATCH" \
    '{session_id: $s, block_id: $b, label: "scratch"}')" >/dev/null
  NAME[$SCRATCH]=scratch
  AT_S=$1 AT_B=$SCRATCH
}

# scratch.lua's toggle closing it: the layer is hidden, focus goes back to the tab.
hide_scratch() {   # hide_scratch <session>
  rx api call session.set_layer_state "$(jq -nc --arg s "$1" --arg l "$SCRATCH_LAYER" \
    '{session_id: $s, layer_id: $l, state: "minimized"}')" >/dev/null
  AT_S=$1 AT_B=$(focused_in "$1" "$(shown_tab "$1")")
}
layer_state() { view_of "$1" | jq -r --arg l "$SCRATCH_LAYER" '.windows[].layers[] | select(.layer_id == $l) | .state // "normal"'; }

# The program in PANE exits, the way a finished command closes its tab.
end_program() {   # end_program <session> <pane>
  local pid
  pid=$(rx api call block.method "$(jq -nc --arg s "$1" --arg b "$2" '{session_id: $s, block_id: $b, method: "process"}')" |
    jq -r '.foreground.pid // empty')
  [[ -n $pid ]] && kill "$pid"
  wait_for 5 pane_gone "$1" "$2" || echo "      (harness: pane $2 never closed)"
}
pane_gone() { ! view_of "$1" | jq -e --arg b "$2" 'any(.windows[].layers[].blocks[]; .block_id == $b)' >/dev/null; }

# An action moves you to PANE with history.move, as the agent jump and the
# pickers will. Needs the server started on move_config.
move_to() {   # move_to <session> <pane>
  LAST=$(act test_move "$AT_S" "$AT_B" session_id="$1" block_id="$2" 2>&1)
  AT_S=$1 AT_B=$2
}

# The real config plus test_move, which runs history.move. Prints the file's path.
move_config() {
  local f
  f=$(mktemp "${TMPDIR:-/tmp}/rxmove.XXXXXX")
  cat >"$f" <<EOF
package.path = "${CFG%/*}/?.lua;" .. package.path
require("init")
local history = require("history")
rex.action{ name = "test_move", title = "Test Move", args = { session_id = "string", window_id = "string?", block_id = "string?" },
  run = function(ctx, args) return history.move(ctx, args.session_id, args.window_id, args.block_id) end }
EOF
  printf '%s\n' "$f"
}

# --- tests: each names the break it catches -------------------------------------

# Break: the place you were on before your first move is lost, so Cmd+Left after
# Ctrl+2 goes nowhere (tmux t01, NAV-A).
t01_back_returns_to_the_previous_tab() {
  fixture
  go "$A" "$A2"
  back
  expect_at "back undoes a tab switch made with the app (a2 -> a1)" a1
}

# Break: forward does nothing, or isn't the inverse of back (t02, NAV-B).
t02_forward_undoes_back() {
  fixture
  go "$A" "$A2"
  back
  expect_at "back (a2 -> a1)" a1
  fwd
  expect_at "forward undoes back (a1 -> a2)" a2
}

# Break: session switches aren't in the history, back lands in the wrong session,
# or a second back starts again from the newest place instead of going on from
# where the first stopped (t03, NAV-X).
t03_across_sessions() {
  fixture
  go "$A" "$A2"
  go "$B" "$B1"
  go "$C" "$C1"
  back
  expect_at "back crosses sessions (c1 -> b1)" b1
  back
  expect_at "back again (b1 -> a2)" a2
  back
  expect_at "back to the start (a2 -> a1)" a1
  fwd
  expect_at "forward (a1 -> a2)" a2
  fwd
  expect_at "forward across sessions (a2 -> b1)" b1
  fwd
  expect_at "forward to the newest place (b1 -> c1)" c1
}

# Break: a revisited tab keeps its older copy, so walking back stops there twice
# (t04, NAV-U).
t04_each_tab_once() {
  fixture
  go "$A" "$A2"
  go "$B" "$B1"
  go "$A" "$A2"   # revisit: a2 moves to the newest end -> a1 b1 a2
  back
  expect_at "after a revisit, back goes to the place before it (a2 -> b1)" b1
  back
  expect_at "and the old copy is gone (b1 -> a1, not a2)" a1
}

# Break: a move after back keeps what was ahead, so forward lands on it, or back
# goes there instead of to where the move started (t05, NAV-B2).
t05_other_move_drops_forward() {
  fixture
  go "$A" "$A2"
  go "$B" "$B1"
  back
  expect_at "back (b1 -> a2)" a2
  go "$C" "$C1"   # a move from the middle: b1 was ahead
  expect_stays "forward after the move has nothing ahead" history_forward "history: no newer place"
  back
  expect_at "back after the move returns to where it started (c1 -> a2)" a2
  # DIFFERENCE from tmux: Rex's focus history orders places by when you last saw
  # them, so b1 leaves forward but stays an older place; tmux forgot it.
  back
  expect_at "DIFFERENCE: a deeper back still reaches the dropped b1 (tmux: a1)" b1
}

# Break: back tries to go to a closed tab instead of skipping it, or lands on the
# tab its session shows now instead of the one you were on (t06, NAV-P1).
t06_closed_tab_skipped() {
  fixture
  local a3
  a3=$(new_tab "$A" a3); NAME[$a3]=a3   # once a2 closes, session a shows a3, not a1
  go "$A" "$A2"
  go "$B" "$B1"
  go "$C" "$C1"
  end_program "$A" "$A2"   # history: a1 [a2] b1 c1
  back
  expect_at "back (c1 -> b1)" b1
  back
  expect_at "back skips a closed tab (b1 -> a1, a2 is gone)" a1
}

# Break: back tries to go into a killed session instead of skipping it (t07, NAV-P2).
t07_killed_session_skipped() {
  fixture
  go "$B" "$B1"
  go "$C" "$C1"
  go "$A" "$A2"
  rx kill "$B" >/dev/null   # history: a1 [b1] c1 a2
  back
  expect_at "back (a2 -> c1)" c1
  back
  expect_at "back skips a killed session (c1 -> a1, b is gone)" a1
}

# Break: a press at either end fails silently (looks broken) or moves you (t09,
# t10, NAV-E).
t08_ends_show_messages() {
  fresh   # one session: a1 is the oldest place there is
  A=$(new_session a); A1=$(first_pane "$A"); NAME[$A1]=a1
  A2=$(new_tab "$A" a2); NAME[$A2]=a2
  go "$A" "$A1"
  expect_stays "back at the oldest place stays put and says so" history_back "history: no older place"
  go "$A" "$A2"
  expect_stays "forward at the newest place stays put and says so" history_forward "history: no newer place"
  back
  fwd
  expect_stays "forward after back and forward again says so too" history_forward "history: no newer place"
}

# Break: the scratch shell becomes a place: back from c1 lands in it instead of
# the tab you were in, or opening and closing it counts as a move (t12, t13,
# NAV-S1).
t09_scratch_not_recorded() {
  fixture
  go "$B" "$B1"
  open_scratch "$B" "$(win_of "$B" "$B1")"   # you visit the scratch shell over b1
  go "$C" "$C1"                               # and leave it open there
  back
  expect_at "back skips the scratch shell (c1 -> b1's own pane)" b1
  fixture
  go "$A" "$A2"
  open_scratch "$A" "$(win_of "$A" "$A2")"   # opening it over a2 and closing it
  hide_scratch "$A"
  back
  expect_at "is no move at all (a2 -> a1)" a1
}

# Break: history keys pressed in the scratch shell move it, or you behind it
# (t14, NAV-S2).
t10_keys_off_in_scratch() {
  fixture
  go "$A" "$A2"
  open_scratch "$A" "$(win_of "$A" "$A2")"
  expect_stays "back in the scratch shell says it's off there, and nobody moves" \
    history_back "history: off in scratch"
  expect_stays "forward too" history_forward "history: off in scratch"
}

# Break: back lands on the pane you arrived at instead of the one you left, or
# moving between splits adds places (t17, NAV-G).
t11_split_moves_add_nothing() {
  local right
  two_sessions_with_a_split
  go "$A" "$A1"
  go "$A" "$right"   # you move to a1's right split, then away
  go "$B" "$B1"
  back
  expect_at "back lands on the split you left (b1 -> a1's right pane)" a1.right
  expect_stays "splits aren't places: a1 is the oldest" history_back "history: no older place"
  two_sessions_with_a_split
  go "$B" "$B1"
  go "$A" "$A1"
  go "$A" "$right"   # this time you press back right after moving between a1's splits
  back
  expect_at "back from a split skips the tab's other split (a1 -> b1)" b1
  fwd
  expect_at "and forward returns to the split you left (b1 -> a1's right pane)" a1.right
}

# Break: killing the session you are on leaves its tab in the history, so back
# from wherever Rex puts you tries to return to it (t08, NAV-P2).
t12_killing_your_session_is_skipped() {
  fixture
  go "$A" "$A2"
  go "$B" "$B1"
  go "$C" "$C1"
  rx kill "$C" >/dev/null
  shown "$B" "$B1"   # Rex shows you another session, here b
  back
  expect_at "back after killing your own session (b1 -> a2)" a2
  back
  expect_at "and on to the start (a2 -> a1)" a1
}

# Break: back from a session you entered some way the server didn't see skips
# where you came from: a press must count the pane you press in first, and only
# that pane, not the one the server still has focused in its session (t18,
# NAV-C1).
t13_where_you_are_counts_first() {
  fixture
  go "$A" "$A2"
  go "$C" "$C1"
  shown "$B" "$B1"
  back
  expect_at "back returns to where you were before b (b1 -> c1)" c1
  back
  expect_at "and on (c1 -> a2)" a2
  fixture   # the server has you on a1
  go "$C" "$C1"
  shown "$A" "$A2"   # then the app shows you a2, which the server never saw
  back
  expect_at "back from a2 returns to c1, not to a1 the server still had (a2 -> c1)" c1
}

# Break: walking back past a tab whose other split you used earlier lands on that
# split: the tab comes back twice and its pane flips. Rex's focus history dedupes
# panes, not tabs (NAV-U, NAV-G).
t14_older_split_of_a_passed_tab_is_left_alone() {
  fixture   # you are on a1's left pane
  local right
  right=$(split_of "$A" "$A1"); NAME[$right]=a1.right
  go "$B" "$B1"
  go "$A" "$right"
  go "$C" "$C1"   # history: a1 b1 a1.right c1
  back
  expect_at "back (c1 -> a1's right pane)" a1.right
  back
  expect_at "back (a1 -> b1)" b1
  expect_stays "a1 doesn't come back, and keeps its right pane" history_back "history: no older place"
  go "$C" "$C1"
  back
  expect_at "and the skipped split left no trace: back from c1 returns to b1" b1
}

# Break: walking back past a tab where you once opened the scratch shell lands in
# the hidden shell, shows it again, or stops there (NAV-S1).
t15_hidden_scratch_stays_hidden() {
  fixture
  go "$B" "$B1"
  open_scratch "$B" "$(win_of "$B" "$B1")"
  hide_scratch "$B"   # hidden again, focus back on b1
  go "$A" "$A2"
  go "$B" "$B1"
  go "$C" "$C1"       # history: a1 b1 [scratch] b1 a2 b1 c1
  back
  expect_at "back (c1 -> b1)" b1
  back
  expect_at "back (b1 -> a2)" a2
  back
  expect_at "back passes the hidden scratch shell (a2 -> a1)" a1
  expect_eq "which stays hidden" minimized "$(layer_state "$B")"
  expect_eq "and b1's tab keeps its own pane" b1 "$(name_of "$(focused_in "$B" "$(win_of "$B" "$B1")")")"
}

# Break: a config reload (C-b r) loses where you were, so back after it goes
# nowhere (t15, t16, NAV-M2, NAV-I).
t16_reload_keeps_the_past() {
  fixture
  go "$A" "$A2"
  go "$B" "$B1"
  rx config reload >/dev/null
  back
  expect_at "after a reload, back still returns (b1 -> a2)" a2
  rx config reload >/dev/null
  # DIFFERENCE from tmux: the walk lives in Lua and a reload drops it; tmux kept
  # its list in server options.
  expect_stays "DIFFERENCE: after a reload, forward has nothing ahead (tmux: b1)" \
    history_forward "history: no newer place"
}

# Break: a move made by an action (the agent jump, the pickers) doesn't happen on
# the server, isn't shown by the app, can't be undone, keeps what was ahead when
# it changes tab, or drops it when it stays in your tab (history.move, a08,
# NAV-B2, ATT-J8).
t17_moves_by_actions() {
  local cfg right
  cfg=$(move_config)
  CFG=$cfg fixture
  go "$A" "$A2"
  go "$B" "$B1"
  back
  expect_at "back (b1 -> a2)" a2
  right=$(split_of "$A" "$A2"); NAME[$right]=a2.right
  move_to "$A" "$right"   # the agent jump into a split of the tab you are on
  expect_at "history.move takes you to its pane (a2 -> a2's right pane)" a2.right
  if queued; then ok "and asks the app to show it"; else bad "and asks the app to show it" "queued" "not queued"; fi
  fwd
  expect_at "a move within your tab is no move: forward still works (a2 -> b1)" b1
  back
  expect_at "back lands on the pane the move left you on (b1 -> a2.right)" a2.right
  move_to "$C" "$C1"
  expect_at "history.move across sessions (a2 -> c1)" c1
  go "$A" "$right"   # and straight back with the app
  expect_stays "a move to another tab dropped what was ahead" history_forward "history: no newer place"
  back
  expect_at "back undoes your way back (a2 -> c1)" c1
  rm -f "$cfg"
}

# Break: back after Cmd+T skips the pane you pressed it in when you got there some
# way the server didn't see: new_tab_named must record before it moves.
t18_new_named_tab_can_be_undone() {
  fixture
  go "$C" "$C1"
  shown "$B" "$B1"
  LAST=$(act new_tab_named "$AT_S" "$AT_B" name=work 2>&1)
  AT_S=$B AT_B=$(focused_in "$B" "$(shown_tab "$B")")
  NAME[$AT_B]=work
  expect_eq "you are in the new tab" work "$(view_of "$B" | jq -r '.active_window_id as $w | .windows[] | select(.window_id == $w) | .label')"
  back
  expect_at "back returns to the pane you pressed Cmd+T in (work -> b1)" b1
}

# Break: back after C-b N skips the pane you pressed it in when you got there some
# way the server didn't see: session_here must record before it moves.
t19_session_here_can_be_undone() {
  fixture
  mkdir -p "$RT/x/proj"
  local p p1 s
  p=$(new_session src "$RT/x/proj"); p1=$(first_pane "$p"); NAME[$p1]=src
  go "$C" "$C1"
  shown "$p" "$p1"
  LAST=$(act session_here "$AT_S" "$AT_B" 2>&1)
  s=$(rx ls --json | jq -r 'first(.sessions[] | select(.label == "proj")) | .session_id')
  shown "$s" "$(first_pane "$s")"   # the app shows you the new session
  NAME[$AT_B]=proj
  back
  expect_at "back returns to the pane you pressed C-b N in (proj -> src)" src
}

# Pins a DIFFERENCE from tmux (NAV-R2, t11): Rex's focus history can't tell your
# moves from a script's, so a tab change in a session you aren't on counts as a
# visit when your own rex command makes it. A change here means the difference
# moved: update README "Differences".
t20_background_tab_change_counts() {
  fixture
  go "$B" "$B1"
  rx api call session.focus_window "$(jq -nc --arg s "$A" --arg w "$(win_of "$A" "$A2")" \
    '{session_id: $s, window_id: $w}')" >/dev/null   # a script switches a's tab; you stay on b1
  back
  expect_at "DIFFERENCE: back goes to the tab a script showed (b1 -> a2; tmux: a1)" a2
}

# Break: back or forward within a walk goes to a tab or session that closed after
# the walk passed it, instead of skipping it (NAV-P1, NAV-P2).
t21_walk_skips_what_closed_since() {
  fixture
  go "$A" "$A2"
  go "$B" "$B1"
  go "$C" "$C1"
  back
  back
  back
  expect_at "walked back to the start (c1 -> b1 -> a2 -> a1)" a1
  rx kill "$B" >/dev/null
  fwd
  fwd
  expect_at "forward skips a session killed since (a2 -> c1, b is gone)" c1
  end_program "$A" "$A2"
  back
  expect_at "back skips a tab closed since (c1 -> a1, a2 is gone)" a1
}

# Break: a landing back skips (an older split of a tab the walk passed) leaves its
# session showing that tab, while you are in another session.
t22_skipped_landing_leaves_its_session_alone() {
  fixture   # you are on a1's left pane
  local right
  right=$(split_of "$A" "$A1"); NAME[$right]=a1.right
  go "$B" "$B1"
  go "$A" "$A2"
  go "$A" "$right"
  go "$C" "$C1"   # history: a1 b1 a2 a1.right c1
  back
  back
  back
  expect_at "walked back (c1 -> a1.right -> a2 -> b1)" b1
  expect_stays "a1's left pane doesn't come back, and session a still shows a2" \
    history_back "history: no older place"
}

# Pins a DIFFERENCE from tmux (NAV-B2): Rex tells an action nothing about moves
# made with the app, so a trip with the app that ends on the tab a walk is on goes
# unseen and the walk resumes; tmux recorded the trip. A change here means the
# difference moved: update README "Differences".
t23_walk_resumes_after_a_round_trip() {
  local right
  two_sessions_with_a_split
  go "$A" "$A1"
  go "$B" "$B1"
  back
  expect_at "back (b1 -> a1)" a1
  go "$B" "$B1"
  go "$A" "$A1"   # to b1 and straight back with the app
  expect_stays "DIFFERENCE: the walk resumes at its oldest place (tmux: back to b1)" \
    history_back "history: no older place"
}

run_tests
