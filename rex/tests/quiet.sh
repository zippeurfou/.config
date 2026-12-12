# Quiet helpers for the suites that check where an action took you and the focus
# history Cmd+Left steps back through. Source it after lib.sh.
#
# The server counts some reads as a visit to a session in that history: a read
# with session.view or session.list_blocks, and the CLI's -s/-b targeting (rx
# session inspect, rx block call, rx window new -s, rx block ls -A). So lib.sh's
# inspect, first_block, running, new_tab, fake_agent and emit add places: use them
# to set a test up, never during its scenario. These read with session.attach and
# block.method, which record nothing, and move with session.focus_block, which
# records exactly the move it makes. Copied from harness.test.sh (focus_on,
# one_back; its quiet_first_pane is first_pane here) and history.test.sh.

declare -A NAME   # pane id -> a1, b1, ..., for readable checks
AT_S="" AT_B=""   # where you are: session and pane
LAST=""           # what the last action printed

diag() { [[ -n $LAST ]] && printf '      the action said: %s\n' "$LAST"; return 0; }

name_of() { printf '%s' "${NAME[$1]:-${1:-none}}"; }

# --- reading ------------------------------------------------------------------

view_of() { rx api call session.attach "$(jq -nc --arg s "$1" '{session_id: $s}')" | jq -c '.view'; }
first_pane() { view_of "$1" | jq -r '[.windows[0].layers[] | select(.kind == "tiled")][0].blocks[0].block_id'; }
win_of() { view_of "$1" | jq -r --arg b "$2" '.windows[] | select(any(.layers[].blocks[]; .block_id == $b)) | .window_id'; }
focused_in() { view_of "$1" | jq -r --arg w "$2" '.windows[] | select(.window_id == $w) | .focused_block_id // empty'; }
shown_tab() { view_of "$1" | jq -r '.active_window_id // empty'; }
block_method() {   # block_method <session> <pane> <method>, such as process or program_status
  rx api call block.method "$(jq -nc --arg s "$1" --arg b "$2" --arg m "$3" '{session_id: $s, block_id: $b, method: $m}')"
}

# lib.sh's emit without its rx block call -b: writes SEQUENCE to the tty of the
# program in front in PANE, as if it printed it.
emit_quiet() {   # emit_quiet <session> <pane> <sequence>
  local pid tty
  pid=$(block_method "$1" "$2" process | jq -r '.foreground.pid // empty')
  tty=$(ps -o tty= -p "${pid:-0}" 2>/dev/null | tr -d ' ')
  [[ $tty == ttys* ]] || { echo "harness: no tty for block $2" >&2; return 1; }
  printf '%s' "$3" >"/dev/$tty"
}

# --- moving -------------------------------------------------------------------

focus_on() { rx api call session.focus_block "$(jq -nc --arg s "$1" --arg b "$2" '{session_id: $s, block_id: $b}')" >/dev/null; }

# You move with the app to PANE: the server records it, the config hears nothing.
go() { focus_on "$1" "$2"; AT_S=$1 AT_B=$2; }   # go <session> <pane>

# The app shows you PANE and the server never hears of it: a session switch made
# some way its focus history didn't see.
shown() { AT_S=$1 AT_B=$2; }   # shown <session> <pane>

# The pane one step back in the focus history, from its newest place. Moves there.
one_back() { rx api call focus_history.reverse '{}' | jq -r '.block_id // "nowhere"'; }

# --- pressing keys ------------------------------------------------------------

# Presses a key bound to ACTION in the pane you are in. After a move you are where
# it took you: the session it asked the app to show, on the pane focused in that
# tab. Every move must ask the app to show it, or the app stays where it was.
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

# Presses a key that must only say MESSAGE: the action fails with that text and no
# session's tab or pane changes.
expect_stays() {   # expect_stays <description> <action> <message>
  local before
  before=$(state)
  press "$2"
  expect_eq "$1" "Error: $3 | $before" "$LAST | $(state)"
}
