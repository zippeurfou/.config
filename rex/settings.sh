#!/usr/bin/env bash
# Rex app settings that Lua cannot set yet (rex.set covers only resume rules). Rex keeps
# them as Workspace.* keys in the com.superlogical.rex defaults domain and reads them at
# launch, so they are written while the app is closed. Values are the stored formats,
# learned from the app's own writes and verified after two relaunches on Dec 11
# (research_notes/Rex native rebuild/rex_look_and_settings.md).
#
# Run: bash ~/.config/rex/settings.sh            # back up, quit the app, write, relaunch, check
#      bash ~/.config/rex/settings.sh --check    # read-only: ok or differs per setting
#      bash ~/.config/rex/settings.sh --print    # the defaults commands, not run
# The first needs you at your own unlocked screen, and refuses otherwise.
#
# Touches only that domain and the Rex app: never the Rex server (its own process, so
# every session keeps running while the app is closed), ~/.config/rex/*.lua or another
# app's domain. Remote Control and the update channel are never written.
set -euo pipefail

DOMAIN=com.superlogical.rex
APP=${REX_APP:-/Applications/Rex.app}
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
THEME=$HERE/tokyonight-night.theme.json   # what Rex stored after "Migrate theme from Ghostty config"
THEME_ID=custom-AD9E157A-A63C-4273-8D1A-9E986D023939
BACKUPS=$HOME/.local/state/rex
SNAP=""   # a scratch export of the domain, read back with plutil
MODE=""   # what s does with each setting: print, write or check
OK=0 DIFFER=0 WROTE=0

# Per status: in tabs and on the Dock badge, no banner, no sound. Rex stores only the
# statuses changed from its defaults (working already shows in tabs only). Key order as
# Rex wrote it, so a re-run stores the same bytes.
STATUS='{
  "blocked": {"playsSound": false, "isEnabled": true, "sound": "attention", "showsInTabs": true, "showsNotification": false, "badgesDockIcon": true},
  "error": {"playsSound": false, "isEnabled": true, "sound": "error", "showsInTabs": true, "showsNotification": false, "badgesDockIcon": true},
  "done": {"playsSound": false, "isEnabled": true, "sound": "success", "showsInTabs": true, "showsNotification": false, "badgesDockIcon": true}
}'

# Every setting: s <key> <type> <value...>. Types are plutil's names, which defaults
# write also takes as flags; json and themes are data holding JSON. Values are Swift case
# names (leftActsAsAlt), not the client.setting.* action values (left_sends_alt).
settings() {
  # Quiet attention: activity in tabs and on the Dock badge; no banners, sounds,
  # bouncing tabs or OSC 9/777 notifications.
  s Workspace.showsProgramStatusInTabs bool true
  s Workspace.showsProgramActivityNotifications bool false
  s Workspace.playsProgramActivitySounds bool false
  s Workspace.allowsTerminalNotifications bool false
  s Workspace.bouncesTabIcons bool false
  s Workspace.showsProgramActivityDockBadge bool true
  s Workspace.programActivityStatusPreferences json "$STATUS"
  # Toolbar: tabs above, always shown, not stretched, one icon each; no command palette
  # or new-tab button (Activity stays: it carries the waiting dot).
  s Workspace.tabStyle string horizontal
  s Workspace.tabBarEdge string top
  s Workspace.toolbarBehavior string alwaysShow
  s Workspace.tabsFillAvailableSpace bool false
  s Workspace.tabIconCount integer 1
  s Workspace.hiddenChromeButtons array commandPalette newTab
  # Panes: no headers, a blue active edge (the theme's #7aa2f7), compact, and iTerm2's
  # margins: 5 pt at the sides, 2 pt top and bottom.
  s Workspace.paneHeaderVisibility string never
  s Workspace.showsPaneHeaders bool false
  s Workspace.showsActivePaneBorder bool true
  s Workspace.activePaneBorderColor string blue
  s Workspace.paneDensity string compact
  s Workspace.terminalPaddingX float 5
  s Workspace.terminalPaddingY float 2
  # Look: always dark, tokyonight night, Monaco 12 with Hack Nerd Font Mono for glyphs.
  s Workspace.appearance string dark
  s Workspace.customThemes themes "$THEME"
  s Workspace.darkThemeID string "$THEME_ID"
  s Workspace.terminalFontName string Monaco
  s Workspace.terminalFontPointSize float 12
  s Workspace.terminalFallbackFontNames array "Hack Nerd Font Mono"
  # Keys and cursor: left Option sends Alt (right still composes), a steady block.
  s Workspace.terminalOptionKeyBehavior string leftActsAsAlt
  s Workspace.terminalCursorStyle string block
  s Workspace.terminalCursorBlinkIntervalMilliseconds integer 0
  s Workspace.terminalCursorBlinkUsesCustomInterval bool false
}

s() {
  case $MODE in
  print) print_one "$@" ;;
  write) write_one "$@" ;;
  check) check_one "$@" ;;
  esac
}

# --- print ----------------------------------------------------------------------

print_one() {   # print_one <key> <type> <value...>
  local key=$1 type=$2
  shift 2
  case $type in
  json) printf '%s\n' "defaults write $DOMAIN $key -data \"\$(printf %s $(q "$(jq -cj . <<<"$1")") | xxd -p | tr -d '\\n')\"" ;;
  themes)
    echo "# apply keeps custom themes you made in Rex; this line alone would replace them"
    printf '%s\n' "defaults write $DOMAIN $key -data \"\$(xxd -p $(q "$1") | tr -d '\\n')\""
    ;;
  *) echo "defaults write $DOMAIN $key -$type $(q "$@")" ;;
  esac
}

# The words, single-quoted where the shell would split or expand them.
q() {   # q <word...>
  local w out="" plain='^[A-Za-z0-9_./:@%+=,-]+$'
  for w in "$@"; do
    [[ $w != *\'* ]] || die "cannot quote $w"
    if [[ $w =~ $plain ]]; then out+=" $w"; else out+=" '$w'"; fi
  done
  echo "${out# }"
}

# --- write ----------------------------------------------------------------------

write_one() {   # write_one <key> <type> <value...>
  local key=$1 type=$2 hex
  shift 2
  case $type in
  json | themes)
    hex=$(data_json "$key" "$type" "$1" | xxd -p | tr -d '\n')
    [[ -n $hex ]] || die "nothing to write for $key"
    defaults write "$DOMAIN" "$key" -data "$hex"
    ;;
  *) defaults write "$DOMAIN" "$key" "-$type" "$@" ;;
  esac
  WROTE=$((WROTE + 1))
}

# The JSON a data setting stores: the status table, or the custom themes over the
# stored ones.
data_json() {   # data_json <key> <json|themes> <value>
  case $2 in
  json) jq -cj . <<<"$3" ;;
  themes) themes_json "$(stored_json "$1")" ;;
  esac
}

# The custom themes to store over STORED (JSON, or empty): the file as is, or, when you
# made custom themes in Rex, those as stored, with this one replaced in place or added.
themes_json() {   # themes_json <stored>
  if [[ -n ${1:-} ]] && jq -e --arg id "$THEME_ID" 'type == "array" and any(.[]; .id != $id)' <<<"$1" >/dev/null 2>&1; then
    jq -cj --slurpfile f "$THEME" '$f[0][0] as $t
      | if any(.[]; .id == $t.id) then map(if .id == $t.id then $t else . end) else . + [$t] end' <<<"$1"
  else
    cat "$THEME"
  fi
}

# --- check ----------------------------------------------------------------------

snapshot() {   # exports the domain to SNAP
  [[ -n $SNAP ]] || SNAP=$(mktemp "${TMPDIR:-/tmp}/rex-settings.XXXXXX")
  defaults export "$DOMAIN" "$SNAP"
}

# A key's type (plutil's name) or value in the snapshot; empty when absent.
stored() {   # stored <key> <type|raw|json>
  local path=${1//./\\.}
  case $2 in
  type) plutil -type "$path" "$SNAP" 2>/dev/null || true ;;
  *) plutil -extract "$path" "$2" -o - "$SNAP" 2>/dev/null || true ;;
  esac
}
stored_json() {   # stored_json <key>: a data value, decoded
  [[ $(stored "$1" type) == data ]] || return 0
  stored "$1" raw | base64 -d
}

check_one() {   # check_one <key> <type> <value...>
  local key=$1 type=$2 want got
  shift 2
  got=$(stored "$key" type)
  case $type in
  json | themes)
    want="data:$(data_json "$key" "$type" "$1" | jq -S -c .)"
    got+=":$(stored_json "$key" | jq -S -c . 2>/dev/null || true)"
    ;;
  array)
    want="array:$(jq -c -n '$ARGS.positional' --args "$@")"
    got+=":$(stored "$key" json | jq -c . 2>/dev/null || true)"
    ;;
  float)
    want="float:$(printf '%f' "$1")"
    got+=":$(stored "$key" raw)"
    ;;
  *)
    want="$type:$1"
    got+=":$(stored "$key" raw)"
    ;;
  esac
  verdict "$key" "$want" "$got"
}

# One line per setting: ok, or what differs.
verdict() {   # verdict <key> <want> <got>, each type:value
  local want got
  want=$(shown "$2")
  if [[ $3 == "$2" ]]; then
    OK=$((OK + 1))
    printf 'ok      %s  %s\n' "$1" "$want"
  else
    DIFFER=$((DIFFER + 1))
    got=$(shown "$3")
    [[ $got != "$want" ]] || got="other $got"
    printf 'differs %s  want %s, got %s\n' "$1" "$want" "$got"
  fi
}
shown() {   # shown <type:value>
  case $1 in
  :) echo nothing ;;
  data:*) echo "JSON data" ;;
  *:*) echo "${1%%:*} ${1#*:}" ;;
  *) echo "$1" ;;
  esac
}

# Every setting as stored now, then Remote Control (never written: off is absent or
# false), then the count. DIFFER says how many differ.
check() {
  local rc
  OK=0 DIFFER=0
  snapshot
  MODE="check"
  settings
  rc="$(stored rex.client.remoteControl type):$(stored rex.client.remoteControl raw)"
  case $rc in
  : | bool:false) verdict rex.client.remoteControl off off ;;
  *) verdict rex.client.remoteControl off "$rc" ;;
  esac
  printf '%d settings: %d ok, %d differ\n' $((OK + DIFFER)) "$OK" "$DIFFER"
}

# --- apply ----------------------------------------------------------------------

running() { pgrep -x -U "$UID" Rex >/dev/null; }   # the app; the server is "rex"
closed() { ! running; }

# You at your own unlocked screen: /dev/console is yours (not loginwindow's root or
# another user's) and your console session is not locked. Rex relaunched behind a
# locked screen opens no window (seen Dec 12); with no GUI session, open -a fails.
at_the_screen() {
  local me xml i user
  me=$(id -un)
  [[ $(stat -f %Su /dev/console 2>/dev/null) == "$me" ]] || return 1
  xml=$(ioreg -n Root -d1 -a 2>/dev/null) || return 1
  for ((i = 0; ; i++)); do
    user=$(plutil -extract "IOConsoleUsers.$i.kCGSSessionUserNameKey" raw -o - - <<<"$xml" 2>/dev/null) || return 1
    if [[ $user == "$me" ]]; then
      [[ $(plutil -extract "IOConsoleUsers.$i.CGSSessionScreenIsLocked" raw -o - - <<<"$xml" 2>/dev/null) != true ]]
      return
    fi
  done
}

waits() {   # waits <seconds> <command...>: polls every half second
  local n=$(($1 * 2))
  shift
  until "$@"; do
    n=$((n - 1))
    ((n > 0)) || return 1
    sleep 0.5
  done
}

apply() {
  local backup
  # 0. Only with you at the screen; refuse before anything else.
  at_the_screen || die "screen locked or no GUI session; nothing changed"
  # 1. Back up the whole domain.
  mkdir -p "$BACKUPS"
  backup=$BACKUPS/$DOMAIN-$(date +%Y%m%dT%H%M%S).plist
  defaults export "$DOMAIN" "$backup"
  plutil -lint "$backup" >/dev/null
  echo "backup: $backup"
  echo "  undo: quit Rex, then defaults import $DOMAIN '$backup', then open -a Rex"
  # 2. Quit the app, never the server: the app rewrites its settings while it runs.
  if running; then
    osascript -e 'quit app "Rex"' >/dev/null || die "could not quit Rex; nothing written"
    waits 20 closed || die "Rex is still running; nothing written"
    echo "quit Rex (the server and its sessions keep running)"
  fi
  # 3. Write. The custom themes go over what is stored, so yours stay.
  snapshot
  MODE="write"
  settings
  echo "wrote $WROTE settings to $DOMAIN"
  # 4. Relaunch, and give it a moment to read them.
  open -a "$APP"
  waits 30 running || die "Rex did not start again (settings written; backup: $backup)"
  sleep 2
  echo "opened Rex"
  # 5. Check what the relaunched app sees.
  check
}

# --- main -----------------------------------------------------------------------

die() { echo "settings.sh: $*" >&2; exit 1; }
usage() {
  echo "usage: settings.sh [--check | --print]"
  echo "  (none)   at your unlocked screen: back up, quit the app, write, relaunch it, check"
  echo "  --check  read-only: ok or differs per setting; exit 1 if any differs"
  echo "  --print  the defaults commands it runs, not run"
}

main() {
  local mode=apply tool
  if (($# > 1)); then usage >&2; exit 2; fi
  case ${1:-} in
  "") ;;
  --check) mode=check ;;
  --print) mode=print ;;
  -h | --help) usage; exit 0 ;;
  *) usage >&2; exit 2 ;;
  esac
  [[ -d $APP ]] || die "Rex is not installed: no $APP"
  for tool in defaults plutil jq xxd base64; do
    command -v "$tool" >/dev/null || die "needs $tool"
  done
  if [[ $mode == apply ]]; then
    for tool in osascript open pgrep; do
      command -v "$tool" >/dev/null || die "needs $tool"
    done
  fi
  jq -e --arg id "$THEME_ID" 'length == 1 and .[0].id == $id and .[0].appearance == "dark"' "$THEME" >/dev/null 2>&1 ||
    die "missing, or not the tokyonight night theme Rex stored: $THEME"
  trap '[[ -z $SNAP ]] || rm -f "$SNAP"' EXIT
  case $mode in
  print)
    echo "# Rex app settings: settings.sh runs these while the app is closed."
    echo "# Never written: rex.client.remoteControl (checked: off), the update channel (Stable)."
    MODE="print"
    settings
    ;;
  check) check ;;
  apply) apply ;;
  esac
  ((DIFFER == 0)) || exit 1
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
