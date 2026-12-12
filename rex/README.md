# Rex config: the tmux setup, rebuilt Rex-native

Rex (Superlogical's terminal and multiplexer) replaces iTerm2 + tmux locally with the same
keys, pickers, agent attention and history. iTerm2 + tmux stay untouched, so either one works
at any time and you can compare them side by side.

Rex terms: **session** = workspace, **tab** = Rex window = tmux window, **pane** = Rex block.

## Principles (carried over from `tmux/README.md`)

- **One canonical layer + one local alias.** `C-b <key>` is the complete set; `Cmd+<key>` is a
  faster alias for the same actions. `Ctrl` is reserved for shell finders, except `Ctrl+1..9`.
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
├── util.lua        # pure helpers: names, aliases, messages, where-am-I
├── keys.lua        # the binding table: Cmd layer, Ctrl+1..9, C-b prefix (feeds the cheatsheet)
├── windows.lua     # named tab, rename tab/session, split in current dir, session here
├── projects.lua    # Cmd+P sessionizer
├── sessions.lua    # Cmd+O session switcher
├── history.lua     # Cmd+Left/Right, window-granular back/forward
├── agents.lua      # Cmd+Up jump to the longest-waiting agent, waiting counts
├── scratch.lua     # Cmd+/ persistent floating scratch shell, its menu
├── help.lua        # C-b ? cheatsheet
├── settings.sh     # app settings Lua cannot set yet (Rex keeps them in defaults)
├── tests/          # throwaway-server suites + the opencode plugin suite
├── README.md       # this file
└── PLAN.md         # how it was built, and the morning checklist
```

Rex reads only `init.lua`; `require` loads files next to it (flat, no subdirectories).
Apply edits with `rex config reload` (no file watcher). `rex config check` validates without
applying; `rex keymap` shows the merged result.

## Keys

| Key | Prefix | Action | Implementation |
|---|---|---|---|
| Cmd+T | `C-b c` | New tab in the current dir, asks `New window name: `, empty cancels | `new_tab_named` |
| Cmd+W | `C-b q` | Close pane | `pane.close` |
| Cmd+D | `C-b v` | Split side by side, current dir | `split_here` right |
| Cmd+Shift+D | `C-b s` | Split stacked, current dir | `split_here` down |
| Ctrl+1..9 | `C-b 1..9` | Tab N | `client.tab.goto` |
| Cmd+Shift+[ / ] | `C-b b` / `n` | Previous / next tab | `client.tab.previous` / `next` |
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
| | `C-b &` | Close tab | built-in close tab |
| | `C-b (` / `)` | Previous / next session | `session.previous` / `next` |
| | `C-b N` | Session named after the current folder | `session_here` |
| | `C-b *` | Native floating pane | `pane.new_floating` |
| | `C-b [` | Copy mode (vi keys) | `pane.copy_mode.enter` |
| | `C-b ?` | Cheatsheet, generated from `keys.lua` | `cheatsheet` |
| | `C-b r` | Reload config (Rex shows its own notice) | `client.config.reload` |
| | `C-b C-b` | Send `C-b` to the program (remote tmux) | `pane.send_key` |

Rex defaults that stay: Cmd+C/V, Cmd+F, Cmd+1..9, Cmd+. (Activity sidebar), Shift+Cmd+C, Cmd+,.

## Features

### Agent attention

- **Producer.** opencode's TUI already reports OSC 7501 program status: `working`, `blocked`
  (permission or question), `idle`, `clear` on exit. It never reports a finished turn.
  `~/.config/opencode/plugins/rex-attention/tui.ts` adds one plugin-owned record,
  `state=done:id=done:app=opencode` (`error` when the turn failed), once all the pane's shown work
  has ended and stayed quiet for 1.5 s. It clears that record on the next turn and on a keypress
  in the pane. It never touches opencode's own root record, so it can never hide a prompt. It does
  nothing unless `REX_BLOCK` is set, `TERM_PROGRAM` is `rex` and `TMUX` is unset, so opencode
  under iTerm2 + tmux behaves exactly as before.
- **Consumers.** Rex's own tab indicators, the Dock badge (blocked, failed and unseen finished
  tabs) and the Activity sidebar (Cmd+.). The Cmd+O picker shows `● N` per session.
  `jump_waiting` picks `blocked` first, then `done`/`error`, oldest first, only panes still running
  opencode, skipping the pane you are in and targets it already took you to. It records a history
  entry, so Cmd+Left returns. Messages: `agents: none waiting`, `agents: off in scratch`.
- **Seen.** Rex's app decides what you have seen (badge, tab dot). No API exposes that, so the
  jump keeps its own "already visited" set.

### History

A place is a tab. Each tab appears once; a revisit moves it to the newest end. Back and forward
work across sessions; forward works only after back; any other move drops what was ahead. Closed
tabs and sessions are skipped. Scratch is never recorded. Messages: `history: no older place`,
`history: no newer place`, `history: off in scratch`. Built on Rex's server focus history plus a
forward stack in module state.

### Pickers

- **Cmd+P** lists the depth-1 folders of `~/Projects` (hidden included, no symlinks), by folder
  name, path as subtitle. Session name = alias from `~/.config/tmux/sessionizer.aliases`
  (`<folder>=<name>`, `#` comments, exact key), else the folder name; leading dots stripped, `.` and
  `:` become `_`, empty becomes `session`. Switch to the session with exactly that name, else create
  it in that folder with a first tab named `term`. Esc does nothing. Rex's picker has no preview.
- **Cmd+O** lists every session, the previous one first and preselected, with tab count and `● N`
  waiting agents. Enter switches; typed text that matches nothing creates a session with that name
  in `$HOME`. Kill and rename are entries at the end of the list.

### Scratch

One persistent shell per session in an 80% x 80% centered floating layer. Cmd+/ opens and closes
it, from outside or inside. When it opens from another directory and the shell sits at a prompt,
it types a `cd` there, like floax. `C-b P`: size up, size down, full, reset. History and the agent
jump ignore it.

### Look and settings

Full screen, tabs on top, compact tabs without close buttons, no pane headers, a blue active-pane
edge, tokyonight night, the iTerm2 fonts, left Option sends Alt, quiet notifications. Rex keeps
these in the app's defaults, which Lua cannot set yet (`rex.set` only covers resume rules), so
`settings.sh` applies them. Anything it cannot reach is listed in `PLAN.md`.

### Persistence

The Rex server outlives the app and restores sessions, tabs, panes and directories after a
restart. `nvim` comes back in its directory (auto-session restores its own session). opencode does
not resume yet (opencode 2.4.6 strips Rex's resume token); same as under tmux today.

## Differences from tmux you will notice

Filled in after the build; see `PLAN.md`.

## Tests

`bash ~/.config/rex/tests/run.sh` runs every suite on throwaway Rex servers (own state and runtime
dirs, autostart off, endpoint checked before any change). Key presses themselves, the app switching
sessions, and what the app draws need a human: see the checklist in `PLAN.md`.

## Rollback

Quit Rex and open iTerm2: auto-attach still lands in tmux `main`. To remove the config, delete
`~/.config/rex/*.lua`; to remove the opencode plugin, delete `~/.config/opencode/plugins/rex-attention/`.
