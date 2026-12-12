#!/usr/bin/env bash
# Tests for projects.lua and sessions.lua: Cmd+P, the projects picker (tmux's
# sessionizer.sh), and Cmd+O, the sessions picker (tmux-sessionx).
# Run: bash ~/.config/rex/tests/pickers.test.sh   (ONLY=t03 for one test)
# Throwaway Rex servers only; see lib.sh for how the live server stays untouched.
# A picker needs the app: these tests pass the choice as an arg, the way a script
# skips the picker, and read the lists through the Lua interfaces the pickers show
# (projects.candidates, sessions.items). Roots and aliases come from the server's
# environment, as sessionizer.sh read them from its own: each server here gets a
# fresh empty HOME and only the variables its test sets. Where a move took you is
# read on the server, quietly (quiet.sh).
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
source "$LIB_DIR/quiet.sh"
unset PROJECTS_DIR SESSIONIZER_ROOTS SESSIONIZER_EXTRAS TMUX_SESSIONIZER_ALIASES   # never yours

# --- helpers --------------------------------------------------------------------

# The real config plus test_candidates, test_listed and test_items, which return
# projects.candidates for the roots given, the folders Cmd+P lists from the
# server's environment, and sessions.items for the pane they run in; and
# test_picks, which runs Cmd+O (sessions, no args) with the answers given for its
# pickers, in order: an id, or <enter> for the row Enter takes, the first. It
# returns what Cmd+O returned (moved) and each list it showed (shown). Prints the
# file's path.
pickers_config() {
  local f
  f=$(mktemp "${TMPDIR:-/tmp}/rxpickers.XXXXXX")
  cat >"$f" <<EOF
package.path = "${CFG%/*}/?.lua;" .. package.path
local runs, action = {}, rex.action
rex.action = function(spec) runs[spec.name] = spec.run; return action(spec) end
require("init")
rex.action = action
local projects = require("projects")
local sessions = require("sessions")
rex.action{ name = "test_candidates", title = "Test Candidates", args = { roots = "array", extras = "array?" },
  run = function(ctx, args) return { list = projects.candidates(args.roots, args.extras) } end }
rex.action{ name = "test_listed", title = "Test Listed", run = function() return { list = projects.candidates(projects.roots()) } end }
rex.action{ name = "test_items", title = "Test Items", run = function(ctx) return { items = sessions.items(ctx) } end }
rex.action{ name = "test_picks", title = "Test Picks", args = { answers = "array" },
  run = function(ctx, args)
    local pick, shown = rex.ui.pick, {}
    rex.ui.pick = function(o)
      local answer = table.remove(args.answers, 1)
      if answer == nil then return pick(o) end
      shown[#shown + 1] = o.items
      if answer == "<enter>" then return o.items[1] and o.items[1].id end
      return answer
    end
    local moved = runs.sessions(ctx, {})
    rex.ui.pick = pick
    return { moved = moved, shown = shown }
  end }
EOF
  printf '%s\n' "$f"
}
PICKERS_CFG=$(pickers_config)
HOMES=()

# A fresh empty dir for the server's HOME: sessionizer.sh's default root and alias
# file live under it, and Cmd+O creates sessions in it. Sets HOME_DIR.
new_home() {
  HOME_DIR=$(mktemp -d /tmp/rxhome.XXXXXX) && HOME_DIR=$(cd "$HOME_DIR" && pwd -P)
  HOMES+=("$HOME_DIR")
}

# A throwaway server on that config, HOME_DIR its HOME, the VAR=value pairs in its
# environment, and no names yet.
serve() {   # serve [VAR=value...]
  local kv
  for kv in "$@"; do local -x "$kv"; done
  HOME=$HOME_DIR CFG=$PICKERS_CFG start_server
  NAME=() LAST="" AT_S="" AT_B=""
}

# quiet.sh's press, with k=v args for the action: the choice a picker would return.
press() {   # press <action> [k=v...]
  local name=$1 status s w
  shift
  LAST=$(act "$name" "$AT_S" "$AT_B" "$@" 2>&1)
  status=$?
  s=$(jq -r '.session_id // empty' <<<"$LAST" 2>/dev/null)
  w=$(jq -r '.window_id // empty' <<<"$LAST" 2>/dev/null)
  if ((status == 0)) && [[ -n $s && -n $w ]]; then
    AT_S=$s AT_B=$(focused_in "$s" "$w")
    queued || bad "$name asks the app to show where it took you" "a queued session.select" "nothing queued"
  fi
  return "$status"
}

sessions() { rx ls --json | jq -r '[.sessions[].label] | join(",")'; }   # session labels, in order
session_id() { rx ls --json | jq -r --arg l "$1" 'first(.sessions[] | select(.label == $l)) | .session_id'; }
# These give nothing for an empty id: a session the action never made.
tabs_of() { [[ -n $1 ]] && view_of "$1" | jq -r '[.windows[].label] | join(",")'; }   # tab labels, in order
first_pane() { [[ -n $1 ]] && view_of "$1" | jq -r '[.windows[0].layers[] | select(.kind == "tiled")][0].blocks[0].block_id'; }
# The directory of the program in front in PANE (a new shell's, once it runs).
cwd_of() { [[ -n $1 && -n $2 ]] && block_method "$1" "$2" process | jq -r '.foreground.cwd // empty'; }
in_dir() { [[ $(cwd_of "$1" "$2") == "$3" ]]; }   # in_dir <session> <pane> <dir>

# A session labeled LABEL with one idle pane. Sets VAR to its id and VAR1 to its
# pane, which it names LABEL1.
session_named() {   # session_named <VAR> <label> [cwd]
  local id pane
  id=$(new_session "$2" ${3:+"$3"})
  pane=$(first_pane "$id")
  [[ -n $pane ]] && NAME[$pane]=${2}1
  printf -v "$1" '%s' "$id"
  printf -v "${1}1" '%s' "$pane"
}

# projects.candidates for ROOTS, a JSON array, as "name=path ...".
candidates() {   # candidates <roots json>
  local out
  out=$(act test_candidates "$AT_S" "$AT_B" roots="$1" 2>&1) || { printf '%s' "$out"; return; }
  jq -r '.list | if type == "array" then map("\(.name)=\(.path)") | join(" ") else "" end' <<<"$out"
}
# The paths Cmd+P lists from the server's environment.
listed_paths() {
  local out
  out=$(act test_listed "$AT_S" "$AT_B" 2>&1) || { printf '%s' "$out"; return; }
  jq -r '.list | if type == "array" then map(.path) | join(" ") else "" end' <<<"$out"
}

# sessions.items from the pane you are in: titles in order, * on the chosen one.
items() {
  local out
  out=$(act test_items "$AT_S" "$AT_B" 2>&1) || { printf '%s' "$out"; return; }
  jq -r '.items | if type == "array" then map(.title + (if .selected then "*" else "" end)) | join(" ") else "" end' <<<"$out"
}
subtitle_of() {   # subtitle_of <session label>
  local out
  out=$(act test_items "$AT_S" "$AT_B" 2>&1) || { printf '%s' "$out"; return; }
  jq -r --arg l "$1" '.items[] | select(.title == $l) | .subtitle' <<<"$out"
}

# Cmd+O from the pane you are in, answering its pickers with the JSON array
# ANSWERS (see test_picks); LAST holds what it printed. shown_list N: the titles
# of the Nth list it showed, in order, * on the chosen one.
picks() { LAST=$(act test_picks "$AT_S" "$AT_B" "answers=$1" 2>&1); }   # picks <answers json>
shown_list() {
  jq -r --argjson n "$1" '.shown[$n - 1] // [] | map(.title + (if .selected then "*" else "" end)) | join(" ")' \
    <<<"$LAST" 2>/dev/null
}

# The focus history from its newest place back, pane by pane, by name. It moves
# focus and records each landing (focus_history.reverse): call it last.
walk() {
  local out cursor="" args names=() step
  for step in {1..64}; do
    args='{}'
    [[ -n $cursor ]] && args="{\"cursor\": $cursor}"
    out=$(rx api call focus_history.reverse "$args")
    [[ $(jq -r .reversed <<<"$out") == true ]] || break
    names+=("$(name_of "$(jq -r .block_id <<<"$out")")")
    cursor=$(jq -r .cursor <<<"$out")
  done
  printf '%s' "${names[*]}"
}

# --- tests: each names the break it catches -------------------------------------

# Break: Cmd+P lists what sessionizer.sh's find -mindepth 1 -maxdepth 1 -type d
# never did (files, symlinks, folders inside a project), leaves out hidden
# folders, lists a folder twice when two roots hold it (sort -u), or sorts
# capitals apart, where sort and ls in your locale did not.
t01_candidates_depth_one_hidden_no_symlinks() {
  new_home
  local r=$HOME_DIR/root
  mkdir -p "$r/proj/inner" "$r/.hidden" "$r/Zed" "$HOME_DIR/elsewhere"
  ln -s "$r/proj" "$r/link"
  ln -s "$HOME_DIR/elsewhere" "$r/outlink"
  touch "$r/file.txt"
  serve
  session_named A a
  go "$A" "$A1"
  expect_eq "folders one level down, hidden too; no symlinks, files or nested folders; by path" \
    ".hidden=$r/.hidden proj=$r/proj Zed=$r/Zed" "$(candidates "[\"$r\"]")"
  expect_eq "two roots that hold the same folders list each once" \
    ".hidden=$r/.hidden proj=$r/proj Zed=$r/Zed" "$(candidates "[\"$r\", \"$r\"]")"
}

# Break: Cmd+P on a folder opens no session, or one named unsanitized (uv.nvim:
# tmux forbade the dot), without a first tab labeled term, outside the folder;
# or leaves you where you were: the app is not asked to show it, or Cmd+Left
# can't undo the move.
t02_open_project_creates_session() {
  new_home
  local dir=$HOME_DIR/Projects/uv.nvim id pane
  mkdir -p "$dir"
  serve
  session_named A a
  go "$A" "$A1"
  press projects dir="$dir"
  id=$(session_id uv_nvim)
  expect_eq "a new session, uv_nvim" "a,uv_nvim" "$(sessions)"
  expect_eq "with one tab, labeled term" term "$(tabs_of "$id")"
  pane=$(first_pane "$id")
  [[ -n $pane ]] && NAME[$pane]=uv
  wait_for 5 in_dir "$id" "$pane" "$dir"
  expect_eq "its shell starts in the folder" "$dir" "$(cwd_of "$id" "$pane")"
  expect_at "it takes you there (a1 -> uv)" uv
  press history_back
  expect_at "and Cmd+Left returns to where you pressed Cmd+P (uv -> a1)" a1
}

# Break: Cmd+P ignores sessionizer.sh's alias file, looks for it elsewhere than
# TMUX_SESSIONIZER_ALIASES, else ~/.config/tmux/sessionizer.aliases (the server's
# environment), or uses the alias unsanitized.
t03_alias_wins() {
  new_home
  local dir=$HOME_DIR/Projects/uv.nvim
  mkdir -p "$dir" "$HOME_DIR/.config/tmux"
  echo 'uv.nvim=from.home' >"$HOME_DIR/.config/tmux/sessionizer.aliases"
  echo 'uv.nvim=from_env' >"$HOME_DIR/aliases"
  serve
  session_named A a
  go "$A" "$A1"
  press projects dir="$dir"
  expect_eq "the alias in ~/.config/tmux/sessionizer.aliases names it, sanitized" "a,from_home" "$(sessions)"
  serve TMUX_SESSIONIZER_ALIASES="$HOME_DIR/aliases"
  session_named A a
  go "$A" "$A1"
  press projects dir="$dir"
  expect_eq "TMUX_SESSIONIZER_ALIASES wins over it" "a,from_env" "$(sessions)"
}

# Break: Cmd+P on a folder whose session exists makes a second one or adds a tab
# to it, instead of switching to it whatever its directory (sessionizer.sh's
# has-session -t=NAME), or takes a session whose name only starts the same.
t04_existing_name_reused() {
  new_home
  local dir=$HOME_DIR/Projects/uv.nvim
  mkdir -p "$dir"
  serve
  session_named A a
  session_named U uv_nvim "$HOME_DIR"   # opened elsewhere
  U2=$(new_tab "$U" second); NAME[$U2]=u2
  new_session uv_nvim_old >/dev/null
  go "$U" "$U2"   # uv_nvim shows its second tab
  go "$A" "$A1"
  press projects dir="$dir"
  expect_eq "no new session" "a,uv_nvim,uv_nvim_old" "$(sessions)"
  expect_eq "and no new tab" 2 "$(view_of "$U" | jq '.windows | length')"
  expect_at "it takes you to the tab uv_nvim shows (a1 -> u2)" u2
}

# Break: Cmd+O doesn't put the session you came from first and chosen, so Enter
# no longer goes straight back (sessionx: client_last_session, --tac); it forgets
# where a move by an action started (the picker here) or where it sent you
# (Cmd+Left here); it leaves out the session you are in; or kill and rename
# aren't last.
t05_sessions_previous_first() {
  new_home
  serve
  session_named A a
  session_named B b
  session_named C c
  go "$A" "$A1"
  press sessions session="$B"
  expect_at "session= switches (a1 -> b1)" b1
  expect_eq "the session you came from first, chosen; every other after, yours too" \
    "a* b c Kill session… Rename session…" "$(items)"
  press history_back
  expect_at "Cmd+Left (b1 -> a1)" a1
  go "$C" "$C1"   # you switch with the app: the config hears nothing
  expect_eq "after a switch with the app, the session your last move went to" \
    "a* b c Kill session… Rename session…" "$(items)"
  # Pins a DIFFERENCE from tmux (SX-2): the config hears nothing of a switch made
  # with the app, so it knows the session you came from only once an action ran
  # there. A change here means the difference moved: update README "Differences".
  go "$A" "$A1"
  go "$B" "$B1"   # two switches with the app
  expect_eq "DIFFERENCE: after two switches with the app, the last session an action saw (tmux: a)" \
    "c* a b Kill session… Rename session…" "$(items)"
}

# Break: Cmd+O's "● N" counts the wrong session, shows where none waits, or the
# tab count is off (agents' tabs left out, "1 tabs").
t06_sessions_shows_waiting_count() {
  new_home
  serve
  session_named A a
  session_named B b
  fake_agent "$B" >/dev/null
  fake_agent "$B" blocked >/dev/null
  go "$A" "$A1"
  expect_eq "a session with none waiting: its tab count only" "1 tab" "$(subtitle_of a)"
  local sub
  sub=$(subtitle_of b)
  if [[ $sub == "3 tabs"*"● 2" ]]; then
    ok "two agents waiting in b: its tab count, then ● 2"
  else
    bad "two agents waiting in b: its tab count, then ● 2" "3 tabs ... ● 2" "$sub"
  fi
}

# Break: kill= or rename= reach another session than the one named, a kill asks
# first or moves you when it kills another session, a blank name renames (the
# server then restores a label it picked), or killing the session you are in
# leaves you wherever Rex puts you instead of the session you came from.
t07_kill_and_rename_by_args() {
  new_home
  serve
  session_named A a
  session_named B b
  session_named C c
  session_named D d
  go "$A" "$A1"
  press sessions kill=c
  expect_eq "kill= kills the session named, without asking" "a,b,d" "$(sessions)"
  expect_eq "and leaves you where you are" "nowhere not queued" "$(landed) $(queued && echo queued || echo not queued)"
  press sessions rename="$B" name=work
  expect_eq "rename= with name= renames it" "a,work,d" "$(sessions)"
  press sessions rename=work "name=   "
  expect_eq "a blank name renames nothing" "a,work,d" "$(sessions)"
  press sessions rename=work   # no name: it asks, and no app is there to answer
  expect_eq "no answer renames nothing" "a,work,d" "$(sessions)"
  press sessions session=d
  expect_at "you go to d (a1 -> d1)" d1
  press sessions kill=d
  expect_eq "killing the session you are in kills it" "a,work" "$(sessions)"
  expect_at "and takes you to the one you came from (d1 -> a1)" a1
  press sessions kill=a   # nothing remembered before a is still alive
  expect_eq "killing yours with no session remembered before it" "work" "$(sessions)"
  expect_at "takes you to the first other one (a1 -> b1)" b1
}

# Break: a name that matches no session opens nothing, opens it outside $HOME
# (the server's; sessionx's zoxide lookup is empty) or without its term tab,
# leaves you where you were, or a blank one opens a session the server names.
t08_unmatched_name_creates_in_home() {
  new_home
  local id pane
  serve
  session_named A a
  go "$A" "$A1"
  press sessions create=notes
  id=$(session_id notes)
  expect_eq "a new session, notes" "a,notes" "$(sessions)"
  expect_eq "with one tab, labeled term" term "$(tabs_of "$id")"
  pane=$(first_pane "$id")
  [[ -n $pane ]] && NAME[$pane]=notes
  wait_for 5 in_dir "$id" "$pane" "$HOME_DIR"
  expect_eq "its shell starts in \$HOME" "$HOME_DIR" "$(cwd_of "$id" "$pane")"
  expect_at "it takes you there (a1 -> notes)" notes
  press sessions "create=   "
  expect_eq "a blank name opens nothing" "a,notes" "$(sessions)"
}

# Break: building Cmd+O's list (tab counts, waiting agents, the previous session)
# reads sessions in a way the server counts as visits, so Cmd+Left walks through
# them; or a picker left without an answer (Esc) moves you or opens something.
t09_sessions_list_leaves_history_intact() {
  new_home
  local action out status before
  serve
  session_named A a
  session_named B b
  B2=$(new_tab "$B" b2); NAME[$B2]=b2
  session_named C c
  CX=$(fake_agent "$C" blocked); NAME[$CX]=cx
  session_named D d
  go "$D" "$D1"; go "$C" "$CX"; go "$A" "$A1"; go "$C" "$C1"; go "$B" "$B2"; go "$B" "$B1"
  before=$(sessions)
  out=$(act test_items "$B" "$B1" | jq -r '[.items[] | select(.title == "c") | .subtitle][0]')
  if [[ $out == *"● 1" ]]; then ok "the list read c's waiting agent"; else bad "the list read c's waiting agent" "... ● 1" "$out"; fi
  for action in sessions projects; do
    out=$(act "$action" "$B" "$B1" 2>&1)
    status=$?
    expect_eq "$action with no answer does nothing, quietly" "0 || $before" "$status |$out| $(sessions)"
  done
  expect_eq "and the focus history, newest first, is as it was" "b2 c1 a1 cx d1" "$(walk)"
}

# Break: Cmd+P lists other folders than sessionizer.sh would from the same
# environment: PROJECTS_DIR (default ~/Projects) ignored, SESSIONIZER_ROOTS added
# to the default root instead of replacing it, or SESSIONIZER_EXTRAS listing a
# folder that does not exist.
t10_roots_from_the_server_environment() {
  new_home
  local h=$HOME_DIR
  mkdir -p "$h/Projects/p1" "$h/work/w1" "$h/r1/x" "$h/r2/y" "$h/extra"
  serve
  session_named A a
  go "$A" "$A1"
  expect_eq "by default, ~/Projects" "$h/Projects/p1" "$(listed_paths)"
  serve PROJECTS_DIR="$h/work"
  session_named A a
  go "$A" "$A1"
  expect_eq "PROJECTS_DIR replaces ~/Projects" "$h/work/w1" "$(listed_paths)"
  serve PROJECTS_DIR="$h/work" SESSIONIZER_ROOTS="$h/r1 $h/r2" SESSIONIZER_EXTRAS="$h/extra $h/missing"
  session_named A a
  go "$A" "$A1"
  expect_eq "SESSIONIZER_ROOTS replaces the root; SESSIONIZER_EXTRAS adds folders that exist" \
    "$h/extra $h/r1/x $h/r2/y" "$(listed_paths)"
}

# Break: a reflexive Enter in Cmd+O's Kill list kills a session: its first row,
# the one Enter takes, is a session (the one you came from, as in the switch
# list), Cancel is not the first row and the only one chosen, or choosing Cancel
# kills or moves something. Or a session picked there no longer goes.
t11_kill_list_starts_with_cancel() {
  new_home
  local before
  serve
  session_named A a
  session_named B b
  session_named C c
  go "$A" "$A1"
  press sessions session="$B"   # a, the session you came from, now heads the switch list
  before=$(state)
  picks '["kill", "<enter>"]'   # Kill session…, then Enter
  expect_eq "the Kill list: Cancel first and chosen, then the sessions, none chosen" \
    "Cancel* a b c" "$(shown_list 2)"
  expect_eq "Enter there kills nothing and moves nobody" "a,b,c | $before | null | not queued" \
    "$(sessions) | $(state) | $(jq -c '.moved' <<<"$LAST" 2>/dev/null) | $(queued && echo queued || echo not queued)"
  picks "[\"kill\", \"$C\"]"
  expect_eq "a session picked there goes, without a question" "a,b" "$(sessions)"
}

run_tests
status=$?
rm -f "$PICKERS_CFG"
((${#HOMES[@]})) && rm -rf "${HOMES[@]}"
exit "$status"
