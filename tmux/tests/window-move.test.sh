#!/usr/bin/env bash
# Tests for moving a window one place left / right: prefix < / > (keybindings.conf)
# and the iTerm CMD layer's Ctrl+Shift+Up / Down, which send them.
# Run: bash ~/.config/tmux/tests/window-move.test.sh   (ONLY=w03 for one test)
# Throwaway tmux servers only; see lib.sh for how the live server stays untouched.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
# Live order. A move fires nav-history's hooks, and start() settles on them.
CONFS=("$ROOT/keybindings.conf" "$ROOT/nav-history.conf")

# --- helpers --------------------------------------------------------------------

three() { ti new-window -d -t a: -n a3 "$IDLE"; }   # session a: a1 a2 a3

# A session's windows by name, in index order: "a1 a2 a3".
order() { ti list-windows -t "$1" -F '#{window_name}' | paste -sd' ' -; }
order_is() { [[ $(order "$1") == "$2" ]]; }

# The test client's window, by id: a move keeps you on it.
win() { ti list-clients -F '#{client_name}|#{window_id}' | awk -F'|' -v c="$MAIN" '$1 == c { print $2 }'; }

said() { ti show-messages | grep -F ' message: '; }   # messages tmux showed, errors included
body() { screen | sed '$d'; }                          # the screen above the status line

# Type at the test client, noting first its window, tmux's messages and its screen.
press() { WAS=$(win) SAID=$(said) BODY=$(body); key "$@"; }

# What changed since press, as "what, " pieces; empty when nothing did.
changes() {
  [[ $(win) == "$WAS" ]] || printf 'you on %s, ' "$(where)"
  [[ $(said) == "$SAID" ]] || printf 'message "%s", ' "$(said | head -n1 | sed 's/.* message: //')"
  [[ $(body) == "$BODY" ]] || printf 'something drawn over the pane, '
}
stirred() { [[ -n $(changes) ]]; }

# After press: session $2's windows read $3, you're still on your window, and tmux
# showed no message (an error) and drew nothing over the pane (tmux's own < and >
# open menus).
expect_order() {   # expect_order <description> <session> <order>
  local got=""
  wait_for 3 order_is "$2" "$3" || got="order '$(order "$2")', "
  settle
  got+=$(changes)
  if [[ -z $got ]]; then ok "$1"; else bad "$1" "order '$3', still on $WAS, no message, no menu" "${got%, }"; fi
}

# The action of a key in the CMD-layer profile: 11 is Send Hex Code.
iterm_action() { jq -r --arg k "$1" '.Profiles[0]."Keyboard Map"[$k].Action // empty' "$ROOT/iterm2-cmd-layer.json"; }

diag() {
  printf '      windows: %s\n' "$(ti list-windows -a -F '#{session_name}:#{window_name}#{?window_active,*,}' | tr '\n' ' ')"
  printf '      history: %s\n' "$(dump_hist)"
}

# --- tests: each names the break it catches -------------------------------------

# Break: prefix < still opens tmux's window menu, or swaps but leaves you on the
# neighbour (swap-window without -d).
w01_prefix_lt_moves_the_window_left() {
  start
  three
  go a:a2
  press C-b '<'
  expect_order "prefix < moves the window one place left and keeps you on it" a "a2 a1 a3"
}

# Break: prefix > still opens tmux's pane menu, or leaves you on the neighbour.
w02_prefix_gt_moves_the_window_right() {
  start
  three
  go a:a2
  press C-b '>'
  expect_order "prefix > moves the window one place right and keeps you on it" a "a1 a3 a2"
}

# Break: the iTerm CMD layer doesn't map Ctrl+Shift+Up, or sends bytes tmux doesn't
# read as prefix <. Types the exact bytes from the profile JSON.
w03_iterm_ctrl_shift_up_moves_left() {
  start
  three
  go a:a2
  local k=0xf700-0x260000 bytes   # Ctrl+Shift+Up
  bytes=$(iterm_bytes $k)
  if [[ -z $bytes || $(iterm_action $k) != 11 ]]; then
    bad "iTerm profile maps Ctrl+Shift+Up" "a Send Hex Code (Action 11) mapping in iterm2-cmd-layer.json" "action '$(iterm_action $k)', bytes '$bytes'"
    return
  fi
  press -H $bytes
  expect_order "Ctrl+Shift+Up's bytes move the window left" a "a2 a1 a3"
}

# Break: the iTerm CMD layer doesn't map Ctrl+Shift+Down, or sends bytes tmux doesn't
# read as prefix >.
w04_iterm_ctrl_shift_down_moves_right() {
  start
  three
  go a:a2
  local k=0xf701-0x260000 bytes   # Ctrl+Shift+Down
  bytes=$(iterm_bytes $k)
  if [[ -z $bytes || $(iterm_action $k) != 11 ]]; then
    bad "iTerm profile maps Ctrl+Shift+Down" "a Send Hex Code (Action 11) mapping in iterm2-cmd-layer.json" "action '$(iterm_action $k)', bytes '$bytes'"
    return
  fi
  press -H $bytes
  expect_order "Ctrl+Shift+Down's bytes move the window right" a "a1 a3 a2"
}

# Break: at the first window, < errors, loses a window or takes you off yours.
# tmux's -1 wraps around, so the first and last windows trade places.
w05_first_window_trades_places_with_the_last() {
  start
  three
  press C-b '<'
  expect_order "< at the first window swaps it with the last, and you stay on it" a "a3 a2 a1"
}

# Break: at the last window, > errors, loses a window or takes you off yours.
w06_last_window_trades_places_with_the_first() {
  start
  three
  go a:a3
  press C-b '>'
  expect_order "> at the last window swaps it with the first, and you stay on it" a "a3 a2 a1"
}

# Break: alone in a session, < or > show an error or open a menu (tmux's
# defaults) instead of doing nothing.
w07_alone_in_a_session_nothing_happens() {
  start
  go b:b1
  press C-b '<' C-b '>'
  if wait_for 1 stirred; then
    local got
    got=$(changes)
    bad "alone in a session, < and > do nothing" "no message, no menu, still on b1" "${got%, }"
  else
    ok "alone in a session, < and > do nothing"
  fi
}

# Break: < and > lose -r, so a second < or > typed right after lands in the pane
# instead of moving the window again (prefix n / b repeat the same way).
w08_moves_repeat_without_the_prefix() {
  start
  three
  go a:a3
  press C-b '<' '<'
  expect_order "prefix < < moves the window two places left" a "a3 a1 a2"
  start
  three
  press C-b '>' '>'
  expect_order "prefix > > moves the window two places right" a "a2 a3 a1"
}

# Break: the binds lose their -N notes, so prefix ? (built from them) leaves the
# moves out, or still lists tmux's menus there.
w09_cheatsheet_lists_the_moves() {
  start
  local want="C-b < Move window left | C-b > Move window right" got
  got="$(ti list-keys -N -T prefix '<') | $(ti list-keys -N -T prefix '>')"
  if [[ $got == "$want" ]]; then ok "prefix ? lists both moves"; else bad "prefix ? lists both moves" "$want" "$got"; fi
}

# Break: the move counts as a visit (swap-window fires the hook a window change
# does), so back afterwards doesn't return to where you were before it.
w10_back_after_a_move_skips_the_window_it_swapped_with() {
  start
  three
  go b:b1
  go a:a3   # history: a1 b1 a3
  press C-b '<'
  expect_order "prefix < from a3 (a2, never visited, takes its place)" a "a1 a3 a2"
  back
  expect_at "back after the move returns to where you were before it (a3 -> b1)" b:b1
}

run_tests
