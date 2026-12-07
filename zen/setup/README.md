# Zen setup tool

A temporary add-on that brings a Zen profile in line with a plan file. It shows every change it would make, you tick the ones you want, and it applies them through the same Zen and Firefox functions the menus call. It was written to finish a move from Arc, and it can run again later on a fresh profile.

Three rules shape it.

1. Additive. A run adds or changes what the plan lists. It removes two kinds of things only, both named in the plan: the essentials listed one by one in `remove_essentials`, and the built-in containers in `delete_containers`.
2. Zen wins. The tool reads Zen's state and never writes it back to the plan. What you change in Zen later stays, unless the plan still asks for the opposite and you tick it again.
3. Names, not ids. The plan names spaces and containers. The add-on looks up their ids in Zen at run time, so the same plan works on another profile.

It does not touch history, passwords, bookmarks or prefs. It makes no network request and writes no file. It reads one profile file, `customKeys.json`, to list your custom shortcuts. Cookies are cleared only when you delete a container.

Status: checked line by line against the extracted source of Zen 1.24.2b (Firefox 160) and run in Node against stubs of the functions it calls. The first run inside Zen is the real test, so read the preview before you press Apply.

## Files

| File | Role |
| --- | --- |
| `build_plan.py` | Seeds `plan.json` from Arc, read-only, and copies it into `addon/`. Standard library only. |
| `plan.example.json` | The plan schema with fake values. Start from this. |
| `plan.json`, `addon/plan.json` | Your plan. Personal, gitignored. |
| `addon/manifest.json` | Manifest v2, id `zen-setup@local`, one toolbar button. |
| `addon/popup/` | The preview and the Apply button. |
| `addon/experiment/api.js` | The parent-process code that reads and changes Zen. |
| `addon/experiment/schema.json` | The three functions the popup calls: `inspect`, `apply`, `lastRun`. |

## The plan

```bash
cp plan.example.json plan.json      # first time only, then edit it
uv run --no-project python build_plan.py
```

You write these keys by hand:

- `spaces[].name` and `spaces[].container`. A container is a name, or `null` for no container.
- `spaces[].arc`, which says where Arc keeps that space: the Arc space title, the Arc profile (`Default` or the Chromium folder name such as `Profile 2`), and `pins`. `loose` takes the pinned tabs outside folders, `all` also flattens folders, `none` takes nothing. Split views are flattened in every mode.
- `remove_essentials`, `shortcuts`, `delete_containers`. These describe Zen, not Arc.
- `arc`, the paths of Arc's files and which site-search keywords to import.

`build_plan.py` overwrites `spaces[].essentials` (Arc favorites of that profile), `spaces[].pins` and `search_engines` (rows of Arc's `keywords` table whose keyword starts with `search_alias_prefix`). A title you edited survives a re-seed as long as its URL is unchanged. A space without an `arc` key keeps the lists you wrote. Every other key is written back as it was, and the script stops without writing if seeding would change one.

Arc can stay open. The script reads `StorableSidebar.json` and works on a temporary copy of `Web Data`. Search templates need no rewriting, because Firefox reads `{searchTerms}` the way Chromium does, in the query, the path or the fragment (`SearchEngine.sys.mjs:338-410`). Templates with a placeholder Firefox does not know are skipped with a warning.

`--plan PATH` (or `ZEN_SETUP_PLAN`) moves the plan file. `--addon-dir DIR` (or `ZEN_SETUP_ADDON_DIR`) moves the copy. `--no-seed` copies your hand-edited plan into the add-on without reading Arc.

## Steps and the internals they call

Paths are relative to the extracted Zen 1.24.2b omni archives. Short names used below:

- `SpaceManager` is `browser/modules/zen/ZenSpaceManager.mjs`
- `PinnedTabs` is `browser/chrome/browser/content/browser/zen-components/ZenPinnedTabManager.mjs`
- `Migration` is `browser/modules/zen/ZenMigrationUtils.sys.mjs`
- `Tabbrowser` is `gre/moz-src/browser/components/tabbrowser/Tabbrowser.sys.mjs`
- `Containers` is `gre/moz-src/toolkit/components/contextualidentity/ContextualIdentityService.sys.mjs`
- `CustomKeys` is `gre/moz-src/browser/components/customkeys/CustomKeys.sys.mjs`
- `SearchService` is `gre/moz-src/toolkit/components/search/SearchService.sys.mjs`
- `WindowSync` is `browser/modules/zen/ZenWindowSync.sys.mjs`

The popup numbers the steps. There is one step per space in the plan, then essentials, pinned tabs, keyboard shortcuts in two parts, search engines and containers. With two spaces the shortcut parts are 5a and 5b.

### One step per space: the space exists and uses its container

- Looks up the space by name with `gZenWorkspaces.getWorkspaces()` (`SpaceManager:809`) and the container by label with `getPublicIdentities()` and `getUserContextLabel()` (`Containers:837`, `:883`). Firefox's default containers have no stored name, only a translated label, so the label is what the plan must use.
- Missing container: `ContextualIdentityService.create(name, "fingerprint", color)` (`Containers:403`), with the icon and color rule of Zen's Arc importer (`Migration:416-434`).
- Missing space: `gZenWorkspaces.createAndSaveWorkspace(name, undefined, true, containerId)` (`SpaceManager:2886`), then `propagateWorkspaces` if the space has no element yet. This is the importer's sequence (`Migration:625-646`). `true` means Zen does not switch to the new space.
- Wrong container: sets `containerTabId` on the space and calls `saveWorkspace` (`SpaceManager:1457`). The container picker in the space menu does exactly this (`contextChangeContainerTab`, `SpaceManager:3212-3224`). Tabs already open keep the container they have.

### Essentials

Needs `zen.workspaces.separate-essentials` to be on, which is the default. The step refuses to run otherwise.

- Reads the essentials of each container from the `#zen-essentials .zen-essentials-container` elements that `getEssentialsSection` maintains (`SpaceManager:367`).
- Pairs each planned essential with a tab already in that container, by exact URL first, then by host. It compares against the tab's pinned URL (`_zenPinnedInitialState`) and its current URL. A paired tab is reused and never duplicated, and the preview says which tab it kept.
- Remove: each row of `remove_essentials` names one essential by its container and its pinned URL. A tab matches when it sits in that container and its `_zenPinnedInitialState.entry.url` equals the row's URL character for character. The page the tab shows now does not count, and neither does the host. `"container": null` is no container, and `"builtin": true` limits the name to Firefox's own containers. A match that no planned entry claimed is closed with `gBrowser.removeTab` (`Tabbrowser:6716`) and stays in Zen's recently closed list.
- An essential is added only when its space exists and already uses the plan's container. Otherwise the row is skipped with the reason, so run the space's step first or in the same Apply.
- Add: creates an unloaded tab the way the importer does (`#createLazyTab`, `Migration:694-709`), through `gBrowser.addTrustedTab` (`Tabbrowser:3830`) with `createLazyBrowser`, then `gZenPinnedTabManager.addToEssentials` (`PinnedTabs:519`). `canEssentialBeAdded` (`PinnedTabs:1046`) only accepts the container of the active space, so for another container the tool passes `{ replicating: true }`, the flag window sync uses to skip that check. The tab is still filed under its own container.
- Order: moves the planned essentials to the front of their container, in plan order, with `gBrowser.moveTabBefore` and `moveTabAfter` (`Tabbrowser:8485`, `:8508`). Other essentials stay, after them.

One detail matters for keeping containers apart. `addTab` asks `getContextIdIfNeeded` (`SpaceManager:3340`, called at `Tabbrowser:4024`) for the container, and when the caller passes none, Zen substitutes the active space's container. The tool always passes a number, 0 included, and checks the tab's container after creation. A tab in the wrong container is removed and the change fails.

### Pinned tabs

- Collects the URLs already pinned in the space, folders included, from the space's `pinnedTabsContainer` (`SpaceManager:323`). A planned URL already there is skipped.
- A pin is added only when its space already uses the plan's container, like an essential.
- New pin: the same unloaded tab as above, then the three calls of the importer's `#pinTabInto` (`Migration:711-718`): set `zen-workspace-id`, `gBrowser.pinTab` (`Tabbrowser:1482`), `gZenWorkspaces.moveTabToWorkspace` (`SpaceManager:1833`). The pin lands at the bottom of the space's top level.
- Zen stores the pinned URL with the session (`TabState.sys.mjs:220`), which is what makes a second run skip it.

### Keyboard shortcuts, part a: reset everything to Zen's defaults

Runs when `shortcuts.reset_all` is true.

- Lists every custom binding before you apply. The list comes from `<profile>/customKeys.json`, read with `IOUtils.readJSON`, the file `CustomKeys` itself loads (`CustomKeys:37-39`). Each entry is checked against the live state, because Firefox writes that file about 1.5 s after a change (`gre/modules/JSONFile.sys.mjs:52`). A key counts as customized when `CustomKeys.getDefaultKey(id)` returns something (`CustomKeys:289`), the test `about:keyboard` uses (`CustomKeysParent.sys.mjs:77`).
- Reset: `CustomKeys.resetAll()` (`CustomKeys:258`), the call behind "Reset all" in `about:keyboard` (`CustomKeysParent.sys.mjs:291`). Every key goes back to what this Zen version ships. Firefox rewrites `customKeys.json` itself. The row is red because it drops every binding you made by hand.
- Set `shortcuts.reset_all` to `false` in `plan.json` after the first successful run, then run `build_plan.py --no-seed`. From then on a shortcut you change in `about:keyboard` is yours, and a later run will not offer to wipe it.
- The reset is offered only when something is customized beyond the bindings of part b. A run that already applied both parts therefore has nothing to do.
- Zen's defaults for `zen-workspace-switch-1` to `-10` are Ctrl+1 to Ctrl+0 (`browser/chrome/browser/content/browser/browser.xhtml:559-568`). They open the Nth space in sidebar order (`shortcutSwitchTo`, `SpaceManager:3400`). The step prints that order and does not change it.

### Keyboard shortcuts, part b: the plan's own bindings

Runs after part a. One row per entry of `shortcuts.set`, each with its own checkbox. `shortcuts.set_title` is the heading the popup shows.

- Set: `CustomKeys.changeKey(id, { modifiers, key })` (`CustomKeys:162`), the call `about:keyboard` makes (`CustomKeysParent.sys.mjs:242`). Modifiers use Firefox's names, sorted and comma separated as `about:keyboard` stores them (`CustomKeysParent.sys.mjs:326`). On macOS `accel` is Cmd and `control` is Ctrl, so `accel,control` is Ctrl+Cmd.
- Clear: `"clear": true` calls `changeKey(id, {})`, which is all `CustomKeys.clearKey` does (`CustomKeys:224`).
- Before it sets a combination, the tool scans every `<key>` of the window, add-on shortcuts included. A combination another key holds is skipped with the name of that key. On macOS it also refuses Ctrl+Cmd+Q, D, F and Space, which belong to the system.
- While a reset is pending in part a, every row is listed, because the reset would drop it. A row already in place says so and is set again after the reset.

The scheme this was written for moves Zen's shortcuts off Opt, the modifier of the AeroSpace window manager, onto Ctrl+Cmd. Default keys are from `browser.xhtml:556-588`.

| Key id | Zen default | New | Why |
| --- | --- | --- | --- |
| `zen-split-view-vertical` | Cmd+Opt+V | Ctrl+Cmd+V | Side by side. Same letter, no Opt. |
| `zen-split-view-horizontal` | Cmd+Opt+H | Ctrl+Cmd+S | Stacked. S as in tmux `prefix s` and Vim `Ctrl-w s`. Cmd+Opt+H is also "Hide Others" on macOS. |
| `zen-split-view-grid` | Cmd+Opt+G | Ctrl+Cmd+G | Same letter, no Opt. |
| `zen-split-view-unsplit` | Cmd+Opt+U | Ctrl+Cmd+U | Same letter, no Opt. Firefox's View Source is also Cmd+Opt+U (`browser.xhtml:387`). |
| `zen-library-toggle` | Opt+Shift+L | Ctrl+Cmd+L | AeroSpace binds Opt+Shift+L, so the default never reaches Zen. |
| `zen-copy-url-markdown` | Cmd+Opt+Shift+C | Ctrl+Cmd+C | No Opt. Sits next to Cmd+Shift+C, which copies the plain URL. |
| `zen-workspace-forward` | Cmd+Opt+Right | none | With two spaces, Ctrl+1 and Ctrl+2 are enough. |
| `zen-workspace-backward` | Cmd+Opt+Left | none | Same. |
| `zen-compact-mode-show-sidebar` | Cmd+Opt+S | none | Cmd+S already toggles compact mode. |

None of the six Ctrl+Cmd combinations is taken in 2b. Of the 121 `<key>` elements in `browser.xhtml`, only full screen uses Ctrl+Cmd (`key_enterFullScreen`, Ctrl+Cmd+F, `browser.xhtml:368`), and the DevTools keys added at startup use other modifiers (`gre/moz-src/devtools/startup/DevToolsStartup.sys.mjs:93-260`).

Firefox's own Opt shortcuts stay as they are: Save Page (Cmd+Opt+Shift+S, `browser.xhtml:331`), Picture-in-Picture (Cmd+Opt+Shift+], `:380`), View Source (Cmd+Opt+U, `:387`) and the DevTools keys (Cmd+Opt+I and friends). They all hold Cmd as well, and AeroSpace bindings on Opt and Opt+Shift only fire on that exact set of modifiers, so the two do not collide.

### Search engines

- Skips a keyword that `SearchService.getEngineByAlias` already knows (`SearchService:414`).
- Adds the rest with `SearchService.addUserEngine({ name, url, alias })` (`SearchService:751`), the call of the "Add search engine" dialog (`browser/chrome/browser/content/browser/search/addEngine.js:330-344`). `Services.search` no longer exists in Firefox 160.
- Firefox refuses two engines with one name (`SearchService:2626`). On a name clash the tool appends the keyword to the name.
- Engines belong to the profile, so they show in every space.

### Delete unused containers

This is the one step that clears site data, so it is the most guarded.

- Built-in containers only. Firefox's own containers (Personal, Work, Banking, Shopping) have a translated label and no stored name. A container you created or renamed has a `name` (`Containers:403`, `:497`), and the tool never deletes one, whatever its label. It checks `getPublicIdentityFromId(id).name` (`Containers:863`) in the preview and again right before deleting. Container 0, "no container", is refused too.
- A container that a plan space uses is never offered. One that a space still uses in Zen is skipped at run time with a message, so run that space's step first or in the same Apply.
- The row lists every pinned or essential tab the deletion would close, with title and URL. If one of them is not an essential listed in `remove_essentials`, the row is refused: it shows the reason, cannot be ticked and does not run. Move or unpin the tab, then refresh.
- Closes the container's tabs in every window. Firefox's own `closeContainerTabs` (`Containers:984`) walks `gBrowser.tabs`, which in Zen holds the active space only (`tabs.mjs:860-876`). The tool therefore walks `gZenWorkspaces.allStoredTabs` (`SpaceManager:3436`) first, waits for the content side to go away, then calls Firefox's function as a second pass.
- Deletes with `ContextualIdentityService.remove(id)` (`Containers:562`), which clears the container's cookies and site data. This is the sequence of the Settings page (`removeContainer`, `browser/chrome/browser/content/browser/preferences/config/containers.mjs:95-127`).
- If a tab refuses to close, the container is kept.

## Load

1. Run `build_plan.py` so that `addon/plan.json` exists, and read `plan.json`.
2. In Zen, check `about:config`: `extensions.experiments.enabled` must be `true`. Zen refuses the add-on's `experiment_apis` without it.
3. Open `about:debugging#/runtime/this-firefox`. The sidebar entry may read "This Zen".
4. Click "Load Temporary Add-on" and pick `addon/manifest.json`.

A "Zen Setup" button appears in the toolbar. If the toolbar hides it, open the Extensions panel (the puzzle icon) and click "Zen Setup" there.

## Review and apply

1. Open the Browser Console with Cmd+Shift+J and filter on `zen-setup`.
2. Click the button. The popup reads Zen's state and changes nothing. Each step lists its pending changes with a checkbox, or says "Nothing to do". Red lines close tabs, delete data or drop your shortcuts. A row marked "Refused" cannot be ticked, and it says why.
3. Untick anything you do not want. The checkbox next to a step title ticks or unticks the whole step.
4. Press "Apply ticked changes". Steps run in order. The console gets one `[zen-setup]` line per action, and the popup shows a summary per step: `done`, `unticked`, `nothing to do`, `incomplete` or `failed`.
5. The popup then reads the state again. Anything still listed is still pending.
6. Read the warnings under the summary. One appears when the sidebar order of the spaces differs from the plan's, because Ctrl+1 and Ctrl+2 follow the sidebar.

When something goes wrong:

- A change that cannot run yet, for example a container still in use, is skipped with its reason. The rest of the step runs.
- Any other error, such as a missing Zen function, stops that step. Later steps still run. The summary and the console name the function.
- If the popup closes during a run, the run still finishes. Reopen the popup to see "Last run".

## Verify

- Press Ctrl+1, then Ctrl+2. Each opens the space at that position in the sidebar.
- Try each new shortcut of part b, and check in `about:keyboard` that the cleared ones show no key.
- In each space, the first two essentials are the planned ones, in order, and they open in that space's container.
- The pins of each space match the plan.
- Type one of the keywords and a word in the address bar, for example `@doc test`.
- Open the popup again. It should say "Nothing to do: Zen already matches the plan", apart from entries you left unticked.
- Quit and restart Zen once, then check again. Essentials, pins and space containers travel with the session.

## Roll back

| Step | How |
| --- | --- |
| Space container | Right-click the space, open its container picker and choose the old container. A space the tool created: delete it from the same menu. A container it created: Settings, Containers, Remove. |
| Essentials | A removed one: reopen it from the recently closed tabs right away, or open the site and add it to Essentials again. An added one: right-click it and remove it from Essentials, or close it. Order: drag. |
| Pinned tabs | Right-click the pin and unpin or close it. |
| Shortcuts, reset | No single undo. The preview and the console list every binding the reset drops, with its old key. Set them again in `about:keyboard`, or restore a copy of `customKeys.json` while Zen is closed. |
| Shortcuts, own bindings | `about:keyboard`, reset the key. |
| Search engines | Settings, Search, select the engine, Remove. |
| Deleted containers | No undo. Create the container again in Settings and sign in again. It gets a new id. |

A backup of the profile folder, restored while Zen is closed, undoes everything at once.

## Remove the add-on

In `about:debugging`, click "Remove" on "Zen Setup (temporary)". A restart of Zen also drops it, because temporary add-ons do not survive one. The add-on stores nothing, so nothing is left behind. What it applied stays.

## Windows and sync

The tool works on the most recently used browser window, the one the popup opened in. Private windows and windows without spaces are refused.

Space data always reaches the other windows (`propagateWorkspacesToAllWindows`, `WindowSync:1351`). Tab changes reach them through Zen's window sync, which listens to the tab events these calls fire (`WindowSync:386-436`). With `zen.window-sync.enabled` off, new pins and essentials only show in the window you ran the tool from until the next restart. With one window open, none of this matters.

## Limits

- Only checked against Firefox 160. On another version the popup shows a warning and every step still checks that the functions it needs exist.
- Two spaces or two containers with the same name stop the step that needs them. Rename one.
- A planned essential is paired with an existing tab by exact URL, then by host. Two planned essentials on one host in one container need exact URLs to be told apart. Removal never goes by host.
- Reordering essentials in a container whose space is not active moves them in this window. Zen may not fire the event that tells other windows.
- Engine icons come from Firefox's favicon cache. An engine for a site you never visited has no icon until you do.
- A custom binding whose key does not exist in the window (a DevTools key before DevTools has opened, for example) can only be checked in `customKeys.json`. After a reset the tool waits up to 4 s for Firefox to rewrite that file.
- No Space Routing rules, no folders, no theme or icon changes.

## Publishing

`plan.json` and `addon/plan.json` hold personal URLs, titles and names. Both must stay gitignored, and the `.gitignore` in this folder covers them. It also covers `extras/vimium-settings.json`, which holds internal IP addresses. Everything else here is generic. Publish `plan.example.json` as the schema reference, and keep real values out of it.
