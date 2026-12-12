#!/usr/bin/env bash
# Tests for the harness (lib.sh), the config skeleton and util.lua.
# Run: bash ~/.config/rex/tests/harness.test.sh   (ONLY=t03 for one test)
# Throwaway Rex servers only; see lib.sh for how the live server stays untouched.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

# --- helpers --------------------------------------------------------------------

# util.<expr> in a rex do script on the test server, run against SESSION, with
# the k=v pairs (strings) in rex.args. Prints the value as JSON (null for nil), or
# the error. Wrapped in a table: rex do prints nothing for a bare true. --args, not
# k=v: after -e, rex do takes a value with a slash for a script path.
util_eval() {   # util_eval <session> <expr> [k=v...]
  local session=$1 expr=$2 kv out status named=(--arg dir "${CFG%/*}")
  shift 2
  for kv in "$@"; do named+=(--arg "${kv%%=*}" "${kv#*=}"); done
  out=$(rx do -s "$session" -e "package.path = rex.args.dir .. '/?.lua;' .. package.path
return { value = require('util').$expr }" --args "$(jq -n "${named[@]}" '$ARGS.named')" 2>&1)
  status=$?
  if jq -e 'type == "object"' <<<"$out" >/dev/null 2>&1; then jq -c '.value' <<<"$out"; else printf '%s\n' "$out"; fi
  return "$status"
}

# The tab (Rex window) that holds a block, read from the session view.
window_of() {   # window_of <session> <block>
  inspect "$1" | jq -r --arg b "$2" '.windows[] | select(any(.layers[].blocks[]; .block_id == $b)) | .window_id'
}

# A child run sources lib.sh, then calls start_server and new_session, with a rex
# wrapper that logs every call with its pid and edits whoami's answer (from the
# test server) with the jq FILTER. The guard must stop it before new_session.
expect_guard_aborts() {   # expect_guard_aborts <description> <jq filter>
  local dir out status calls server
  dir=$(mktemp -d "${TMPDIR:-/tmp}/rxguard.XXXXXX")
  cat >"$dir/rex" <<EOF
#!/usr/bin/env bash
printf '%s %s\n' "\$\$" "\$*" >>'$dir/calls'
case " \$* " in
*" whoami "*) out=\$('$REX' "\$@") || exit; jq -c --arg live "unix://\$HOME/Library/Application Support/rex/server.sock" '$2' <<<"\$out"; exit ;;
esac
exec '$REX' "\$@"
EOF
  chmod +x "$dir/rex"
  out=$(REX="$dir/rex" bash -c 'source "$1"; start_server; new_session zz; echo reached' _ "$LIB_DIR/lib.sh" 2>&1 </dev/null)
  status=$?
  calls=$(grep -v -e ' server run ' -e ' whoami ' "$dir/calls")
  server=$(awk '/ server run / { print $1; exit }' "$dir/calls")
  rm -rf "$dir"
  if [[ $status == 2 ]]; then ok "$1: the run aborts with exit 2"; else bad "$1: the run aborts with exit 2" "exit 2" "exit $status: $out"; fi
  expect_eq "$1: nothing else ran (only server run and whoami)" "" "$calls"
  if [[ -n $server ]] && ! kill -0 "$server" 2>/dev/null; then
    ok "$1: its throwaway server is gone"
  else
    bad "$1: its throwaway server is gone" "no process ${server:-<none started>}" "$(ps -o pid=,command= -p "${server:-0}")"
  fi
}

# A shell in BLOCK sits at its prompt: zsh's line editor took the tty out of
# canonical mode, so its startup files have all run.
at_prompt() { rx block call -b "$1" input_mode 2>/dev/null | jq -e '.canonical == false' >/dev/null; }
block_gone() { ! rx block ls -A -q --short=false | grep -qxF -- "$1"; }

# here(ctx) for a pane, as "session window block scratch".
here_of() {   # here_of <session> <block>
  local out got
  out=$(util_eval "$1" 'here({ session_id = rex.args.s, block_id = rex.args.b })' s="$1" b="$2")
  got=$(jq -r '"\(.session_id) \(.window_id) \(.block_id) \(.scratch)"' <<<"$out" 2>/dev/null) || got=$out
  printf '%s\n' "$got"
}

# The server counts some reads as a visit to the session in its focus history
# (rx session inspect, rx block call, session.view, session.list_blocks), which
# Cmd+Left steps back through. session.attach records nothing, so checks of that
# history read with it, and move with focus_block, which records the move.
quiet_first_pane() {   # quiet_first_pane <session>
  rx api call session.attach "$(jq -nc --arg s "$1" '{session_id: $s}')" |
    jq -r '[.view.windows[0].layers[] | select(.kind == "tiled")][0].blocks[0].block_id'
}
focus_on() { rx api call session.focus_block "$(jq -nc --arg s "$1" --arg b "$2" '{session_id: $s, block_id: $b}')" >/dev/null; }
# The pane one step back in the focus history, from its newest place.
one_back() { rx api call focus_history.reverse '{}' | jq -r '.block_id // "nowhere"'; }

# --- tests: each names the break it catches -------------------------------------

# Break: the guard trusts whatever server the CLI reached (a REX_SERVER leaking in
# from a Rex pane, a fallback to the default socket), so the run goes on to change
# the live server.
t01_guard_refuses_a_foreign_endpoint() {
  expect_guard_aborts "whoami names the live socket" '.endpoint = $live'
  expect_guard_aborts "whoami names another server's pid" '.pid = 1'
}

# Break: init.lua or a module fails to load or loads with warnings (a bad action
# field, a Rex call at load time), or the server reads another file than $CFG.
t02_real_config_loads_clean() {
  start_server
  local km
  km=$(rx keymap --json)
  expect_eq "the server reads \$CFG" "$CFG true" "$(jq -r '"\(.config.path) \(.config.exists)"' <<<"$km")"
  expect_eq "and reports nothing about it" "[]" "$(jq -c '.diagnostics' <<<"$km")"
}

# Break: session names drift from the ones tmux made (dots, colons, aliases), or a
# rex do script can no longer load util.lua.
t03_util_unit_suite_passes() {
  start_server
  local out
  out=$(rx do "$LIB_DIR/unit.lua" dir="${CFG%/*}" 2>&1)
  if jq -e '(.failed | length) == 0 and .passed > 0' <<<"$out" >/dev/null 2>&1; then
    ok "unit.lua: all $(jq -r .passed <<<"$out") cases pass"
  else
    bad "unit.lua: all cases pass" "no failed case" "$(jq -r '.failed[]?' <<<"$out" 2>/dev/null || printf '%s' "$out")"
  fi
}

# Break: an action keys.lua binds is missing or misspelled (a module not required,
# a stub dropped), so its key does nothing.
t04_every_custom_action_is_defined() {
  start_server
  local actions name missing=()
  actions=$(rx actions --json)
  for name in new_tab_named rename_tab rename_session split_here session_here projects sessions \
    history_back history_forward jump_waiting scratch_toggle scratch_menu cheatsheet; do
    jq -e --arg n "$name" 'any(.actions[]; .name == $n and .kind == "lua" and (.title // "") != "")' \
      <<<"$actions" >/dev/null 2>&1 || missing+=("$name")
  done
  expect_eq "each custom action is defined, with a palette title" "" "${missing[*]}"
}

# Break: split_here and the scratch cd open in the wrong directory: block_cwd reads
# the wrong process, or gives nothing for a pane in another session (not attached).
t05_block_cwd_reads_the_pane_directory() {
  start_server
  mkdir -p "$RT/work/uv.nvim" "$RT/work/other"
  local a b
  a=$(new_session a "$RT/work/uv.nvim")
  b=$(new_session b "$RT/work/other")
  expect_eq "a pane's directory" "\"$RT/work/uv.nvim\"" \
    "$(util_eval "$a" 'block_cwd(rex.args.s, rex.args.b)' s="$a" b="$(first_block "$a")")"
  expect_eq "a pane in another session" "\"$RT/work/other\"" \
    "$(util_eval "$a" 'block_cwd(rex.args.s, rex.args.b)' s="$b" b="$(first_block "$b")")"
  expect_eq "an unknown pane gives nothing" null \
    "$(util_eval "$a" 'block_cwd(rex.args.s, rex.args.b)' s="$a" b=block:00000000-0000-0000-0000-000000000000)"
}

# Break: history and the agent jump treat the scratch shell as a place (the label
# not matched), or every pane as scratch.
t06_is_scratch_matches_the_label() {
  start_server
  local s sb t tb
  s=$(new_session s)
  sb=$(new_tab "$s" floaty)
  rx block rename -s "$s" "$sb" scratch
  t=$(new_session t)
  tb=$(new_tab "$t" floaty)
  rx block rename -s "$t" "$tb" scratch
  expect_eq "the pane labeled scratch" true "$(util_eval "$s" 'is_scratch(rex.args.s, rex.args.b)' s="$s" b="$sb")"
  expect_eq "another pane" false "$(util_eval "$s" 'is_scratch(rex.args.s, rex.args.b)' s="$s" b="$(first_block "$s")")"
  expect_eq "a scratch pane in another session" true "$(util_eval "$s" 'is_scratch(rex.args.s, rex.args.b)' s="$t" b="$tb")"
}

# Break: history records the wrong tab (the active one, not the pressing pane's),
# or here drops the scratch flag that turns history and the jump off there.
t07_here_names_the_pane_tab_and_scratch() {
  start_server
  local s first sb
  s=$(new_session h)
  first=$(first_block "$s")
  sb=$(new_tab "$s" second)   # not the active tab, so the active one can't pass by luck
  rx block rename -s "$s" "$sb" scratch
  expect_eq "a scratch pane in the second tab" "$s $(window_of "$s" "$sb") $sb true" "$(here_of "$s" "$sb")"
  expect_eq "a plain pane in the first tab" "$s $(window_of "$s" "$first") $first false" "$(here_of "$s" "$first")"
}

# Break: a move dies where no app can be asked to switch (a rex do script) because
# queue_select raises instead of returning false.
t08_queue_select_without_an_app_is_false() {
  start_server
  local s
  s=$(new_session q)
  expect_eq "queue_select with no client" false "$(util_eval "$s" 'queue_select(rex.args.s)' s="$s")"
}

# Break: messages never reach you, or reach you as "util.lua:N: ..." because the
# error carries a position.
t09_message_shows_the_exact_text() {
  start_server
  local s out status
  s=$(new_session m)
  out=$(util_eval "$s" 'message(rex.args.text)' s="$s" text="history: no older place")
  status=$?
  expect_eq "it ends the run with the bare text as its error" "1 Error: history: no older place" "$status $out"
}

# Break: the agent tests fake something no real opencode pane shows: a program not
# named opencode, or a record neither opencode nor the rex-attention plugin writes.
t10_fake_agent_looks_like_opencode() {
  start_server
  local s blocked finished records='[.records[] | "\(.id) \(.state) \(.effective_app)"] | join(", ")'
  s=$(new_session a)
  blocked=$(fake_agent "$s" blocked)
  finished=$(fake_agent "$s")
  expect_eq "its program is named opencode" opencode "$(rx block call -b "$blocked" process | jq -r .foreground.name)"
  expect_eq "blocked is opencode's own root record" "null blocked opencode" \
    "$(rx block call -b "$blocked" program_status | jq -r "$records")"
  expect_eq "done, the default, is the plugin's id=done record" "done done opencode" \
    "$(rx block call -b "$finished" program_status | jq -r "$records")"
}

# Break: act runs actions from the wrong pane or origin, hides their errors, or
# fails every action that asks the app to switch (tests have no app). Runs on a
# fixture config, not $CFG.
t11_act_runs_an_action_the_way_a_key_does() {
  local fixture s b out status
  fixture=$(mktemp "${TMPDIR:-/tmp}/rxact.XXXXXX")
  cat >"$fixture" <<'EOF'
rex.action{ name = "where", title = "Where", run = function(ctx)
  return { origin = ctx.origin, session_id = ctx.session_id, block_id = ctx.block_id }
end }
rex.action{ name = "says", title = "Says", run = function(ctx, args) error(args.text, 0) end }
rex.action{ name = "switches", title = "Switches", run = function(ctx)
  rex.client.queue("session.select", { session_id = ctx.session_id })
  return { switched = true }
end }
EOF
  CFG=$fixture start_server
  s=$(new_session a)
  b=$(new_tab "$s" second)
  expect_eq "the action sees a key press in that pane" "key $s $b" \
    "$(act where "$s" "$b" | jq -r '"\(.origin) \(.session_id) \(.block_id)"')"
  if queued; then bad "and nothing was queued" "no client action" "queued"; else ok "and nothing was queued"; fi
  out=$(act says "$s" "$b" text="history: no older place")
  status=$?
  expect_eq "a failing action prints its error and fails" "1 Error: history: no older place" "$status $out"
  out=$(act switches "$s" "$b" 2>&1)
  status=$?
  expect_eq "an action that queues a switch succeeds, quietly" '0 {"switched":true}' "$status $out"
  if queued; then ok "and queued says it asked the app"; else bad "and queued says it asked the app" "queued" "not queued"; fi
  rm -f "$fixture"
}

# Break: test panes and actions get the caller's environment: TMUX and TMUX_PANE
# (anything in a test that calls tmux reaches your live tmux) and ZDOTDIR (a test
# shell runs your zsh files). The caller here has fakes of all three.
t12_panes_and_actions_get_a_clean_environment() {
  local fixture s where
  fixture=$(mktemp "${TMPDIR:-/tmp}/rxenv.XXXXXX")
  echo 'rex.action{ name = "env", title = "Env", run = function() return { env = rex.exec({ "/usr/bin/env" }).stdout } end }' >"$fixture"
  TMUX=/tmp/tmux-fake/default,1,0 TMUX_PANE=%99 ZDOTDIR=/tmp/zdot-fake CFG=$fixture start_server
  s=$(rx new envcheck --shell=none --json -- /bin/sh -c "env >'$RT/pane.tmp' && mv '$RT/pane.tmp' '$RT/pane.env'; exec /bin/sleep 86400" |
    jq -r .session_id)
  wait_for 3 test -s "$RT/pane.env" || echo "      (harness: the pane never wrote its environment)"
  act env "$s" "$(first_block "$s")" | jq -r .env >"$RT/exec.env"
  for where in pane exec; do
    expect_eq "$where: no TMUX or TMUX_PANE" "" "$(grep -E '^TMUX(_PANE)?=' "$RT/$where.env")"
    expect_eq "$where: ZDOTDIR is the test server's own dir" "ZDOTDIR=$RT/zdot" "$(grep '^ZDOTDIR=' "$RT/$where.env")"
    expect_eq "$where: NO_TMUX=1, 55-tmux.zsh's opt-out" "NO_TMUX=1" "$(grep '^NO_TMUX=' "$RT/$where.env")"
  done
  expect_eq "and that dir is empty: zsh finds no rc file in it" "" "$(ls -A "$RT/zdot" 2>&1)"
  rm -f "$fixture"
}

# Break: a real login shell in a test pane (new tabs and splits, the scratch shell,
# panes restored after a restart) runs your zsh files: history into ~/.zsh_history,
# your prompt hooks. The caller's ZDOTDIR here holds zsh files that only leave a mark.
t13_login_shells_in_panes_leave_your_zsh_alone() {
  local fake f hist out s b
  fake=$(mktemp -d "${TMPDIR:-/tmp}/rxzdot.XXXXXX")
  for f in .zshenv .zprofile .zshrc .zlogin; do printf 'print -r -- %s >>%q\n' "$f" "$fake/read" >"$fake/$f"; done
  hist=$(stat -f '%m %z' "$HOME/.zsh_history" 2>&1)
  ZDOTDIR=$fake start_server
  # A command run through the login shell, its interactive files too (rex execs the command).
  b=$(rx new cmd --interactive --json -- /usr/bin/true | jq -r '.initial_windows[0].block_ids[0]')
  wait_for 5 block_gone "$b" || echo "      (harness: the command pane never finished)"
  # A plain login shell (rex starts it through login -p), closed at its prompt the
  # way a server stop closes it: SIGHUP, and zsh saves its history on the way out.
  out=$(rx new plain --json)
  s=$(jq -r .session_id <<<"$out")
  b=$(jq -r '.initial_windows[0].block_ids[0]' <<<"$out")
  wait_for 5 at_prompt "$b" || echo "      (harness: the login shell never reached its prompt)"
  rx block close -s "$s" "$b"
  wait_for 5 test -e "$RT/zdot/.zsh_history"
  expect_eq "they read none of the caller's zsh files" "" "$(cat "$fake/read" 2>/dev/null)"
  expect_eq "the shell's history goes to the test server's ZDOTDIR" "$RT/zdot/.zsh_history" \
    "$(ls "$RT/zdot/.zsh_history" 2>&1)"
  expect_eq "and ~/.zsh_history is untouched (mtime, size)" "$hist" "$(stat -f '%m %z' "$HOME/.zsh_history" 2>&1)"
  rm -rf "$fake"
}

# Break: util.here or util.is_scratch reads a session in a way the server counts
# as a visit there, so asking where a pane is (history, the agent jump, the
# pickers) adds places to the focus history that Cmd+Left steps back through.
t14_util_reads_leave_the_focus_history_alone() {
  start_server
  local a b c a1 b1 c1 expr got
  a=$(new_session a); b=$(new_session b); c=$(new_session c)
  a1=$(quiet_first_pane "$a"); b1=$(quiet_first_pane "$b"); c1=$(quiet_first_pane "$c")
  for expr in 'here({ session_id = rex.args.s, block_id = rex.args.b })' 'is_scratch(rex.args.s, rex.args.b)'; do
    focus_on "$a" "$a1"
    focus_on "$b" "$b1"   # the newest places: a1, then b1
    util_eval "$b" "$expr" s="$c" b="$c1" >/dev/null
    got=$(one_back)       # a1, unless reading c put c1 on top
    case $got in "$a1") got=a1 ;; "$b1") got=b1 ;; "$c1") got=c1 ;; esac
    expect_eq "util.${expr%%(*} on another session's pane records no visit there" a1 "$got"
  done
}

run_tests
