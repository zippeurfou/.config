# Rex config: the tmux setup, rebuilt Rex-native

Rex (Superlogical's terminal and multiplexer) replaces iTerm2 + tmux locally with the same
keys, pickers, agent attention and history. iTerm2 + tmux stay untouched, so either one works
at any time and you can compare them side by side.

Rex terms: **session** = workspace, **tab** = Rex window = tmux window, **pane** = Rex block.

## Principles (carried over from `tmux/README.md`)

- **One canonical layer + one local alias.** `C-b <key>` is the complete set; `Cmd+<key>` is a
  faster alias for the same actions. `Ctrl` is reserved for shell finders, except `Ctrl+1..9` and
  `Ctrl+Shift+Up/Down`.
- **session = project, tab = task, pane = view.** Sessions take their folder's name; you name tabs.
- **Quiet attention.** No banners, no sounds. Something on screen says *whether* agents wait,
  `Cmd+Up` takes you *there*, `Cmd+Left` brings you back.
- **Rex-native first.** A built-in action wherever it behaves like tmux; a custom Lua action only
  where tmux behavior differs or a test needs to run without key presses.
- **Tests are the contract.** Every custom action has a test on a throwaway Rex server that never
  touches the live one. Each test names the break it catches.
- **iTerm2 stays byte-identical.** Shared files (zsh, AeroSpace, opencode plugins) change only
  behind a Rex-only guard.

## Layout

```
rex/
├── init.lua        # requires the modules below, resume rules
├── util.lua        # helpers: names, aliases, messages, where-am-I, the sessions you were in
├── keys.lua        # the binding table: Cmd layer, Ctrl+1..9, C-b prefix (feeds the cheatsheet)
├── windows.lua     # named tab, rename tab/session, split in current dir, session here
├── projects.lua    # Cmd+P sessionizer
├── sessions.lua    # Cmd+O session switcher
├── history.lua     # Cmd+Left/Right, window-granular back/forward
├── agents.lua      # Cmd+Up jump to the longest-waiting agent, waiting counts
├── scratch.lua     # Cmd+/ persistent floating scratch shell, its menu
├── help.lua        # C-b ? cheatsheet
├── settings.sh     # app settings Lua cannot set yet (Rex keeps them in defaults)
├── tokyonight-night.theme.json  # the theme settings.sh installs, as Rex stored it
├── tests/          # throwaway-server suites + the opencode plugin suite
│   ├── run.sh      # runs them all
│   ├── lib.sh      # the throwaway server and the asserts
│   └── quiet.sh    # reads that add no focus-history entry, for suites that check history
├── README.md       # this file
└── PLAN.md         # how it was built, and the morning checklist
```

Rex reads only `init.lua`; `require` loads files next to it (flat, no subdirectories).
Apply edits with `rex config reload` (no file watcher). `rex config check` validates without
applying; `rex keymap` shows the merged result. `rex` is on PATH inside Rex panes; elsewhere it is
`"/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"`.

## Keys

| Key | Prefix | Action | Implementation |
|---|---|---|---|
| Cmd+T | `C-b c` | New tab in the current dir, asks `New window name: `, empty cancels | `new_tab_named` |
| Cmd+W | `C-b q` | Close pane | `pane.close` |
| Cmd+D | `C-b v` | Split side by side, current dir | `split_here` right |
| Cmd+Shift+D | `C-b s` | Split stacked, current dir | `split_here` down |
| Ctrl+1..9 | `C-b 1..9` | Tab N | `client.tab.goto` |
| Cmd+Shift+[ / ] | `C-b b` / `n` | Previous / next tab | `client.tab.previous` / `next` |
| Ctrl+Shift+Up / Down | `C-b <` / `>` | Move tab left / right (Rex's own default keys) | `client.tab.move.backward` / `forward` |
| Cmd+I/J/K/L | `C-b k/h/j/l` | Focus up / left / down / right | `pane.focus` |
| Cmd+Return | `C-b m` | Zoom toggle | `pane.zoom` |
| Cmd+P | `C-b f` | Projects picker | `projects` |
| Cmd+O | `C-b Tab` | Sessions picker | `sessions` |
| Cmd+/ | `C-b p` | Scratch toggle | `scratch_toggle` |
| | `C-b P` | Scratch menu | `scratch_menu` |
| Cmd+Left / Right | `C-b Left` / `Right` | History back / forward | `history_back` / `forward` |
| Cmd+Up | `C-b Up` | Jump to the agent waiting longest | `jump_waiting` |
| | `C-b H/J/K/L` | Resize by 5% of the split, one step per prefix | `pane.resize` |
| | `C-b o` | Close other panes | `pane.close_others` |
| | `C-b ,` / `$` | Rename tab / session | `rename_tab` / `rename_session` |
| | `C-b &` | Close tab | `client.tab.close` |
| | `C-b (` / `)` | Previous / next session | `session.previous` / `next` |
| | `C-b N` | Session named after the current folder | `session_here` |
| | `C-b *` | Native floating pane | `pane.new_floating` |
| | `C-b [` | Copy mode (vi keys) | `pane.copy_mode.enter` |
| | `C-b ?` | Cheatsheet, generated from `keys.lua` | `cheatsheet` |
| | `C-b r` | Reload config (Rex shows its own notice) | `client.config.reload` |
| | `C-b C-b` | Send `C-b` to the program (remote tmux) | `pane.send_key` |

Rex defaults that stay: Cmd+C/V, Cmd+F, Cmd+1..9, Cmd+. (Activity sidebar), Shift+Cmd+C, Cmd+,.
Rex defaults these keys replace: Cmd+K (Change Session, still on the session button left of the
tabs), Cmd+P (Go to Anything), Cmd+/ (sidebar), Cmd+Left/Right (line start and end), Cmd+Up
(previous prompt), Cmd+Return (auto split).

## Features

### Agent attention

- **Producer.** opencode's TUI already reports OSC 7501 program status: `working`, `blocked`
  (permission or question), `idle`, `clear` on exit. It never reports a finished turn.
  `~/.config/opencode/plugins/rex-attention/tui.ts` adds one plugin-owned record,
  `state=done:id=done:app=opencode` (`error` when the turn failed), once all the pane's shown work
  has ended and stayed quiet for 1.5 s. It clears that record when opencode starts (a crash can
  leave one behind), on the next turn and on a keypress in the pane. It never touches opencode's
  own root record, so it can never hide a prompt. It does nothing outside a Rex pane (it needs
  `REX_BLOCK` set, `TERM_PROGRAM` = `rex` and `TMUX` unset), so opencode under iTerm2 + tmux, or
  in a tmux inside Rex, behaves exactly as before.
- **Consumers.** Rex's own tab dots, the dot on the Activity button, the Dock badge (blocked,
  failed and unseen finished tabs) and the Activity sidebar (Cmd+.). The Cmd+O picker shows `● N`
  per session. `jump_waiting` picks `blocked` first, then `done`/`error`, oldest record first, only
  in panes still running opencode, never in the scratch shell. It skips the pane you are in and the
  agents it already took you to, until their record changes. It records a history entry, so
  Cmd+Left returns. Messages: `agents: none waiting`, `agents: off in scratch`.
- **Seen.** Rex's app decides what you have seen (badge, tab dot). No API exposes that, so Cmd+Up
  keeps its own memory. The pane you press it in and the pane it lands on count as seen, in the
  jump and in `● N`, until their record changes.

### History

A place is a tab. The Rex server already keeps a focus history of your moves (tab switches,
clicks, these actions) and skips closed tabs and killed sessions. Cmd+Left starts a walk from the
pane you press in. Each step asks the server for the next older tab and lands on the pane you left
there. It skips the scratch shell and the tabs the walk already holds, so each tab appears once.
Cmd+Right moves forward inside the walk; any other move ends the walk and drops what was ahead.
Back and forward cross sessions. The walk lives in memory, so `C-b r` drops it; the server's
history stays. Messages: `history: no older place`, `history: no newer place`,
`history: off in scratch`.

### Pickers

- **Cmd+P** lists the depth-1 folders of `~/Projects` (hidden included, no symlinks), by folder
  name, path as subtitle, sorted by path ignoring case. Session name = alias from
  `~/.config/tmux/sessionizer.aliases` (`<folder>=<name>`, `#` comments, exact key), else the folder
  name; leading dots stripped, `.` and `:` become `_`, empty becomes `session`. Switch to the session
  with exactly that name, else create it in that folder with a first tab named `term`. Esc does
  nothing. Like `sessionizer.sh` it honors `SESSIONIZER_ROOTS`, `PROJECTS_DIR`, `SESSIONIZER_EXTRAS`
  and `TMUX_SESSIONIZER_ALIASES`, read from the Rex server's environment.
- **Cmd+O** lists every session, yours included: the previous one first, so Enter goes back, then
  the others in Rex's order, each with its tab count and `● N` waiting agents. Enter switches; typed
  text that matches nothing creates a session with that name, trimmed, in `$HOME`. `Kill session…`
  and `Rename session…` end the list and open a second pick. Kill's starts with a Cancel row, the
  one Enter takes, so a stray Enter kills nothing. A session you pick there goes without a
  question, as in sessionx; killing your own takes you to the previous one. Rex has no way to read
  its focus history without moving you, so "previous" comes from util's own memory of the sessions
  where these actions ran.
- Both pickers' moves are history entries. Scripts skip the pickers with args: `projects dir=...`,
  `sessions session=...` (or `create=`, `kill=`, `rename=` with `name=`).

### Scratch

One persistent shell per session: the pane labeled `scratch`, alone in an 80% x 80% centered
floating layer. Cmd+/ opens it over your tab. Pressed inside the scratch, Cmd+/ hides it, and the
shell keeps running. From another tab, Cmd+/ brings the same shell to your tab, size kept. It
lives in the tab it was last shown over, so closing that tab closes it. When it opens from another
folder and its shell (zsh, bash, fish or sh) sits at a prompt, it sends Ctrl+C and then a `cd`
there, like floax. The Ctrl+C drops a half-typed line instead of running it. A busy scratch gets
nothing, and neither does one where Ctrl+C sends no signal (`stty -isig`). `C-b P`: size up and
down (5% a side, inside the tab, never under 10%), full, reset. No embed or pop. History and the
agent jump ignore it.

### Look and settings

AeroSpace tiles the Rex window alone on workspace 6 (`alt-6`), the way it tiles iTerm2 on Terminal.
Don't use macOS full screen, which takes the window out of AeroSpace. Tabs on top, always shown,
one icon each. No pane headers, a blue active-pane edge, compact panes with iTerm2's margins,
tokyonight night, Monaco 12 with Hack Nerd Font Mono for glyphs, left Option sends Alt, a steady
block cursor. Attention stays quiet: tab dots and the Dock badge, no banners, no sounds. Rex keeps
all this in the app's defaults, which Lua cannot set yet (`rex.set` only covers resume rules):

- `bash ~/.config/rex/settings.sh` applies them. It backs up first (to `~/.local/state/rex/`),
  quits and relaunches only the app (the server and your sessions keep running), and refuses on a
  locked screen. It never turns on Remote Control.
- `--check` verifies, read-only. `--print` shows the `defaults` commands.
- Change one of these in Rex's own Settings (say, toolbar Show on hover) and
  `tests/settings.test.sh` fails until `settings.sh` matches.

No setting removes the tab close x (it shows on hover), narrows the tabs (about 235 pt) or puts a
waiting count in the window.

### Persistence

The Rex server outlives the app, so quitting or relaunching Rex leaves every session running.
After a server restart it restores sessions, tabs, panes and directories. `nvim` comes back in its
directory (auto-session restores its own session), and `nvim <one file under ~>` comes back on that
file, as tmux-resurrect did. Other nvim command lines come back as a shell. Rex checks the file
again before the restart, so an argument that names no file (`+<cmd>`) never runs. The same rule
brings back an nvim that git opened on a commit message, with no git waiting for it. opencode does
not resume yet (opencode 2.4.6 strips Rex's resume token); same as under tmux today.

## Differences from tmux you will notice

- **Cmd+Left can miss a round trip.** If you step back with Cmd+Left, then leave that tab with a
  click or Ctrl+N and come back to it, Rex doesn't see the trip. The next Cmd+Left carries on from
  where the last one stopped, instead of going to the tab you just visited as tmux did. Cmd+Right
  undoes a wrong step, and after Cmd+T, Cmd+Up or a move from any picker, Cmd+Left starts over
  from where you are.

**Keys and messages**

- `C-b H/J/K/L` resize once per C-b, by 5% of the split (tmux: 5 cells, repeating). Press C-b
  again for the next step. `C-b b/n`, `C-b < >` and `C-b ( )` don't repeat either; Cmd+Shift+[ / ]
  and Ctrl+Shift+Up / Down are one chord.
- `C-b r` shows Rex's own reload notice, not `tmux: config reloaded`. A reload also forgets what
  Cmd+Up marked seen and Cmd+O's previous session. In the middle of a walk it drops forward, and
  the next back goes to the tab you came from, not further back.
- `history: no older place` and the other messages show as Rex's notice for a failed action,
  because Rex has no call for a plain message.
- `C-b $` starts empty; tmux filled in the current name.
- Rex allows two sessions with the same name (tmux refused). A lookup by name takes the first.

**History**

- After back and then any other move, forward is gone, but a deeper back can still reach the
  places you had stepped back over, in the order you last saw them.
- Your own `rex` commands and scripts, agents included, count as visits in the sessions they
  touch: focus and tab changes, renames, splits, and CLI reads with `-s`/`-b`
  (`rex session inspect`, `rex block call`, `rex block ls -A`). The app and the CLI are the same
  user to Rex, so they share one history.

**Pickers**

- No preview in either picker.
- Cmd+O puts the previous session first, then the others in Rex's order (sessionx sorted them by
  name), with no mark on the current one. "Previous" is the last session where one of these
  actions ran. It doesn't see switches made with Rex's own UI (sidebar, session button, `C-b ( )`).
- Names typed in Cmd+O keep `.` and `:` (tmux made them `_`), so `uv.nvim` typed there is not
  Cmd+P's `uv_nvim`.
- Cmd+P reads `PROJECTS_DIR` and the `SESSIONIZER_*` variables from the Rex server's environment,
  not your shell's. Nothing sets them today.

**Agents**

- No status line, so no `● N` in the window. Tab dots and the dot on the Activity button show that
  agents wait. The count is in Cmd+O and on the Dock badge (hidden while the Dock auto-hides); the
  list is in the Activity sidebar (Cmd+.).
- Only Cmd+Up marks an agent seen. Reach one with Ctrl+N, a click or Cmd+O and it stays in `● N`
  and in Cmd+Up's list, even after Rex's own tab dot clears. The pane you are in also counts while
  its finished turn shows, until you press a key or Cmd+Up there.
- A turn you watched finish can still light its tab. The plugin doesn't check focus; Rex's app
  decides what you saw.
- An agent in the scratch shell never counts, and Cmd+Up never goes there (tmux counted floax's).
- A prompt in a background opencode session, one the pane isn't showing, is invisible to Rex,
  because opencode reports only the session on screen. tmux lit the dot for it.
- If opencode refuses the write right when a turn settles (its renderer is suspended), that turn
  shows nothing.

**Scratch**

- One scratch per session; floax had one for everything. Another session, another scratch.
- It lives in the tab it was last shown over, and closing that tab (`C-b &`) closes the scratch
  shell too, without a warning.
- No embed or pop. floax's menu could move a window into the scratch, or the scratch out.
- When it follows you to another folder it sends Ctrl+C first, so a half-typed line there is
  dropped (floax appended the `cd` to it). It types only at a shell prompt, and each follow leaves
  an extra prompt line.

**Look**

- A toolbar row (traffic lights, session button, tabs, Activity button) replaces tmux's status bar;
  iTerm2 had no title bar. Settings > Interface > Toolbar behavior > Show on hover hides it (then
  update `settings.sh`, or its test fails).
- Tabs are about 235 pt wide and show a close x on hover. No setting changes either.
- Rex dims inactive panes; tmux didn't. Settings > Interface > Panes > Inactive Panes, Content
  opacity 100%, turns that off.
- Bright colors 9 to 14 are a shade lighter than in iTerm2, since Rex took the Ghostty theme file.

**Persistence and remote**

- opencode doesn't resume after a server restart; its pane comes back as a shell in its folder.
  Same as tmux today.
- No `tmux attach` over SSH. A Rex session needs a Rex app to show it, so use tmux for that.

## Tests

`bash ~/.config/rex/tests/run.sh` runs every suite. The Rex suites use throwaway Rex servers (own
state and runtime dirs, autostart off, endpoint checked before any change) and never touch the live
one. `guards.test.sh` checks the Rex-only lines in zsh and AeroSpace, and asks AeroSpace for a dry
run. `settings.test.sh` reads the app's settings and never writes them. Key presses themselves, the
app switching sessions, and what the app draws need a human: see the checklist in `PLAN.md`.

## Rollback

Quit Rex and open iTerm2: auto-attach still lands in tmux `main`. To remove the config, delete
`~/.config/rex/*.lua`; to remove the opencode plugin, delete `~/.config/opencode/plugins/rex-attention/`.
To undo the app settings, quit Rex, run `defaults import com.superlogical.rex <backup>` with the
backup `settings.sh` printed, and open Rex again. The zsh and AeroSpace changes do nothing under
iTerm2.
