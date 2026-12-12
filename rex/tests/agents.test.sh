#!/usr/bin/env bash
# Tests for agents.lua: Cmd+Up, the jump to the agent waiting longest, and the
# waiting counts the Cmd+O picker shows.
# Run: bash ~/.config/rex/tests/agents.test.sh   (ONLY=t03 for one test)
# Throwaway Rex servers only; see lib.sh for how the live server stays untouched.
# Ports tmux/tests/agent-attention.test.sh. An agent is a stand-in named opencode
# with an OSC 7501 record: blocked, working or idle as opencode's own root record,
# done or error as the rex-attention plugin's id=done record. lib.sh's fake_agent
# runs it as the pane's program; shell_agent here starts it from a shell, as you
# do. A key press runs the action from the pane you are in; where it took you is
# read on the server, quietly (quiet.sh).
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
source "$LIB_DIR/quiet.sh"

# --- helpers --------------------------------------------------------------------

# The real config plus test_waiting and test_counts, which return agents.waiting
# for the pane they run in and agents.waiting_counts. Prints the file's path.
agents_config() {
  local f
  f=$(mktemp "${TMPDIR:-/tmp}/rxagents.XXXXXX")
  cat >"$f" <<EOF
package.path = "${CFG%/*}/?.lua;" .. package.path
require("init")
local agents = require("agents")
rex.action{ name = "test_waiting", title = "Test Waiting", run = function(ctx) return { list = agents.waiting(ctx) } end }
rex.action{ name = "test_counts", title = "Test Counts", run = function() return { counts = agents.waiting_counts() } end }
EOF
  printf '%s\n' "$f"
}
AGENTS_CFG=$(agents_config)

# A throwaway server on that config, session a with one pane (a1), and no other
# names yet. Sets A and A1.
fixture() {
  CFG=$AGENTS_CFG start_server
  NAME=() LAST="" AT_S="" AT_B=""
  A=$(new_session a); A1=$(first_pane "$A"); NAME[$A1]=a1
}

jump() { press jump_waiting; }

# agents.waiting from the pane you are in, as "name:state" in its order.
waiting_list() {
  local out b st items=()
  out=$(act test_waiting "$AT_S" "$AT_B" 2>&1) || { printf '%s' "$out"; return; }
  while read -r b st; do items+=("$(name_of "$b"):$st"); done < <(
    jq -r '.list // [] | if type == "array" then .[] | "\(.block_id) \(.state)" else empty end' <<<"$out")
  printf '%s' "${items[*]}"
}

# agents.waiting_counts, as "label=N" sorted by session label.
counts() {
  local out labels
  out=$(act test_counts "$AT_S" "$AT_B" 2>&1) || { printf '%s' "$out"; return; }
  labels=$(rx ls --json | jq -c '[.sessions[] | {key: .session_id, value: .label}] | from_entries')
  jq -r --argjson l "$labels" '.counts // {} | if type == "object" then to_entries
    | map("\($l[.key] // .key)=\(.value)") | sort | join(" ") else "" end' <<<"$out"
}

records() { block_method "$1" "$2" program_status | jq -r '[.records[].state] | join(" ")'; }
holds() { [[ $(records "$1" "$2") == "$3" ]]; }   # holds <session> <pane> <states>
front() { block_method "$1" "$2" process | jq -r '.foreground.name // empty'; }
updated_of() { block_method "$1" "$2" program_status | jq -r '[.records[] | select(.id == "done")][0].updated_at // empty'; }
changed() { local now; now=$(updated_of "$1" "$2"); [[ -n $now && $now != "$3" ]]; }

# The agent finishes another turn, as the plugin reports it (clear when the turn
# starts, done when it ends): the same state, a newer updated_at.
renew() {   # renew <session> <pane>
  local before
  before=$(updated_of "$1" "$2")
  emit_quiet "$1" "$2" $'\e]7501;state=clear:id=done\e\\'
  emit_quiet "$1" "$2" $'\e]7501;state=done:id=done:app=opencode\e\\'
  wait_for 3 changed "$1" "$2" "$before" || echo "      (harness: the record of $2 never changed)"
}

# The program fake_agent runs: a copy of gsleep named opencode.
stand_in() { [[ -x $RT/bin/opencode ]] || { mkdir -p "$RT/bin" && cp "$(command -v gsleep)" "$RT/bin/opencode"; }; }
fronts() { [[ $(rx block call -b "$1" process 2>/dev/null | jq -r '.foreground.name') == "$2" ]]; }

# A tab LABEL where a shell started the fake opencode, as yours does, and it
# finished a turn: bash is the pane's program, the stand-in runs in front (set -m
# gives it a process group of its own, as an interactive shell does). When it
# goes, bash takes the front back and execs a sleep. Prints its pane id.
shell_agent() {   # shell_agent <session> <label>
  local pane
  stand_in
  pane=$(rx window new -s "$1" "$2" --focus=false --shell=none --json -- \
    /bin/bash -c "set -m; '$RT/bin/opencode' 86400; exec /bin/sleep 86400" | jq -r '.block_ids[0]')
  wait_for 3 runs_stand_in "$pane" || echo "harness: $pane never ran the fake opencode" >&2
  emit "$pane" $'\e]7501;state=done:id=done:app=opencode\e\\'
  wait_for 3 has_record "$pane" done || echo "harness: $pane never showed a done record" >&2
  printf '%s\n' "$pane"
}

# A shell_agent whose opencode then went away (a crash, a quit to the shell): its
# done record stays, a sleep is in front now. Prints its pane id.
dead_agent() {   # dead_agent <session>
  local pane
  pane=$(shell_agent "$1" dead)
  kill "$(rx block call -b "$pane" process | jq -r '.foreground.pid')"
  wait_for 3 fronts "$pane" sleep || echo "harness: $pane never went back to a sleep" >&2
  printf '%s\n' "$pane"
}

# A pane running COMMAND, for new_split and new_layer. login false, as rx's
# --shell=none sends it: else /usr/bin/login runs the command and, leading its
# process group, is the program in front.
pane_running() {   # pane_running <command...>
  jq -nc '{block: {flavor: "com.superlogical.terminal.shell", options: {command: $ARGS.positional, shell: "none", login: false}}}' \
    --args "$@"
}

# A second pane right of PANE in its tab, left unfocused. Prints its id.
split_of() {   # split_of <session> <pane>
  rx api call session.new_split "$(jq -nc --arg s "$1" --arg b "$2" --argjson l "$(pane_running /bin/sleep 86400)" \
    '{session_id: $s, anchor_id: $b, direction: "horizontal", side: "after", focus: false, layout: $l}')" |
    jq -r '.block_ids[0]'
}

label_scratch() {   # label_scratch <session> <pane>
  rx api call session.set_block_label "$(jq -nc --arg s "$1" --arg b "$2" \
    '{session_id: $s, block_id: $b, label: "scratch"}')" >/dev/null
}

# The scratch shell as scratch.lua makes it: a pane labeled scratch in a floating
# layer over a tab, opened with focus, so you are in it.
open_scratch() {   # open_scratch <session> <window>
  local pane
  pane=$(rx api call session.new_layer "$(jq -nc --arg s "$1" --arg w "$2" --argjson l "$(pane_running /bin/sleep 86400)" \
    '{session_id: $s, window_id: $w, bounds: [0.1, 0.1, 0.8, 0.8], focus: true, layout: $l}')" |
    jq -r '.block_ids[0]')
  label_scratch "$1" "$pane"
  NAME[$pane]=scratch
  AT_S=$1 AT_B=$pane
}

# A session's scratch shell, hidden, with a fake opencode in it that finished a
# turn. Sets SCRATCH and SCRATCH_LAYER.
scratch_agent() {   # scratch_agent <session>
  local out
  stand_in
  out=$(rx api call session.new_layer "$(jq -nc --arg s "$1" --arg w "$(shown_tab "$1")" \
    --argjson l "$(pane_running "$RT/bin/opencode" 86400)" \
    '{session_id: $s, window_id: $w, bounds: [0.1, 0.1, 0.8, 0.8], focus: false, layout: $l}')")
  SCRATCH=$(jq -r '.block_ids[0]' <<<"$out")
  SCRATCH_LAYER=$(jq -r '.layer_id' <<<"$out")
  NAME[$SCRATCH]=scratch
  label_scratch "$1" "$SCRATCH"
  rx api call session.set_layer_state "$(jq -nc --arg s "$1" --arg l "$SCRATCH_LAYER" \
    '{session_id: $s, layer_id: $l, state: "minimized"}')" >/dev/null
  wait_for 3 runs_stand_in "$SCRATCH" || echo "harness: the scratch shell never ran the fake opencode" >&2
  emit "$SCRATCH" $'\e]7501;state=done:id=done:app=opencode\e\\'
  wait_for 3 has_record "$SCRATCH" done || echo "harness: the scratch shell never showed a done record" >&2
}
layer_state() { view_of "$1" | jq -r --arg l "$2" '.windows[].layers[] | select(.layer_id == $l) | .state // "normal"'; }

# --- tests: each names the break it catches -------------------------------------

# Break: the jump puts a finished turn ahead of a prompt waiting for your answer,
# or never goes to prompts (blocked) at all (ATT-J4).
t01_blocked_before_done() {
  fixture
  B=$(new_session b); C=$(new_session c)
  X=$(fake_agent "$B"); NAME[$X]=x            # done, and older
  Y=$(fake_agent "$C" blocked); NAME[$Y]=y
  go "$A" "$A1"
  jump
  expect_at "a prompt goes before a finished turn, though it is newer (a1 -> y)" y
}

# Break: the jump orders agents by when their pane was made, or newest first, or
# ranks a failed turn (error) apart from a finished one (ATT-J4, a06).
t02_oldest_first() {
  fixture
  B=$(new_session b); C=$(new_session c)
  D1=$(fake_agent "$B"); NAME[$D1]=d1
  D2=$(fake_agent "$C"); NAME[$D2]=d2
  E=$(fake_agent "$B" error); NAME[$E]=e
  renew "$B" "$D1"   # d1 finishes another turn: its pane is the oldest, its record the newest
  go "$A" "$A1"
  expect_eq "agents.waiting: done and error by the age of their record, oldest first" \
    "d2:done e:error d1:done" "$(waiting_list)"
  expect_eq "each entry names the agent's session, tab and pane, its state and its record's time" \
    "$C $(win_of "$C" "$D2") $D2 done $(updated_of "$C" "$D2")" \
    "$(act test_waiting "$AT_S" "$AT_B" | jq -r '.list[0] | "\(.session_id) \(.window_id) \(.block_id) \(.state) \(.updated_at)"')"
  jump
  expect_at "the jump goes to the agent waiting longest (a1 -> d2)" d2
}

# Break: the jump stays in your session, shows the agent's tab but leaves you on
# that tab's other pane, or never asks the app to follow (ATT-J7, a06).
t03_across_sessions() {
  fixture
  B=$(new_session b); B1=$(first_pane "$B"); NAME[$B1]=b1
  X=$(fake_agent "$B"); NAME[$X]=x
  R=$(split_of "$B" "$X"); NAME[$R]=x.right
  focus_on "$B" "$R"    # the agent's tab last used its other pane,
  focus_on "$B" "$B1"   # and session b shows its first tab
  expect_eq "before: b shows b1, and the agent's tab is on x.right" "b1 x.right" \
    "$(name_of "$(focused_in "$B" "$(shown_tab "$B")")") $(name_of "$(focused_in "$B" "$(win_of "$B" "$X")")")"
  go "$A" "$A1"
  jump
  expect_at "the jump takes you to the agent's session, tab and pane (a1 -> x)" x
}

# Break: pressing Cmd+Up in an agent's pane that still shows its done goes
# nowhere: the jump picks the pane you are in (Rex keeps done up while you look).
t04_skips_current_pane() {
  fixture
  B=$(new_session b)
  X=$(fake_agent "$B"); NAME[$X]=x   # waits longest
  Y=$(fake_agent "$B"); NAME[$Y]=y
  go "$B" "$X"
  jump
  expect_at "the jump skips the pane you are in (x -> y)" y
}

# Break: a done record outlives its opencode (its owner still reads opencode), so
# the jump takes you to a pane where the agent is gone; or liveness reads the
# pane's own program, the shell you started opencode from (ATT-X2, a05).
t05_dead_agent_ignored() {
  fixture
  B=$(new_session b)
  D=$(dead_agent "$B"); NAME[$D]=dead   # older
  L=$(shell_agent "$B" live); NAME[$L]=live
  expect_eq "before: the dead agent's done record is still there, a sleep in front" "done sleep" \
    "$(records "$B" "$D") $(front "$B" "$D")"
  expect_eq "before: the live one runs in front of the shell that started it" "bash opencode" \
    "$(block_method "$B" "$L" process | jq -r '"\(.child.name) \(.foreground.name)"')"
  go "$A" "$A1"
  jump
  expect_at "the jump passes a done record whose opencode is gone (a1 -> live)" live
}

# Break: with nobody waiting the jump moves you, or fails without a word; or an
# agent at work (working) or at rest (idle) counts as waiting, or a done another
# program left in an agent's pane does (ATT-J5, a07).
t06_none_waiting_message() {
  fixture
  B=$(new_session b)
  W=$(fake_agent "$B" working); NAME[$W]=working
  I=$(fake_agent "$B" idle); NAME[$I]=idle
  emit_quiet "$B" "$I" $'\e]7501;state=done:id=build:app=make\e\\'
  wait_for 3 holds "$B" "$I" "idle done" || echo "      (harness: make's record never showed)"
  expect_eq "before: both run opencode, with their records (and make's)" "working opencode idle done opencode" \
    "$(records "$B" "$W") $(front "$B" "$W") $(records "$B" "$I") $(front "$B" "$I")"
  go "$A" "$A1"
  expect_stays "with only working and idle agents it says so, and nobody moves" jump_waiting "agents: none waiting"
}

# Break: Cmd+Up in the scratch shell moves it, or you behind it (ATT-J2, a11).
t07_off_in_scratch() {
  fixture
  B=$(new_session b)
  X=$(fake_agent "$B"); NAME[$X]=x
  go "$A" "$A1"
  open_scratch "$A" "$(win_of "$A" "$A1")"
  expect_stays "in the scratch shell it says it's off there, and nobody moves" jump_waiting "agents: off in scratch"
}

# Break: Cmd+Left after Cmd+Up doesn't return to where you pressed it, because
# the jump didn't record it (you got there some way the server didn't see), or
# the jump adds places of its own (ATT-J8, a08).
t08_jump_is_a_history_entry() {
  fixture
  B=$(new_session b); B1=$(first_pane "$B"); NAME[$B1]=b1
  C=$(new_session c)
  X=$(fake_agent "$C"); NAME[$X]=x
  go "$B" "$B1"
  shown "$A" "$A1"   # then the app shows you a1, which the server never saw
  jump
  expect_at "the jump (a1 -> x)" x
  press history_back
  expect_at "back returns to where you pressed Cmd+Up (x -> a1)" a1
  press history_back
  expect_at "and the jump left no other place behind (a1 -> b1)" b1
}

# Break: pressing again goes back to the agent you just saw instead of the next
# one, or an agent you visited never counts again after its next turn (ATT-J7, a07).
t09_visited_target_skipped_until_it_changes() {
  fixture
  B=$(new_session b); C=$(new_session c)
  X=$(fake_agent "$B"); NAME[$X]=x
  Y=$(fake_agent "$C"); NAME[$Y]=y
  go "$A" "$A1"
  jump
  expect_at "the jump (a1 -> x)" x
  go "$A" "$A1"   # back to a1 with the app
  jump
  expect_at "a second press skips x, already visited (a1 -> y)" y
  go "$A" "$A1"
  expect_stays "with both visited, none is waiting" jump_waiting "agents: none waiting"
  renew "$B" "$X"
  jump
  expect_at "x counts again once it reports anew (a1 -> x)" x
}

# Break: the Cmd+O picker's "● N" counts the wrong session or states (working,
# idle, a dead agent), or keeps counting an agent the jump took you to (ATT-D1,
# a01, a02, a05, a06).
t10_counts_per_session() {
  fixture
  B=$(new_session b); C=$(new_session c); D=$(new_session d)
  P=$(fake_agent "$A" blocked); NAME[$P]=a.blocked
  Q=$(fake_agent "$A"); NAME[$Q]=a.done
  E=$(fake_agent "$B" error); NAME[$E]=b.error
  W=$(fake_agent "$C" working)
  I=$(fake_agent "$C" idle)
  G=$(dead_agent "$D")
  expect_eq "before: c's agents work and rest, d's opencode is gone and left its done" \
    "working idle done sleep" "$(records "$C" "$W") $(records "$C" "$I") $(records "$D" "$G") $(front "$D" "$G")"
  go "$A" "$A1"
  expect_eq "blocked, done and error count, per session; working, idle and dead agents don't" \
    "a=2 b=1" "$(counts)"
  jump
  expect_at "the jump (a1 -> a.blocked)" a.blocked
  expect_eq "the agent it took you to stops counting" "a=1 b=1" "$(counts)"
}

# Break: the jump opens a hidden scratch shell to reach an agent in it, and there
# Cmd+Left is off, so you can't go back (README: the agent jump ignores scratch).
t11_scratch_agent_ignored() {
  fixture
  B=$(new_session b)
  scratch_agent "$B"
  expect_eq "before: the hidden scratch shell runs opencode, which finished a turn" "minimized done opencode" \
    "$(layer_state "$B" "$SCRATCH_LAYER") $(records "$B" "$SCRATCH") $(front "$B" "$SCRATCH")"
  go "$A" "$A1"
  expect_stays "an agent in a scratch shell is not one the jump goes to" jump_waiting "agents: none waiting"
  expect_eq "its scratch shell stays hidden" minimized "$(layer_state "$B" "$SCRATCH_LAYER")"
  expect_eq "and it doesn't count" "" "$(counts)"
}

# Break: computing who waits (every Cmd+Up, every Cmd+O) reads the sessions in a
# way the server counts as visits, so Cmd+Left walks through them.
t12_waiting_reads_leave_the_focus_history_alone() {
  fixture
  local action fn found got
  B=$(new_session b); B1=$(first_pane "$B"); NAME[$B1]=b1
  C=$(new_session c); D=$(new_session d)
  fake_agent "$C" blocked >/dev/null
  fake_agent "$C" >/dev/null
  fake_agent "$D" error >/dev/null
  fake_agent "$D" working >/dev/null
  for action in test_waiting test_counts; do
    fn=waiting; [[ $action == test_counts ]] && fn=waiting_counts
    go "$A" "$A1"
    go "$B" "$B1"   # the newest places: a1, then b1
    LAST=$(act "$action" "$B" "$B1" 2>&1)
    got=$(one_back)   # a1, unless the reads put other places on top
    found=$(jq -r 'if has("list") then .list | length else [.counts[]?] | add end' <<<"$LAST" 2>/dev/null)
    expect_eq "agents.$fn found the three agents waiting" 3 "$found"
    expect_eq "and visited no session reading them (back from b1 goes to a1)" a1 "$(name_of "$got")"
  done
}

# Break: the pane you press Cmd+Up in is never marked seen, so after the jump the
# next press sends you back to the agent you just read there, and "● N" keeps
# counting it (ATT-J7, ATT-S4: tmux never sent you back to a pane you had been on).
t13_the_pane_you_press_in_is_seen() {
  fixture
  B=$(new_session b)
  X=$(fake_agent "$B"); NAME[$X]=x   # waits longest; you got there without the jump
  Y=$(fake_agent "$B"); NAME[$Y]=y
  go "$B" "$X"
  jump
  expect_at "the jump leaves x for the next agent (x -> y)" y
  expect_eq "x, which you saw, stops counting" "" "$(counts)"
  expect_stays "pressing again doesn't send you back to x" jump_waiting "agents: none waiting"
  fixture   # x alone this time
  B=$(new_session b)
  X=$(fake_agent "$B"); NAME[$X]=x
  go "$B" "$X"
  expect_stays "pressing in the only agent waiting says none waiting" jump_waiting "agents: none waiting"
  expect_eq "and marks it seen all the same: it stops counting" "" "$(counts)"
}

# Break: agents.waiting(ctx), the Lua interface the pickers read, lists the pane
# it is asked from, so a caller asking from where you are is offered that pane.
# (The jump marks that pane seen as well, so only this catches it.)
t14_waiting_leaves_out_the_pane_you_ask_from() {
  fixture
  B=$(new_session b)
  X=$(fake_agent "$B"); NAME[$X]=x
  Y=$(fake_agent "$B"); NAME[$Y]=y
  go "$B" "$X"
  expect_eq "agents.waiting from x lists the other agents only" "y:done" "$(waiting_list)"
}

# Break: a record without updated_at (a server that leaves it out) makes the sort
# compare nil with a string and raise, so Cmd+Up and Cmd+O fail for every agent;
# or its agent never counts (it reads as already seen). The server always sends
# it, so this runs agents.lua in a rex do script, on a rex.call that answers like
# a server that doesn't.
t15_a_record_without_a_time_still_counts() {
  start_server
  local script out
  script=$(cat <<'EOF'
package.path = rex.args.dir .. "/?.lua;" .. package.path
-- Session s, one tab, three panes running opencode. b1: a done record. b2: a
-- done record without updated_at. b3: a done record, and an error one without.
local T = "com.superlogical.terminal"
local function record(state, at) return { state = state, effective_app = "opencode", updated_at = at } end
local records = {
  b1 = { record("done", "2026-12-12T01:00:00-05:00") },
  b2 = { record("done") },
  b3 = { record("done", "2026-12-12T01:00:00-05:00"), record("error") },
}
rex.call = function(method, args)
  if method == "session.list" then return { sessions = { { session_id = "s" } } } end
  if method == "session.attach" then
    local blocks = {}
    for _, id in ipairs({ "b1", "b2", "b3" }) do blocks[#blocks + 1] = { block_id = id, creator_name = T } end
    return { view = { windows = { { window_id = "w", layers = { { blocks = blocks } } } } } }
  end
  if args.method == "program_status" then return { records = records[args.block_id] } end
  if args.method == "process" then return { foreground = { name = "opencode" } } end
end
local agents = require("agents")
local order = {}
for _, a in ipairs(agents.waiting()) do order[#order + 1] = a.block_id end
return { counts = agents.waiting_counts(), waiting = table.concat(order, " ") }
EOF
)
  out=$(rx do -e "$script" --args "$(jq -n --arg dir "${CFG%/*}" '$ARGS.named')" 2>&1)
  expect_eq "every agent counts, a record without a time as the oldest" '{"counts":{"s":3},"waiting":"b2 b3 b1"}' \
    "$(jq -cS . <<<"$out" 2>/dev/null || printf '%s' "$out")"
}

run_tests
status=$?
rm -f "$AGENTS_CFG"
exit "$status"
