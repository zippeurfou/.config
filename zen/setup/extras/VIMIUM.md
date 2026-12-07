# Vimium in Zen

`vimium-settings.json` is a Vimium backup built from Arc's Vimium storage (Default profile,
Vimium 2.4.2). It carries four settings:

- exclusion rules that turn Vimium fully off on Gmail and on two internal hosts
- the Tokyo Night "CSS for Vimium UI", copied as stored in Arc
- "New tab URL" set to "Browser's default new tab page", which is what Arc's Vimium uses today
- custom key mappings that unmap every key that opens the Vomnibar

## Private data

Two of the exclusion rules hold internal IP addresses, so `vimium-settings.json` is private.
Keep it gitignored in the public dotfiles repo and don't copy the addresses into tracked files.
This doc leaves them out on purpose.

## Steps

1. Install Vimium (by Phil Crosby, add-on ID `{d7742d87-e61d-4b78-b8a1-b469842139fa}`) from
   https://addons.mozilla.org/en-US/firefox/addon/vimium-ff/
2. In `about:addons`, open Vimium, go to the Permissions tab and turn on "Access your data for
   all websites". Vimium does nothing on web pages without it. While it's missing, the Vimium
   toolbar popup shows an "Enable all hosts permission" button instead.
3. Open Vimium's options page. On macOS that's `about:addons` > Vimium > three-dot menu >
   Preferences. The "Options" link in the Vimium toolbar popup opens the same page.
4. Scroll to "Backup and Restore". Under "Restore", choose `vimium-settings.json` from this
   folder. Vimium confirms with "Settings have been restored from the backup."
5. Check the result. "Excluded URLs and keys" lists three patterns, "Custom key mappings" shows
   the `unmap` lines and "CSS for Vimium UI" starts with `/* Copy the content into the`. Open
   https://mail.google.com and click the Vimium toolbar icon. The popup should say "No Vimium
   keys are enabled on this page." On any other page, `o` and `T` should do nothing. Reload any
   tab that was already open before you installed Vimium.

uBlock Origin (by Raymond Hill, add-on ID `uBlock0@raymondhill.net`):
https://addons.mozilla.org/en-US/firefox/addon/ublock-origin/

## Why the Vomnibar keys are unmapped

The Vomnibar searches history, bookmarks and open tabs across the whole profile. The workspace
filter add-on only covers Zen's own address bar, so in a screen share from Work the Vomnibar
could list Perso pages. The backup unmaps every default Vimium key that opens it:

| Key | Command | Vimium's description |
| --- | --- | --- |
| `o` | `Vomnibar.activate` | Open URL, bookmark or history entry |
| `O` | `Vomnibar.activateInNewTab` | Open URL, bookmark or history entry in a new tab |
| `T` | `Vomnibar.activateTabSelection` | Search through your open tabs |
| `b` | `Vomnibar.activateBookmarks` | Open a bookmark |
| `B` | `Vomnibar.activateBookmarksInNewTab` | Open a bookmark in a new tab |
| `ge` | `Vomnibar.activateEditUrl` | Edit the current URL |
| `gE` | `Vomnibar.activateEditUrlInNewTab` | Edit the current URL and open in a new tab |
| `:` | `Vomnibar.activateCommandSelection` | Execute a Vimium command |

The first seven are the 2.4.2 defaults on AMO. `:` only exists in Vimium master so far, and its
`unmap` line does nothing until a release ships it.

To get a key back, open Vimium options > Custom key mappings, delete its `unmap` line and click
"Save changes".

Leave "New tab URL" on "Browser's default new tab page". With "Vimium blank new tab page", `t`
would open the Vomnibar again, since "Open the Vomnibar when the page loads" is on by default.

## Notes

- Arc never stored a new tab setting. Vimium 2.4.1+ reads that as "Browser's default new tab
  page" (`migratePre2_4_1` in `lib/settings.js`), so the backup sets it explicitly.
- Keep `settingsVersion` in the file. Without it Vimium treats the backup as pre-2.0, runs
  `JSON.parse` on every string value, and the restore fails on the CSS.
- Format source: `prepareBackupSettings()` and `onUploadBackupClicked()` in
  [pages/options.js](https://github.com/philc/vimium/blob/4046615ae4128d485fce3335fc1032e6f87c630a/pages/options.js#L318-L362),
  which hand the parsed file to `Settings.setSettings()` in
  [lib/settings.js](https://github.com/philc/vimium/blob/4046615ae4128d485fce3335fc1032e6f87c630a/lib/settings.js#L244-L258).
  Default key bindings: `defaultKeyMappings` in
  [background_scripts/commands.js](https://github.com/philc/vimium/blob/v2.4.2/background_scripts/commands.js#L409-L493)
  (v2.4.2, same file as in the AMO build).
