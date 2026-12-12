#!/usr/bin/env bash
# Tests for windows.lua: named tabs, renames, splits in the current dir, session here.
# Run: bash ~/.config/rex/tests/windows.test.sh   (ONLY=t03 for one test)
# Throwaway Rex servers only; see lib.sh for how the live server stays untouched.
# A prompt needs the app: these tests pass the answer as the name arg, the way a
# script skips the prompt. The panes these actions open run a real login shell, as
# yours will: the server's environment keeps zsh off your files (lib.sh, harness
# t13), and nothing types into them.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# --- helpers --------------------------------------------------------------------

# act, keeping what it printed: a failure then shows the action's own error.
LAST=""
press() { LAST=$(act "$@" 2>&1); }
diag() { [[ -n $LAST ]] && printf '      the action said: %s\n' "$LAST"; return 0; }

# The helpers below give nothing for an empty id. The CLI reads "-b ''" as no -b,
# the focused pane when there is one session: that could pass a check meant for a
# pane that was never made.
view_of() { [[ -n $1 ]] && inspect "$1"; }

# The directory of the program in front in BLOCK (a new shell's, once it runs).
cwd_of() { [[ -n $1 ]] && rx block call -b "$1" process 2>/dev/null | jq -r '.foreground.cwd // empty'; }
in_dir() { [[ $(cwd_of "$1") == "$2" ]]; }

# Every pane of the session, one id per line.
blocks_of() { view_of "$1" | jq -r '.windows[].layers[].blocks[].block_id'; }
# The panes of the session that are not in BEFORE (one id per line).
new_blocks() { comm -13 <(sort <<<"$2") <(blocks_of "$1" | sort); }   # new_blocks <session> <before>

# The tab holding BLOCK as its tiled layout: "horizontal BEFORE AFTER" (side by
# side) or "vertical BEFORE AFTER" (stacked) for one split, the lone pane for none.
layout_of() {   # layout_of <session> <block>
  view_of "$1" | jq -r --arg b "$2" '
    .windows[] | select(any(.layers[].blocks[]; .block_id == $b))
    | [.layers[] | select(.kind == "tiled")][0].layout
    | if .split then "\(.split.direction) \(.split.before.block_id) \(.split.after.block_id)" else .block_id end'
}

# The session's active tab: its label, and the pane with focus in it.
active_tab() { view_of "$1" | jq -r '.active_window_id as $w | .windows[] | select(.window_id == $w) | .label'; }
focused() { view_of "$1" | jq -r '.active_window_id as $w | .windows[] | select(.window_id == $w) | .focused_block_id'; }

tabs_of() { view_of "$1" | jq -r '[.windows[].label] | join(",")'; }   # tab labels, in order
sessions() { rx ls --json | jq -r '[.sessions[].label] | join(",")'; }   # session labels, in order
session_id() { rx ls --json | jq -r --arg l "$1" 'first(.sessions[] | select(.label == $l)) | .session_id'; }

# windows.create_session(NAME) in a rex do script on the test server, with windows.lua
# loaded the way init.lua loads it (no NAME: nil). Prints the session id, or the error.
# --args, not k=v: after -e, rex do takes a value with a slash for a script path.
create_session_eval() {   # create_session_eval <session> [name]
  local named=(--arg dir "${CFG%/*}") out
  (($# > 1)) && named+=(--arg name "$2")
  out=$(rx do -s "$1" -e "package.path = rex.args.dir .. '/?.lua;' .. package.path
return { id = require('windows').create_session(rex.args.name) }" --args "$(jq -n "${named[@]}" '$ARGS.named')" 2>&1)
  if jq -e 'type == "object"' <<<"$out" >/dev/null 2>&1; then jq -r '.id' <<<"$out"; else printf '%s\n' "$out"; fi
}

# --- tests: each names the break it catches -------------------------------------

# Break: Cmd+D / C-b v splits the wrong pane (the active tab's, not the pressing
# one's), the wrong way or on the wrong side, leaves focus behind, or starts the new
# shell in your home or the active pane's dir instead of the pressing pane's.
t01_split_right_keeps_the_directory() {
  start_server
  mkdir -p "$RT/work/a" "$RT/work/b"
  local s src before new
  s=$(new_session w "$RT/work/a")
  src=$(new_tab "$s" second "$RT/work/b")   # not the active tab, so it can't pass by luck
  before=$(blocks_of "$s")
  press split_here "$s" "$src" direction=right
  new=$(new_blocks "$s" "$before")
  expect_eq "one new pane, right of the pressing one, in its tab" "horizontal $src $new" "$(layout_of "$s" "$src")"
  expect_eq "and focus moves to it" "$new" "$(focused "$s")"
  wait_for 5 in_dir "$new" "$RT/work/b"
  expect_eq "its shell starts in the pressing pane's directory" "$RT/work/b" "$(cwd_of "$new")"
}

# Break: Cmd+Shift+D / C-b s splits side by side or above (as right does), loses the
# directory or focus, or a direction it does not know splits some default way.
t02_split_down_keeps_the_directory() {
  start_server
  mkdir -p "$RT/work/a" "$RT/work/b"
  local s src before new status
  s=$(new_session w "$RT/work/a")
  src=$(new_tab "$s" second "$RT/work/b")   # not the active tab, so it can't pass by luck
  before=$(blocks_of "$s")
  press split_here "$s" "$src" direction=down
  new=$(new_blocks "$s" "$before")
  expect_eq "one new pane, below the pressing one, in its tab" "vertical $src $new" "$(layout_of "$s" "$src")"
  expect_eq "and focus moves to it" "$new" "$(focused "$s")"
  wait_for 5 in_dir "$new" "$RT/work/b"
  expect_eq "its shell starts in the pressing pane's directory" "$RT/work/b" "$(cwd_of "$new")"
  before=$(blocks_of "$s")
  press split_here "$s" "$src" direction=left
  status=$?
  expect_eq "direction=left fails and splits nothing" "1 0" "$status $(new_blocks "$s" "$before" | grep -c .)"
}

# Break: Cmd+T / C-b c opens the tab unnamed, as a split, or with its shell in your
# home or the active pane's dir instead of the pressing pane's. Or in the background:
# the app picks the tab it shows, so a tab the server makes active stays out of sight
# until the action asks the app to show it (session.select). Or Cmd+Left from the
# new tab misses the pane you pressed Cmd+T in.
t03_named_tab_opens_in_current_dir() {
  start_server
  mkdir -p "$RT/work/a" "$RT/work/b"
  local s src first before new
  s=$(new_session w "$RT/work/a")
  src=$(new_tab "$s" second "$RT/work/b")   # not the active tab, so it can't pass by luck
  first=$(inspect "$s" | jq -r '.windows[0].label')
  before=$(blocks_of "$s")
  press new_tab_named "$s" "$src" name=work
  if queued; then ok "the app is asked to show it"; else bad "the app is asked to show it" "queued" "not queued"; fi
  new=$(new_blocks "$s" "$before")
  expect_eq "a third tab, labeled work" "$first,second,work" "$(tabs_of "$s")"
  expect_eq "it is the active tab, with focus on its pane" "work $new" "$(active_tab "$s") $(focused "$s")"
  wait_for 5 in_dir "$new" "$RT/work/b"
  expect_eq "its shell starts in the pressing pane's directory" "$RT/work/b" "$(cwd_of "$new")"
  press history_back "$s" "$new"
  expect_eq "Cmd+Left from it returns to the pane you pressed Cmd+T in" "second $src" "$(active_tab "$s") $(focused "$s")"
}

# Break: a blank or empty name, or no answer to the prompt, still opens a tab (Rex
# labels it "Window 1a2b3c4d") or fails loudly, where tmux's new-window.sh quietly
# opened nothing.
t04_blank_name_cancels() {
  start_server
  local s b arg status
  s=$(new_session w)
  b=$(first_block "$s")
  for arg in "name=   " "name="; do
    press new_tab_named "$s" "$b" "$arg"
    status=$?
    expect_eq "'$arg' opens nothing, quietly" "0 1" "$status $(inspect "$s" | jq '.windows | length')"
  done
  press new_tab_named "$s" "$b"   # no name: it asks, and no app is there to answer
  status=$?
  expect_eq "no name and no answer open nothing, quietly" "0 1" "$status $(inspect "$s" | jq '.windows | length')"
}

# Break: C-b , renames the active tab instead of the one the key was pressed in
# (tmux's rename-window.sh stashes that window's id), or a blank answer or none gives
# the tab Rex's "Window 1a2b3c4d" label instead of keeping its name.
t05_rename_tab() {
  start_server
  local s b first
  s=$(new_session r)
  b=$(new_tab "$s" second)   # not the active tab, so it can't pass by luck
  first=$(inspect "$s" | jq -r '.windows[0].label')
  press rename_tab "$s" "$b" name=logs
  expect_eq "the pressing pane's tab is renamed, the active one is not" "$first,logs" "$(tabs_of "$s")"
  press rename_tab "$s" "$b" "name=   "
  expect_eq "a blank name changes nothing" "$first,logs" "$(tabs_of "$s")"
  press rename_tab "$s" "$b"   # no name: it asks, and no app is there to answer
  expect_eq "no answer changes nothing" "$first,logs" "$(tabs_of "$s")"
}

# Break: C-b $ renames another session than the pressing pane's, or a blank answer
# gives the session back the label the server picked (an empty label means restore
# to Rex) instead of keeping its name.
t06_rename_session() {
  start_server
  local b
  new_session one >/dev/null
  b=$(new_session two)
  press rename_session "$b" "$(first_block "$b")" name=proj
  expect_eq "the pressing pane's session is renamed, the other is not" "one,proj" "$(sessions)"
  press rename_session "$b" "$(first_block "$b")" "name=   "
  expect_eq "a blank name changes nothing" "one,proj" "$(sessions)"
  press rename_session "$b" "$(first_block "$b")"   # no name: it asks, and no app is there to answer
  expect_eq "no answer changes nothing" "one,proj" "$(sessions)"
}

# Break: C-b N names the session from the alias file (tmux's session-here.sh never
# read it) or unsanitized (uv.nvim), reuses a session whose name only starts the
# same, opens it outside the folder or without a first tab labeled term, or never
# asks the app to show it.
t07_session_here_names_from_folder() {
  local home s id pane
  # An alias for uv.nvim wherever a lookup would find it: in the server's HOME, and
  # in sessionizer.sh's TMUX_SESSIONIZER_ALIASES.
  home=$(mktemp -d /tmp/rxhome.XXXXXX)
  mkdir -p "$home/.config/tmux"
  echo 'uv.nvim=aliased' >"$home/.config/tmux/sessionizer.aliases"
  HOME=$home TMUX_SESSIONIZER_ALIASES=$home/.config/tmux/sessionizer.aliases start_server
  mkdir -p "$RT/x/uv.nvim"
  s=$(new_session uv_nvim_src "$RT/x/uv.nvim")   # starts with the name: only an exact match counts
  press session_here "$s" "$(first_block "$s")"
  expect_eq "a new session named after the folder, sanitized, alias ignored" "uv_nvim_src,uv_nvim" "$(sessions)"
  if queued; then ok "and the app is asked to show it"; else bad "and the app is asked to show it" "queued" "not queued"; fi
  id=$(session_id uv_nvim)
  expect_eq "with one tab, labeled term" term "$(tabs_of "$id")"
  pane=$(blocks_of "$id")   # its only pane: two ids would fail the check below
  wait_for 5 in_dir "$pane" "$RT/x/uv.nvim"
  expect_eq "its shell starts in the folder" "$RT/x/uv.nvim" "$(cwd_of "$pane")"
  stop_server   # before its HOME goes
  rm -rf "$home"
}

# Break: a second C-b N creates a second uv_nvim, or adds a tab to it, instead of
# just switching to it; or the same name from another folder is not reused, whatever
# that session's directory (tmux's has-session -t=NAME).
t08_session_here_is_idempotent() {
  start_server
  mkdir -p "$RT/x/uv.nvim" "$RT/y/uv.nvim"
  local s b id other
  s=$(new_session src "$RT/x/uv.nvim")
  b=$(first_block "$s")
  press session_here "$s" "$b"
  id=$(session_id uv_nvim)
  press session_here "$s" "$b"
  expect_eq "a second press creates nothing" "src,uv_nvim" "$(sessions)"
  expect_eq "and leaves the session as it was: same id, one tab" "$id term" "$(session_id uv_nvim) $(tabs_of "$id")"
  if queued; then ok "and asks the app to show it again"; else bad "and asks the app to show it again" "queued" "not queued"; fi
  other=$(new_tab "$s" other "$RT/y/uv.nvim")
  press session_here "$s" "$other"
  expect_eq "the same name from another folder reuses it" "src,uv_nvim $id term" \
    "$(sessions) $(session_id uv_nvim) $(tabs_of "$id")"
}

# Break: C-b N in a folder named "pad " makes a new session on every press: the
# server stores labels trimmed ("pad"), so the untrimmed name never matches again.
# Or the path gets trimmed with the name, and the shell starts in your home.
t09_padded_folder_is_still_idempotent() {
  start_server
  mkdir -p "$RT/x/pad "
  local s b pane
  s=$(new_session src "$RT/x/pad ")
  b=$(first_block "$s")
  press session_here "$s" "$b"
  press session_here "$s" "$b"
  expect_eq "two presses in 'pad ' make one session, pad" "src,pad" "$(sessions)"
  pane=$(blocks_of "$(session_id pad)")
  wait_for 5 in_dir "$pane" "$RT/x/pad "
  expect_eq "its shell starts in the folder, space and all" "$RT/x/pad " "$(cwd_of "$pane")"
}

# Break: a blank or missing name (an empty answer typed into Task 7's picker) makes a
# session with a name the server picks, a new one on every call, instead of failing.
t10_create_session_refuses_a_blank_name() {
  start_server
  local s before
  LAST=""   # no action runs here: diag has nothing of this test's to show
  s=$(new_session src)
  before=$(sessions)
  expect_eq "a blank name fails and creates nothing" "Error: create_session: empty name|$before" \
    "$(create_session_eval "$s" "   ")|$(sessions)"
  expect_eq "so does no name" "Error: create_session: empty name|$before" "$(create_session_eval "$s")|$(sessions)"
}

run_tests
