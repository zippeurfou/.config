#!/usr/bin/env bash
# Tests for settings.sh, the Rex app settings Lua cannot set (the defaults domain
# com.superlogical.rex). No Rex server, and the app is never quit or relaunched:
# settings.sh runs behind stand-ins that refuse to quit, launch or write, so only its
# read-only modes reach the live domain.
# Run: bash ~/.config/rex/tests/settings.test.sh   (ONLY=t02 for one test)
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
SETTINGS=${SETTINGS:-$ROOT/settings.sh}
THEME=$ROOT/tokyonight-night.theme.json
DOMAIN=com.superlogical.rex
RC=rex.client.remoteControl   # checked, never written
CHECKS=31   # the 30 settings verified after two relaunches on Dec 11, plus Remote Control off
OUT=""      # what settings.sh last said, shown under a failure

diag() { [[ -n $OUT ]] && grep -v '^ok ' <<<"$OUT" | sed 's/^/      | /'; return 0; }

# --- stand-ins ------------------------------------------------------------------

# First on PATH whenever settings.sh runs here. defaults export and read go through
# (export copies $FAKE_EXPORT instead, when set); ioreg and the console owner probe
# (stat -f %Su /dev/console) answer from $FAKE_IOREG and $FAKE_CONSOLE_USER when set;
# defaults write, osascript, open and the rest refuse, and log to $STUBS/calls.
STUBS=$(mktemp -d "${TMPDIR:-/tmp}/rxsettings.XXXXXX")
trap 'rm -rf "$STUBS"; stop_server' EXIT
cat >"$STUBS/stub" <<'EOF'
#!/bin/sh
tool=${0##*/}
case $tool in
defaults)
  case $1 in
  export)
    [ -n "${FAKE_EXPORT:-}" ] || exec /usr/bin/defaults "$@"
    if [ "$3" = - ]; then cat "$FAKE_EXPORT"; else cp "$FAKE_EXPORT" "$3"; fi
    exit ;;
  read | read-type) exec /usr/bin/defaults "$@" ;;
  esac ;;
ioreg)
  if [ -n "${FAKE_IOREG:-}" ]; then exec cat "$FAKE_IOREG"; fi
  exec /usr/sbin/ioreg "$@" ;;
stat)
  if [ -n "${FAKE_CONSOLE_USER:-}" ] && [ "$*" = "-f %Su /dev/console" ]; then echo "$FAKE_CONSOLE_USER"; exit; fi
  exec /usr/bin/stat "$@" ;;
esac
echo "$tool $*" >>"${0%/*}/calls"
exit 1
EOF
chmod +x "$STUBS/stub"
for tool in defaults ioreg stat osascript open killall pkill launchctl rex; do ln -s stub "$STUBS/$tool"; done

settings() { PATH="$STUBS:$PATH" bash "$SETTINGS" "$@"; }   # settings.sh, unable to change anything
refused() { cat "$STUBS/calls" 2>/dev/null; rm -f "$STUBS/calls"; }   # what it tried since the last look

# --- helpers --------------------------------------------------------------------

# Keys from settings.sh output: every one --check names, the ones that differ, the
# ones --print writes.
checked() { awk '$1 == "ok" || $1 == "differs" { print $2 }' | LC_ALL=C sort; }
differing() { awk '$1 == "differs" { print $2 }' | LC_ALL=C sort; }
written() { awk '$1 == "defaults" { print $4 }' | LC_ALL=C sort; }

# Printed commands are evaluated only if they match this, and only behind the stand-ins.
WRITES='^defaults write com\.superlogical\.rex Workspace\.'

# The bytes a printed `defaults write ... -data <hex>` command stores; defaults never runs.
data_of() {
  grep -E "$WRITES" <<<"$1" |
    PATH="$STUBS:$PATH" bash -c 'defaults() { printf %s "$5" | xxd -r -p; }; eval "$(cat)"'
}

# --print's commands, run against PLIST (a scratch file) instead of Rex's domain.
replay() {   # replay <plist>
  settings --print | grep -E "$WRITES" | PATH="$STUBS:$PATH" bash -c '
    defaults() {
      [ "$1 $2" = "write com.superlogical.rex" ] || { echo "replay: not a write to Rex: $*" >&2; exit 1; }
      shift 2
      /usr/bin/defaults write "$0" "$@"
    }
    eval "$(cat)"' "$1"
}

# settings.sh's themes_json, sourced: the custom themes apply writes over STORED.
themes_over() { PATH="$STUBS:$PATH" bash -c 'source "$1" && themes_json "$2"' _ "$SETTINGS" "$1"; }

# Theme names in order, and whether the entry with the file's id is the file's theme.
summary() { jq -c --slurpfile f "$THEME" '[map(.name), (map(select(.id == $f[0][0].id)) == $f[0])]' 2>&1; }

same() { cmp -s "$1" "$2" && echo same || echo different; }

# A stand-in ioreg Root node: one IOConsoleUsers entry per USER, locked for USER:locked.
fake_ioreg() {   # fake_ioreg <file> [user[:locked]...]
  local file=$1 entry
  shift
  {
    printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' \
      '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
      '<plist version="1.0"><dict><key>IOConsoleUsers</key><array>'
    for entry in "$@"; do
      printf '<dict><key>kCGSSessionUserNameKey</key><string>%s</string>' "${entry%:locked}"
      if [[ $entry == *:locked ]]; then printf '<key>CGSSessionScreenIsLocked</key><true/>'; fi
      printf '</dict>\n'
    done
    printf '%s\n' '</array></dict></plist>'
  } >"$file"
}

# settings.sh's at_the_screen, sourced, with ioreg and the console owner stood in.
screen_probe() {   # screen_probe <ioreg plist> <console owner>: yes, no, or missing
  FAKE_IOREG=$1 FAKE_CONSOLE_USER=$2 PATH="$STUBS:$PATH" bash -c '
    source "$1" && declare -F at_the_screen >/dev/null || { echo missing; exit; }
    if at_the_screen; then echo yes; else echo no; fi' _ "$SETTINGS" 2>/dev/null
}

# --- tests: each names the break it catches -------------------------------------

# Break: settings.sh encodes something other than what this Mac runs, which was verified
# after two relaunches on Dec 11: a value, a type (-int for a real), a stored format
# (left_sends_alt for leftActsAsAlt); or --check writes, quits or launches.
t01_check_passes_on_this_mac() {
  local status
  OUT=$(settings --check 2>&1)
  status=$?
  expect_eq "--check on the live domain: $CHECKS ok, 0 differ, exit 0" "$CHECKS ok, 0 differ, exit 0" \
    "$(grep -c '^ok ' <<<"$OUT") ok, $(grep -c '^differs ' <<<"$OUT") differ, exit $status"
  expect_eq "--check writes, quits and launches nothing" "" "$(refused)"
}

# Break: --check checks a key apply never writes, or apply writes one --check never
# checks (the lists drifted, or a setting fell out of both); or apply writes outside
# Rex's Workspace.* keys: Remote Control, the update channel, another app's domain.
t02_print_writes_every_checked_key() {
  local checks writes
  checks=$(settings --check 2>/dev/null | checked)
  OUT=$(settings --print 2>&1)
  writes=$(written <<<"$OUT")
  expect_eq "--check checks $RC" "$RC" "$(grep -Fx "$RC" <<<"$checks")"
  expect_eq "--print writes the other $((CHECKS - 1)) checked keys, and no other key" \
    "$((CHECKS - 1)): $(grep -vFx "$RC" <<<"$checks" | tr '\n' ' ')" \
    "$(grep -c . <<<"$writes"): $(tr '\n' ' ' <<<"$writes")"
  expect_eq "every line is a comment or a defaults write to a Workspace.* key of $DOMAIN" "" \
    "$(awk -v d="$DOMAIN" '!/^#/ && NF && !($1 == "defaults" && $2 == "write" && $3 == d && $4 ~ /^Workspace\./)' <<<"$OUT")"
  expect_eq "--print writes, quits and launches nothing" "" "$(refused)"
}

# Break: the theme file is missing, not JSON, holds another theme or one Rex would not
# offer as dark, or settings.sh writes another file or sets another theme id.
t03_theme_file_is_what_apply_writes() {
  OUT=$(settings --print 2>&1)
  expect_eq "tokyonight-night.theme.json is valid JSON" valid \
    "$(jq -e . "$THEME" >/dev/null 2>&1 && echo valid || echo invalid)"
  expect_eq "it holds one theme: tokyonight_night, dark" '[1,"tokyonight_night","dark"]' \
    "$(jq -c '[length, .[0].name, .[0].appearance]' "$THEME" 2>&1)"
  expect_eq "the dark theme --print sets is that theme" \
    "$(jq -r '.[0].id' "$THEME" 2>&1)" "$(awk '$4 == "Workspace.darkThemeID" { print $6 }' <<<"$OUT")"
  expect_eq "the custom themes --print writes are that file, byte for byte" same \
    "$(same <(data_of "$(grep -F ' Workspace.customThemes ' <<<"$OUT")") "$THEME")"
}

# Break: --check passes whatever is stored (then t01 proves nothing): a wrong value, a
# missing key, a real stored as an integer, a changed theme, Remote Control on; or the
# commands --print shows do not reproduce what --check expects.
t04_check_catches_each_kind_of_difference() {
  local applied=$STUBS/applied.plist doctored=$STUBS/doctored.plist status
  replay "$applied"
  OUT=$(FAKE_EXPORT=$applied settings --check 2>&1)
  status=$?
  expect_eq "--print's commands replayed into a scratch file pass --check" \
    "$CHECKS ok, exit 0" "$(grep -c '^ok ' <<<"$OUT") ok, exit $status"
  cp "$applied" "$doctored" 2>/dev/null
  {
    plutil -replace 'Workspace\.tabIconCount' -integer 3 "$doctored"
    plutil -remove 'Workspace\.paneDensity' "$doctored"
    plutil -replace 'Workspace\.terminalPaddingX' -integer 5 "$doctored"
    plutil -replace 'Workspace\.customThemes' -data "$(jq -cj '.[0].name = "changed"' "$THEME" | base64)" "$doctored"
    plutil -insert 'rex\.client\.remoteControl' -bool YES "$doctored"
  } >/dev/null 2>&1
  OUT=$(FAKE_EXPORT=$doctored settings --check 2>&1)
  status=$?
  expect_eq "each one differs, the rest are ok, exit 1" \
    "Workspace.customThemes Workspace.paneDensity Workspace.tabIconCount Workspace.terminalPaddingX $RC; $((CHECKS - 5)) ok, exit 1" \
    "$(differing <<<"$OUT" | tr '\n' ' ' | sed 's/ $//'); $(grep -c '^ok ' <<<"$OUT") ok, exit $status"
  expect_eq "--check writes, quits and launches nothing" "" "$(refused)"
}

# Break: re-running settings.sh deletes custom themes you made in Rex, or duplicates or
# moves its own; or, with only its own stored, writes anything but the file's bytes.
t05_custom_themes_you_made_stay() {
  local mine='{"id":"custom-mine","name":"mine","appearance":"light"}'
  local theirs='{"id":"custom-theirs","name":"theirs","appearance":"dark"}'
  local old
  OUT=""
  old=$(jq -c '.[0] | .name = "old"' "$THEME" 2>/dev/null)
  expect_eq "none stored: the file, byte for byte" same "$(same <(themes_over '') "$THEME")"
  expect_eq "only this one stored: the file, byte for byte" same \
    "$(same <(themes_over "$(cat "$THEME" 2>/dev/null)") "$THEME")"
  expect_eq "one of yours stored: kept, this one added after it" '[["mine","tokyonight_night"],true]' \
    "$(themes_over "[$mine]" | summary)"
  expect_eq "this one stored, changed, between two of yours: replaced in place" \
    '[["mine","tokyonight_night","theirs"],true]' "$(themes_over "[$mine,$old,$theirs]" | summary)"
}

# Break: on a Mac without Rex, settings.sh writes defaults for an app that is not
# there, quits or launches something, or stops without saying why.
t06_without_the_app_nothing_happens() {
  local mode status home
  home=$(mktemp -d "$STUBS/home.XXXXXX")
  for mode in --check --print ""; do
    OUT=$(HOME=$home REX_APP=$STUBS/Rex.app settings ${mode:+"$mode"} 2>&1)
    status=$?
    expect_eq "${mode:-apply} without the app: exit 1, says Rex is not installed" \
      "exit 1: settings.sh: Rex is not installed: no $STUBS/Rex.app" "exit $status: $OUT"
  done
  expect_eq "nothing backed up, quit, launched or written" ":" "$(ls -A "$home"):$(refused)"
}

# Break: a mistyped option (--chek) falls through to apply and quits the app.
t07_unknown_option_stops_at_usage() {
  local status home
  home=$(mktemp -d "$STUBS/home.XXXXXX")
  OUT=$(HOME=$home settings --chek 2>&1)
  status=$?
  expect_eq "--chek: exit 2 and the usage" "exit 2, usage: settings.sh [--check | --print]" \
    "exit $status, $(head -n 1 <<<"$OUT")"
  expect_eq "nothing backed up, quit, launched or written" ":" "$(ls -A "$home"):$(refused)"
}

# Break: an eval of --print output runs outside the stand-ins, or evaluates more than
# Workspace.* defaults writes, so a command --print ever emits (osascript quitting Rex,
# say) runs for real. The canaries here are harmless if they do run.
t08_print_output_runs_only_behind_the_stand_ins() {
  local real=$SETTINGS dir=$STUBS/noisy
  OUT=""
  mkdir -p "$dir"
  # settings.sh, plus lines its --print might emit one day: alone, and after a write
  cat >"$dir/settings.sh" <<EOF
bash '$real' "\$@"
echo "touch '$dir/ran'"
echo "osascript -e 'return 1'"
echo "defaults write $DOMAIN Workspace.tabIconCount -integer 1; osascript -e 'return 2'"
EOF
  SETTINGS=$dir/settings.sh replay "$STUBS/noisy.plist" >/dev/null 2>&1
  data_of "defaults write $DOMAIN Workspace.customThemes -data 00; osascript -e 'return 3'" >/dev/null 2>&1
  expect_eq "a line that is not a Workspace.* defaults write never runs" absent \
    "$([[ -e $dir/ran ]] && echo present || echo absent)"
  expect_eq "commands after a defaults write reach only the stand-ins" \
    $'osascript -e return 2\nosascript -e return 3' "$(refused)"
}

# Break: apply runs behind a locked screen (Rex came back with no window on Dec 12 and
# every check still passed) or without your GUI session (open -a fails after the quit,
# leaving Rex closed); or it backs up, quits or writes anything before it refuses.
t09_apply_needs_you_at_an_unlocked_screen() {
  local me how ioreg owner home status
  me=$(id -un)
  fake_ioreg "$STUBS/locked.plist" "$me:locked"
  fake_ioreg "$STUBS/unlocked.plist" "$me"
  for how in locked loginwindow; do
    if [[ $how == locked ]]; then ioreg=$STUBS/locked.plist owner=$me; else ioreg=$STUBS/unlocked.plist owner=root; fi
    home=$(mktemp -d "$STUBS/home.XXXXXX")
    OUT=$(HOME=$home FAKE_IOREG=$ioreg FAKE_CONSOLE_USER=$owner settings 2>&1)
    status=$?
    expect_eq "$how: apply refuses at once, exit 1" \
      "exit 1: settings.sh: screen locked or no GUI session; nothing changed" "exit $status: $OUT"
    expect_eq "$how: nothing backed up, quit, launched or written" ":" "$(ls -A "$home"):$(refused)"
  done
}

# Break: the probe refuses you at your own unlocked screen (apply could never run), or
# reads another console user's entry instead of yours.
t10_screen_probe_reads_your_session() {
  local me
  me=$(id -un)
  OUT=""
  fake_ioreg "$STUBS/mine.plist" "$me"
  fake_ioreg "$STUBS/theirs-locked.plist" "someone:locked" "$me"
  fake_ioreg "$STUBS/mine-locked.plist" "someone" "$me:locked"
  fake_ioreg "$STUBS/nobody.plist"
  expect_eq "your console, unlocked: at the screen" yes "$(screen_probe "$STUBS/mine.plist" "$me")"
  expect_eq "another user's entry locked, yours not: at the screen" yes \
    "$(screen_probe "$STUBS/theirs-locked.plist" "$me")"
  expect_eq "yours locked, after another user's: not" no "$(screen_probe "$STUBS/mine-locked.plist" "$me")"
  expect_eq "no console entry for you: not" no "$(screen_probe "$STUBS/nobody.plist" "$me")"
}

run_tests
