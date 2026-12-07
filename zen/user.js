// Zen prefs, symlinked into the Zen profile by ~/.config/setup.sh ("Setup Zen").
// zen-space-scope's installer manages the marked block below. Edit only outside it.
// zen-space-scope: begin
user_pref("xpinstall.signatures.required", false);
user_pref("extensions.experiments.enabled", true);
user_pref("extensions.autoDisableScopes", 14);
user_pref("extensions.startupScanScopes", 1);
user_pref("browser.urlbar.suggest.history", false);
user_pref("browser.urlbar.suggest.bookmark", false);
user_pref("browser.urlbar.suggest.openpage", false);
user_pref("browser.urlbar.suggest.remotetab", false);
user_pref("browser.urlbar.suggest.recentsearches", false);
user_pref("browser.urlbar.autoFill", false);
user_pref("browser.urlbar.maxHistoricalSearchSuggestions", 0);
user_pref("browser.newtabpage.activity-stream.feeds.system.topsites", false);
// zen-space-scope: end

// Split view: easier drag to split (Zen defaults: threshold 40, delay 500 ms).
// The middle 60% of a tab row splits instead of the middle 20%, after a 250 ms hold.
user_pref("zen.splitView.drag-over-split-threshold", 20);
user_pref("zen.splitView.drag-over-split-delayMC", 250);
// zen-share-picker: begin
user_pref("xpinstall.signatures.required", false);
user_pref("extensions.experiments.enabled", true);
user_pref("extensions.autoDisableScopes", 14);
user_pref("extensions.startupScanScopes", 1);
user_pref("media.getdisplaymedia.screencapturekit.picker.enabled", false);
// zen-share-picker: end
