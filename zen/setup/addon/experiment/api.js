/* Zen setup tool, parent-process side. Compares a plan with the live Zen state, lists the changes
 * the plan asks for and applies the ticked ones through Zen's own code paths. Additive: it only
 * removes what the plan lists for removal. No prefs, no file writes, no network.
 * Checked against Zen 1.24.2b (Firefox 160). The README gives file:line for every internal. */
/* globals ExtensionAPI, ChromeUtils, Services, AppConstants, Cu, Ci, IOUtils, PathUtils */
"use strict";

const TESTED_FIREFOX = "160";
// Same palette and icon the Arc importer uses for a new container (ZenMigrationUtils.sys.mjs).
const CONTAINER_COLORS = ["blue", "turquoise", "green", "yellow", "orange", "red", "pink", "purple"];
const MODULES = {
  ContextualIdentityService:
    "moz-src:///toolkit/components/contextualidentity/ContextualIdentityService.sys.mjs",
  CustomKeys: "moz-src:///browser/components/customkeys/CustomKeys.sys.mjs",
  SearchService: "moz-src:///toolkit/components/search/SearchService.sys.mjs",
  setTimeout: "resource://gre/modules/Timer.sys.mjs",
};

const log = msg => console.log(`[zen-setup] ${msg}`);
const logError = msg => console.error(`[zen-setup] ${msg}`);
const errText = e => String(e?.message ?? e);
// A change that cannot run yet for a reason the user can fix. The step goes on with its other
// changes. Any other error stops the step.
class Blocked extends Error {}

const lib = {};
function mod(name) {
  if (!lib[name]) {
    try {
      lib[name] = ChromeUtils.importESModule(MODULES[name])[name];
    } catch (e) {
      throw new Error(`cannot import ${name} from ${MODULES[name]}: ${errText(e)}`);
    }
    if (!lib[name]) throw new Error(`${MODULES[name]} has no export named ${name}`);
  }
  return lib[name];
}
// A step checks every internal it calls before it changes anything.
function need(obj, label, ...names) {
  const missing = names.filter(name => typeof obj?.[name] != "function");
  if (missing.length) {
    throw new Error(`missing Zen internal: ${missing.map(name => `${label}.${name}`).join(", ")}`);
  }
  return obj;
}
const sleep = ms => new Promise(resolve => mod("setTimeout")(resolve, ms));

// --- Lookups. The plan names spaces and containers; ids are resolved here, at run time. ---

const identities = () =>
  need(
    mod("ContextualIdentityService"),
    "ContextualIdentityService",
    "getPublicIdentities",
    "getPublicIdentityFromId",
    "getUserContextLabel"
  );
// Firefox's own containers (Personal, Work, Banking, Shopping) carry a translated label and no
// stored name. One a user created or renamed has a name (ContextualIdentityService create, update).
const isBuiltin = id => !identities().getPublicIdentityFromId(id)?.name;
function containerIds(name, builtinOnly = false) {
  const cis = identities();
  const ids = cis.getPublicIdentities().map(identity => identity.userContextId);
  return ids.filter(id => cis.getUserContextLabel(id) === name && (!builtinOnly || isBuiltin(id)));
}
// 0 for "no container", null when the named container does not exist (yet).
function containerId(name, builtinOnly = false) {
  if (!name) return 0;
  const ids = containerIds(name, builtinOnly);
  if (ids.length > 1) {
    throw new Error(`${ids.length} containers are named "${name}" (ids ${ids.join(", ")}); rename one`);
  }
  return ids[0] ?? null;
}
function existingContainerId(name) {
  const id = containerId(name);
  if (id === null) throw new Blocked(`container "${name}" does not exist yet; apply "Create container" first`);
  return id;
}
const containerText = name => (name ? `container "${name}"` : "no container");
const containerIdText = id => (id ? `container ${id} "${identities().getUserContextLabel(id)}"` : "no container");

function findSpace(ctx, name) {
  const found = ctx.spaces.getWorkspaces().filter(space => space.name === name);
  if (found.length > 1) throw new Error(`${found.length} spaces are named "${name}"; rename one`);
  return found[0] ?? null;
}
function existingSpace(ctx, name) {
  const space = findSpace(ctx, name);
  if (!space) throw new Blocked(`space "${name}" does not exist yet; apply "Create space" first`);
  return space;
}
// Pins and essentials only go into a space that really uses the container the plan gives it.
// Otherwise they would sit in a jar the space does not browse in.
function spaceOnPlan(ctx, plan) {
  const space = existingSpace(ctx, plan.name);
  const id = existingContainerId(plan.container);
  const actual = space.containerTabId || 0;
  if (actual !== id) {
    throw new Blocked(
      `space "${plan.name}" uses ${containerIdText(actual)}, not ${containerText(plan.container)}; its container step must run first`
    );
  }
  return { space, id };
}
function offPlanNote(ctx, plan, what) {
  try {
    spaceOnPlan(ctx, plan);
    return [];
  } catch (e) {
    if (!(e instanceof Blocked)) throw e;
    return [{ note: `Until then its ${what} are skipped: ${e.message}.` }];
  }
}

// The ext-*.js sandbox has no URL constructor (ExtensionCommon.sys.mjs _createExtGlobal).
const toURI = url => {
  try {
    return Services.io.newURI(url);
  } catch {
    return null;
  }
};
const spec = url => toURI(url)?.spec ?? url;
const hostOf = url => {
  try {
    return toURI(url).host.replace(/^www\./, "");
  } catch {
    return "";
  }
};
const hostMatches = (host, wanted) => host === wanted || host.endsWith(`.${wanted}`);

const isTab = (ctx, el) =>
  ctx.gBrowser.isTab(el) && !el.closing && !el.hasAttribute("zen-empty-tab") && !el.hasAttribute("zen-glance-tab");
// A pinned tab's home URL (what Zen resets it to), then where it is now. A lazy tab answers
// currentURI from its session data.
function tabUrls(tab) {
  const urls = [tab._zenPinnedInitialState?.entry?.url];
  try {
    urls.push(tab.linkedBrowser?.currentURI?.spec);
  } catch {}
  return urls.filter(url => url && url != "about:blank");
}
const tabText = tab => `"${tab.label}" ${tabUrls(tab)[0] ?? ""}`.trim();
function keyMaker() {
  const seen = new Map();
  return key => {
    const n = (seen.get(key) ?? 0) + 1;
    seen.set(key, n);
    return n > 1 ? `${key}#${n}` : key;
  };
}

// --- Tabs. Mirrors ZenMigrationUtils #createLazyTab: unloaded, titled, in the given container. ---

function discard(ctx, tab) {
  try {
    ctx.gBrowser.removeTab(tab, { skipSessionStore: true, closeWindowWithLastTab: false });
  } catch (e) {
    logError(`could not discard a half-made tab: ${errText(e)}`);
  }
}
function createLazyTab(ctx, item, id) {
  need(ctx.gBrowser, "gBrowser", "addTrustedTab", "pinTab", "removeTab");
  const scheme = toURI(item.url)?.scheme;
  if (scheme != "http" && scheme != "https") throw new Error(`not an http(s) URL: ${item.url}`);
  const tab = ctx.gBrowser.addTrustedTab(item.url, {
    // Always a number. With undefined, Zen substitutes the active space's container
    // (gZenWorkspaces.getContextIdIfNeeded), which could put a tab in the wrong space's jar.
    userContextId: id,
    createLazyBrowser: true,
    inBackground: true,
    skipAnimation: true,
    skipBackgroundNotify: true,
    noInitialLabel: true,
    lazyTabTitle: item.title || undefined,
    skipRoute: true,
  });
  if (!tab) throw new Error(`gBrowser.addTrustedTab made no tab for ${item.url}`);
  if (tab.userContextId !== id) {
    discard(ctx, tab);
    throw new Error(`the new tab landed in container ${tab.userContextId} instead of ${id}; removed it`);
  }
  // Zen may mark the tab to jump to its container's space on first load. It is placed by hand here.
  tab.removeAttribute("change-workspace");
  // Cloned into the window so the tab never holds an object owned by this add-on.
  tab._zenPinnedInitialState = Cu.cloneInto({ entry: { url: item.url, title: item.title || "" } }, ctx.win);
  return tab;
}

// --- Step: a space exists and uses its container ---

function spaceActions(ctx, plan) {
  const actions = [];
  const id = containerId(plan.container);
  const target = containerText(plan.container);
  if (id === null) {
    actions.push({
      key: `container:create:${plan.container}`,
      text: `Create container "${plan.container}"`,
      run() {
        const cis = need(identities(), "ContextualIdentityService", "create");
        if (containerId(plan.container) !== null) return "already there";
        const color = CONTAINER_COLORS[cis.getPublicIdentities().length % CONTAINER_COLORS.length];
        return `container ${cis.create(plan.container, "fingerprint", color).userContextId}`;
      },
    });
  }
  const space = findSpace(ctx, plan.name);
  if (!space) {
    actions.push({
      key: `space:create:${plan.name}`,
      text: `Create space "${plan.name}" with ${target}`,
      async run() {
        need(ctx.spaces, "gZenWorkspaces", "createAndSaveWorkspace", "workspaceElement", "propagateWorkspaces");
        const wanted = existingContainerId(plan.container);
        if (findSpace(ctx, plan.name)) return "already there";
        const data = await ctx.spaces.createAndSaveWorkspace(plan.name, undefined, /* dontChange */ true, wanted);
        if (!data) throw new Error("createAndSaveWorkspace returned nothing");
        if (!ctx.spaces.workspaceElement(data.uuid)) {
          await ctx.spaces.propagateWorkspaces(ctx.spaces.getWorkspaces());
        }
        return `space ${data.uuid}`;
      },
    });
  } else if ((space.containerTabId || 0) !== id) {
    actions.push({
      key: `space:container:${plan.name}`,
      text: `Space "${plan.name}": default container from ${containerIdText(space.containerTabId || 0)} to ${target}`,
      run() {
        // What the space menu's container picker does (gZenWorkspaces.contextChangeContainerTab).
        const live = existingSpace(ctx, plan.name);
        live.containerTabId = existingContainerId(plan.container);
        ctx.spaces.saveWorkspace(live);
      },
    });
  }
  return actions;
}

// --- Step: essentials ---

function essentialSections(ctx) {
  const sections = new Map();
  for (const el of ctx.win.document.querySelectorAll("#zen-essentials .zen-essentials-container")) {
    const tabs = [...el.children].filter(child => isTab(ctx, child));
    sections.set(parseInt(el.getAttribute("container"), 10) || 0, tabs);
  }
  return sections;
}
// Pairs each planned essential with the tab that already plays that role in its container, by URL
// first and by host second. Strays are the essentials the plan lists for removal: same container,
// and a pinned URL equal to the listed one, character for character. Where the tab is now does
// not count, and neither does a tab a planned entry claimed.
function essentialsModel(ctx) {
  if (!ctx.spaces.containerSpecificEssentials) {
    throw new Error("zen.workspaces.separate-essentials is off, so essentials are not per container");
  }
  const sections = essentialSections(ctx);
  const groups = new Map();
  const kept = new Set();
  for (const space of ctx.plan.spaces) {
    const name = space.container || "";
    if (!groups.has(name)) groups.set(name, { name, id: containerId(name), wanted: [] });
    const group = groups.get(name);
    for (const item of space.essentials ?? []) {
      if (group.wanted.some(w => spec(w.item.url) === spec(item.url))) continue;
      const free = (sections.get(group.id) ?? []).filter(tab => !kept.has(tab));
      const host = hostOf(item.url);
      const tab =
        free.find(t => tabUrls(t).some(url => spec(url) === spec(item.url))) ??
        free.find(t => tabUrls(t).some(url => hostMatches(hostOf(url), host))) ??
        null;
      if (tab) kept.add(tab);
      group.wanted.push({ item, tab, space });
    }
  }
  const listed = (ctx.plan.remove_essentials ?? []).map(row => ({
    id: containerId(row.container, !!row.builtin),
    url: row.url,
  }));
  const isStray = (id, tab) =>
    !kept.has(tab) && listed.some(row => row.id === id && row.url === tab._zenPinnedInitialState?.entry?.url);
  const strays = [...sections].flatMap(([id, tabs]) => tabs.filter(tab => isStray(id, tab)).map(tab => ({ id, tab })));
  return { sections, groups: [...groups.values()], strays };
}

function addEssential(ctx, space, item) {
  const pins = need(ctx.pins, "gZenPinnedTabManager", "addToEssentials", "canEssentialBeAdded");
  const { id } = spaceOnPlan(ctx, space);
  const group = essentialsModel(ctx).groups.find(g => g.name === (space.container || ""));
  if (group.wanted.find(w => w.item === item)?.tab) return "already there";
  const max = pins.maxEssentialTabs ?? 12;
  if ((essentialSections(ctx).get(id) ?? []).length >= max) {
    throw new Blocked(`${containerIdText(id)} already holds ${max} essentials (zen.tabs.essentials.max)`);
  }
  const tab = createLazyTab(ctx, item, id);
  try {
    // canEssentialBeAdded only accepts the active space's container. "replicating" is the flag
    // window sync uses to skip that gate; the tab is still filed under its own container.
    const direct = pins.canEssentialBeAdded(tab);
    const moved = direct ? pins.addToEssentials(tab) : pins.addToEssentials(tab, { replicating: true });
    if (!moved || !tab.hasAttribute("zen-essential") || tab.parentNode?.getAttribute("container") != String(id)) {
      throw new Error("addToEssentials did not file the tab under its container");
    }
    return direct ? "" : "its space is not the active one, added with replicating";
  } catch (e) {
    discard(ctx, tab);
    throw e;
  }
}

function orderEssentials(ctx, containerName) {
  need(ctx.gBrowser, "gBrowser", "moveTabBefore", "moveTabAfter");
  const group = essentialsModel(ctx).groups.find(g => g.name === containerName);
  const wanted = group.wanted.map(w => w.tab).filter(Boolean);
  let moved = 0;
  wanted.forEach((tab, i) => {
    const now = essentialSections(ctx).get(group.id) ?? [];
    if (now[i] === tab) return;
    if (i) ctx.gBrowser.moveTabAfter(tab, wanted[i - 1]);
    else ctx.gBrowser.moveTabBefore(tab, now[0]);
    moved++;
  });
  return moved ? `moved ${moved} tab(s)` : "already in order";
}

function essentialActions(ctx) {
  const { sections, groups, strays } = essentialsModel(ctx);
  const key = keyMaker();
  const actions = strays.map(({ id, tab }) => ({
    key: key(`essential:remove:${id}:${tab._zenPinnedInitialState.entry.url}`),
    danger: true,
    text: `Remove essential ${tabText(tab)} from ${containerIdText(id)} (closes the tab)`,
    run() {
      if (!tab.isConnected || tab.closing) return "already gone";
      need(ctx.gBrowser, "gBrowser", "removeTab").removeTab(tab, { closeWindowWithLastTab: false });
      if (tab.isConnected && !tab.closing) throw new Blocked("the tab refused to close");
      return "";
    },
  }));
  for (const group of groups) {
    const where = containerText(group.name);
    const tabs = sections.get(group.id) ?? [];
    let created = 0;
    let inOrder = true;
    const adding = new Set(group.wanted.filter(w => !w.tab).map(w => w.space));
    for (const space of adding) actions.push(...offPlanNote(ctx, space, "essentials"));
    group.wanted.forEach(({ item, tab, space }, i) => {
      inOrder &&= (tab ? tabs.indexOf(tab) : tabs.length + created++) === i;
      if (tab) {
        actions.push({ note: `Keeps ${tabText(tab)} as "${item.title}" in ${where}.` });
        return;
      }
      actions.push({
        key: `essential:add:${group.name}:${item.url}`,
        text: `Add essential "${item.title}" ${item.url} to ${where}`,
        run: () => addEssential(ctx, space, item),
      });
    });
    if (!inOrder) {
      const names = group.wanted.map(w => `"${w.item.title}"`).join(", ");
      actions.push({
        key: `essential:order:${group.name}`,
        text: `Put these essentials first in ${where}, in this order: ${names}`,
        run: () => orderEssentials(ctx, group.name),
      });
    }
  }
  return actions;
}

// --- Step: pinned tabs at the top level of a space ---

function pinActions(ctx, plan) {
  const space = findSpace(ctx, plan.name);
  const pinned = new Set();
  const container = space && ctx.spaces.workspaceElement(space.uuid)?.pinnedTabsContainer;
  for (const tab of container?.querySelectorAll(".tabbrowser-tab") ?? []) {
    if (isTab(ctx, tab)) tabUrls(tab).forEach(url => pinned.add(spec(url)));
  }
  const actions = [];
  for (const item of plan.pins ?? []) {
    if (pinned.has(spec(item.url))) continue;
    pinned.add(spec(item.url));
    if (!actions.length) actions.push(...offPlanNote(ctx, plan, "pins"));
    actions.push({
      key: `pin:${plan.name}:${item.url}`,
      text: `Pin "${item.title}" ${item.url} in space "${plan.name}" (${containerText(plan.container)})`,
      run() {
        need(ctx.spaces, "gZenWorkspaces", "moveTabToWorkspace", "workspaceElement");
        const { space: live, id } = spaceOnPlan(ctx, plan);
        const target = ctx.spaces.workspaceElement(live.uuid)?.pinnedTabsContainer;
        if (!target) throw new Error(`space "${plan.name}" has no pinned section in this window`);
        const tab = createLazyTab(ctx, item, id);
        try {
          // Same three calls as ZenMigrationUtils #pinTabInto.
          tab.setAttribute("zen-workspace-id", live.uuid);
          // Zen's mark for "in its space's own container". addTab only sets it when that space
          // is the active one; without it the tab shows a container stripe.
          tab.setAttribute("zenDefaultUserContextId", "true");
          ctx.gBrowser.pinTab(tab);
          ctx.spaces.moveTabToWorkspace(tab, live.uuid);
          if (!tab.pinned || !target.contains(tab)) throw new Error("the tab did not end up pinned in the space");
        } catch (e) {
          discard(ctx, tab);
          throw e;
        }
        return "";
      },
    });
  }
  return actions;
}

// --- Steps: keyboard shortcuts. Reset everything to Zen's defaults, then set the plan's own. ---

const MAC = AppConstants.platform == "macosx";
// Display order. On macOS "accel" is Cmd; elsewhere it is Ctrl.
const MODIFIER_NAMES = MAC
  ? { control: "Ctrl", alt: "Opt", shift: "Shift", accel: "Cmd" }
  : { accel: "Ctrl", alt: "Alt", shift: "Shift", meta: "Meta" };
// Never hand these to a browser command: lock screen, dictionary, full screen, emoji picker.
const MAC_RESERVED = ["Q", "D", "F", " ", "VK_SPACE"].map(key => `accel,control+${key}`);

function modifierList(text) {
  const names = (text || "").toLowerCase().split(/[\s,]+/).filter(Boolean);
  return [...new Set(names.map(name => (name == (MAC ? "meta" : "control") ? "accel" : name)))].sort();
}
// Canonical form of a binding, "" when it has no key. Same shape as about:keyboard stores.
function bindingId(binding) {
  const key = binding?.key || binding?.keycode;
  return key ? `${modifierList(binding.modifiers).join(",")}+${key.toUpperCase()}` : "";
}
const sameBinding = (a, b) => bindingId(a) === bindingId(b);
function keyText(binding) {
  if (!bindingId(binding)) return "no shortcut";
  const held = modifierList(binding.modifiers);
  const names = Object.keys(MODIFIER_NAMES).filter(name => held.includes(name)).map(name => MODIFIER_NAMES[name]);
  return [...names, binding.key ? binding.key.toUpperCase() : binding.keycode.replace(/^VK_/, "")].join("+");
}
const keyElement = (ctx, id) => {
  const el = ctx.win.document.getElementById(id);
  return el?.tagName == "key" ? el : null;
};
const elementBinding = el => ({
  modifiers: el.getAttribute("modifiers") ?? "",
  key: el.getAttribute("key") ?? "",
  keycode: el.getAttribute("keycode") ?? "",
});
// Only the fields that are set, the shape about:keyboard hands to CustomKeys. {} clears the key.
function wantedBinding(entry) {
  const binding = {};
  for (const field of ["modifiers", "key", "keycode"]) {
    if (!entry.clear && entry[field]) binding[field] = entry[field];
  }
  return binding;
}
const customKeys = () => need(mod("CustomKeys"), "CustomKeys", "getDefaultKey", "resetAll", "changeKey");

// Every customized shortcut: what <profile>/customKeys.json holds (read only), checked against
// CustomKeys' live state, because Firefox writes that file about 1.5 s after a change.
async function customizedKeys(ctx) {
  const keys = customKeys();
  let stored = {};
  try {
    stored = await IOUtils.readJSON(PathUtils.join(PathUtils.profileDir, "customKeys.json"));
  } catch (e) {
    if (e.name != "NotFoundError") throw new Error(`cannot read customKeys.json: ${errText(e)}`);
  }
  if (!stored || typeof stored != "object") stored = {};
  const ids = new Set(Object.keys(stored));
  for (const el of ctx.win.document.querySelectorAll("key[id]")) ids.add(el.id);
  const found = new Map();
  for (const id of ids) {
    const el = keyElement(ctx, id);
    // about:keyboard's own test for "customized" (CustomKeysParent.sys.mjs getKeyData).
    const original = el && keys.getDefaultKey(id);
    if (original) found.set(id, { now: elementBinding(el), original });
    else if (!el && id in stored) found.set(id, { now: stored[id], original: null });
  }
  return found;
}
// A reset is due when something is customized beyond the bindings the plan itself sets.
function resetDue(plan, found) {
  const planned = (id, now) => (plan.set ?? []).some(entry => entry.id === id && sameBinding(wantedBinding(entry), now));
  return !!plan.reset_all && [...found].some(([id, { now }]) => !planned(id, now));
}

async function resetShortcutActions(ctx) {
  const plan = ctx.plan.shortcuts ?? {};
  if (!plan.reset_all) return [];
  const keys = customKeys();
  const order = ctx.spaces.getWorkspaces().map((space, i) => `${i + 1} "${space.name}"`);
  const actions = [{ note: `The space-switch shortcuts follow the sidebar order: ${order.join(", ")}.` }];
  const found = await customizedKeys(ctx);
  if (!resetDue(plan, found)) return actions;
  actions.push({
    key: "shortcut:reset-all",
    danger: true,
    text: `Reset all keyboard shortcuts to Zen ${AppConstants.MOZ_APP_VERSION} defaults. Drops the ${found.size} custom binding(s) listed below`,
    async run() {
      // The "Reset all" button of about:keyboard (CustomKeysParent.sys.mjs CustomKeys:ResetAll).
      keys.resetAll();
      // An id without a key element here can only be checked in the file: wait for the rewrite.
      const stale = async () => [...(await customizedKeys(ctx)).values()].some(entry => !entry.original);
      for (let i = 0; i < 16 && (await stale()); i++) await sleep(250);
      return "";
    },
  });
  for (const [id, { now, original }] of found) {
    const back = !original
      ? "is dropped (this window has no such key)"
      : `goes back to ${bindingId(original) || !original.modifiers ? keyText(original) : "its built-in default"}`;
    const again = (plan.set ?? []).some(entry => entry.id === id) ? " The next step sets it again." : "";
    actions.push({ note: `${id}: ${keyText(now)} ${back}.${again}` });
  }
  return actions;
}

function bindingClash(ctx, id, wanted) {
  const want = bindingId(wanted);
  if (!want) return null;
  if (MAC && MAC_RESERVED.includes(want)) return `${keyText(wanted)} belongs to macOS`;
  for (const el of ctx.win.document.querySelectorAll("key")) {
    if (el.id !== id && bindingId(elementBinding(el)) === want) {
      return `${keyText(wanted)} is already used by ${el.id || el.getAttribute("command") || "another key"}`;
    }
  }
  return null;
}

async function setShortcutActions(ctx) {
  const plan = ctx.plan.shortcuts ?? {};
  if (!plan.set?.length) return [];
  const keys = customKeys();
  // A pending reset wipes these too, so every row is listed and runs again after it.
  const redo = resetDue(plan, await customizedKeys(ctx));
  const actions = [];
  for (const entry of plan.set) {
    const el = keyElement(ctx, entry.id);
    if (!el) {
      actions.push({ note: `${entry.id}: this window has no such key, skipped.` });
      continue;
    }
    const wanted = wantedBinding(entry);
    const same = sameBinding(elementBinding(el), wanted);
    if (same && !redo) continue;
    const name = entry.label ? `${entry.label} (${entry.id})` : entry.id;
    const clash = bindingClash(ctx, entry.id, wanted);
    actions.push({
      key: `shortcut:set:${entry.id}`,
      redo: same,
      text:
        (same
          ? `${name}: stays ${keyText(wanted)}, set again after the reset above`
          : `${name}: ${keyText(elementBinding(el))} becomes ${keyText(wanted)}`) + (clash ? `. Blocked: ${clash}` : ""),
      run() {
        const live = keyElement(ctx, entry.id);
        if (!live) throw new Blocked("this window has no such key");
        if (sameBinding(elementBinding(live), wanted)) return "already set";
        const taken = bindingClash(ctx, entry.id, wanted);
        if (taken) throw new Blocked(taken);
        // An empty object clears the key (CustomKeys.clearKey does the same).
        keys.changeKey(entry.id, wanted);
        if (!sameBinding(elementBinding(live), wanted)) throw new Error("the key did not take the new binding");
        return "";
      },
    });
  }
  return actions;
}

// --- Step: search engines ---

async function searchActions(ctx) {
  const engines = ctx.plan.search_engines ?? [];
  if (!engines.length) return [];
  const search = need(mod("SearchService"), "SearchService", "getEngineByAlias", "getEngineByName", "addUserEngine");
  const actions = [];
  for (const engine of engines) {
    if (await search.getEngineByAlias(engine.alias)) continue;
    const name = search.getEngineByName(engine.name) ? `${engine.name} (${engine.alias})` : engine.name;
    actions.push({
      key: `engine:${engine.alias}`,
      text: `Add search engine "${name}" with keyword ${engine.alias}: ${engine.url}`,
      async run() {
        if (await search.getEngineByAlias(engine.alias)) return "keyword already taken";
        if (search.getEngineByName(name)) throw new Blocked(`an engine named "${name}" already exists`);
        // Same call as the "Add search engine" dialog (addEngine.js). It takes {searchTerms} as is.
        await search.addUserEngine({ name, url: engine.url, alias: engine.alias });
        return "";
      },
    });
  }
  return actions;
}

// --- Step: delete containers. Built-in ones only, and never one that holds a tab worth keeping. ---

function containerTabs(id) {
  const found = [];
  for (const win of Services.wm.getEnumerator("navigator:browser")) {
    if (win.closed || !win.gBrowser) continue;
    // gBrowser.tabs only holds the active space in Zen; allStoredTabs holds every space.
    for (const tab of [...(win.gZenWorkspaces?.allStoredTabs ?? win.gBrowser.tabs)]) {
      if (!tab.isConnected || tab.closing || tab.hasAttribute("zen-empty-tab")) continue;
      if (tab.userContextId === id) found.push({ win, tab });
    }
  }
  return found;
}
async function closeContainerTabs(id) {
  const pending = new Set();
  const onDestroyed = subject => pending.delete(subject.QueryInterface(Ci.nsIRemoteTab).tabId);
  Services.obs.addObserver(onDestroyed, "ipc:browser-destroyed");
  let closed = 0;
  try {
    for (const { win, tab } of containerTabs(id)) {
      // Window sync may already have closed this window's copy of an earlier tab.
      if (!tab.isConnected || tab.closing) continue;
      let remoteId = null;
      try {
        remoteId = tab.linkedBrowser?.frameLoader?.remoteTab?.tabId ?? null;
      } catch {}
      if (remoteId !== null) pending.add(remoteId);
      win.gBrowser.removeTab(tab, { closeWindowWithLastTab: false });
      closed++;
    }
    // Like Firefox, let the content side go away before the container's data is cleared.
    for (let i = 0; i < 50 && pending.size; i++) await sleep(100);
  } finally {
    Services.obs.removeObserver(onDestroyed, "ipc:browser-destroyed");
  }
  return closed;
}
function spacesUsing(ctx, id) {
  return ctx.spaces.getWorkspaces().filter(space => (space.containerTabId || 0) === id).map(space => `"${space.name}"`);
}
// The pinned and essential tabs of a container, split into the essentials the plan lists for
// removal and everything else. Deleting the container is refused while "others" is not empty.
function pinnedIn(ctx, id) {
  let listed = new Set();
  try {
    listed = new Set(essentialsModel(ctx).strays.map(stray => stray.tab));
  } catch {}
  const pinned = containerTabs(id).map(entry => entry.tab).filter(tab => tab.pinned || tab.hasAttribute("zen-essential"));
  return { strays: pinned.filter(tab => listed.has(tab)), others: pinned.filter(tab => !listed.has(tab)) };
}
function deleteContainerActions(ctx) {
  const cis = need(identities(), "ContextualIdentityService", "closeContainerTabs", "remove");
  const actions = [];
  for (const name of ctx.plan.delete_containers ?? []) {
    const custom = containerIds(name).filter(id => !isBuiltin(id));
    if (custom.length) {
      actions.push({ note: `Container ${custom.join(", ")} "${name}" was created by a user and is never deleted.` });
    }
    const ids = containerIds(name, true);
    if (!ids.length) continue;
    if (ctx.plan.spaces.some(space => space.container === name)) {
      actions.push({ note: `Container "${name}" is kept: a space in the plan uses it.` });
      continue;
    }
    const [id] = ids;
    const total = containerTabs(id).length;
    const { strays, others } = pinnedIn(ctx, id);
    const users = spacesUsing(ctx, id);
    const waits = users.length ? ` Space ${users.join(", ")} uses it now, so its container step must run first.` : "";
    actions.push({
      key: `container:delete:${name}`,
      danger: true,
      text: `Delete built-in container ${id} "${name}": closes its ${total} tab(s) and clears its cookies and site data.${waits}`,
      details: [
        ...others.map(tab => `Pinned or essential, not listed for removal: ${tabText(tab)}`),
        ...strays.map(tab => `Essential listed for removal in the Essentials step: ${tabText(tab)}`),
      ],
      refused: others.length
        ? `it would close ${others.length} pinned or essential tab(s) the plan does not list for removal. Move or unpin them first`
        : null,
      async run() {
        // Looked up again, built-in only. Never 0: for Firefox that means "every container".
        const [live] = containerIds(name, true);
        if (!(live > 0) || !isBuiltin(live)) throw new Blocked(`no built-in container is labelled "${name}" any more`);
        const still = spacesUsing(ctx, live);
        if (still.length) throw new Blocked(`space ${still.join(", ")} still uses it; apply its container step first`);
        const keep = pinnedIn(ctx, live).others;
        if (keep.length) {
          throw new Blocked(`it would close pinned or essential tab(s) not listed for removal: ${keep.map(tabText).join("; ")}`);
        }
        const closed = await closeContainerTabs(live);
        // Firefox's own pass (containers.mjs removeContainer), for windows without Zen spaces.
        await cis.closeContainerTabs(live);
        const left = containerTabs(live).length;
        if (left) throw new Blocked(`${left} tab(s) did not close; the container is kept`);
        if (!cis.remove(live)) throw new Error("ContextualIdentityService.remove returned false");
        return `closed ${closed} tab(s)`;
      },
    });
  }
  return actions;
}

// --- Runner ---

function steps(plan) {
  const list = [
    ...plan.spaces.map(space => ({
      title: `Space "${space.name}" uses ${containerText(space.container)}`,
      list: ctx => spaceActions(ctx, space),
    })),
    { title: "Essentials", list: essentialActions },
    { title: "Pinned tabs", list: ctx => plan.spaces.flatMap(space => pinActions(ctx, space)) },
    // Two parts of one step: numbered 5a and 5b when the plan has two spaces.
    {
      title: `Reset all keyboard shortcuts to Zen ${AppConstants.MOZ_APP_VERSION} defaults`,
      list: resetShortcutActions,
      part: "a",
    },
    { title: plan.shortcuts?.set_title || "Custom keyboard shortcuts", list: setShortcutActions, part: "b" },
    { title: "Search engines", list: searchActions },
    { title: "Delete unused containers", list: deleteContainerActions },
  ];
  let n = 0;
  return list.map(step => ({ ...step, n: `${step.part == "b" ? n : ++n}${step.part ?? ""}` }));
}

function parsePlan(json) {
  const plan = JSON.parse(json);
  if (plan?.schema_version !== 1) throw new Error("plan.json: schema_version must be 1");
  const named = Array.isArray(plan.spaces) && plan.spaces.every(space => typeof space?.name == "string" && space.name);
  if (!named) throw new Error("plan.json: spaces must be a list of named spaces");
  for (const [old, now] of [["remove_essentials_hosts", "remove_essentials"], ["reset_shortcuts", "shortcuts"]]) {
    if (old in plan) throw new Error(`plan.json: ${old} is no longer read, use ${now}`);
  }
  return plan;
}

async function getContext(plan) {
  const win = Services.wm.getMostRecentWindow("navigator:browser");
  const spaces = win?.gZenWorkspaces;
  if (!spaces || !win.gBrowser || !win.gZenPinnedTabManager) {
    throw new Error("the most recent browser window has no gZenWorkspaces, gBrowser or gZenPinnedTabManager");
  }
  need(spaces, "gZenWorkspaces", "getWorkspaces", "saveWorkspace", "workspaceElement");
  need(win.gBrowser, "gBrowser", "isTab");
  await spaces.promiseInitialized;
  if (spaces.privateWindowOrDisabled) {
    throw new Error("the most recent window is private or has no spaces; open the popup from a normal Zen window");
  }
  return { win, spaces, gBrowser: win.gBrowser, pins: win.gZenPinnedTabManager, plan };
}

function describe(ctx) {
  const version = Services.appinfo.platformVersion;
  const spaces = ctx.spaces.getWorkspaces().map(space => `"${space.name}" (${containerIdText(space.containerTabId || 0)})`);
  const lines = [
    `Zen ${AppConstants.MOZ_APP_VERSION} (Firefox ${version}). Spaces in this window: ${spaces.join(", ")}.`,
  ];
  if (!version.startsWith(`${TESTED_FIREFOX}.`)) {
    lines.push(`Warning: only checked against Firefox ${TESTED_FIREFOX}. Read the preview with care.`);
  }
  const windows = [...Services.wm.getEnumerator("navigator:browser")].length;
  if (windows > 1) {
    const sync = Services.prefs.getBoolPref("zen.window-sync.enabled", true);
    lines.push(
      `${windows} browser windows are open. Changes go to the most recent one` +
        (sync ? "; window sync mirrors them to the others." : " only: zen.window-sync.enabled is off.")
    );
  }
  return lines;
}

// The space-switch shortcuts open the Nth space of the sidebar, so the plan's order should be it.
function orderWarning(ctx) {
  const names = ctx.spaces.getWorkspaces().map(space => space.name);
  const planned = ctx.plan.spaces.map(space => space.name);
  if (planned.every((name, i) => names[i] === name)) return [];
  const list = array => array.map((name, i) => `${i + 1} "${name}"`).join(", ");
  return [
    `Sidebar order is ${list(names)}, the plan expects ${list(planned)}. The space-switch shortcuts ` +
      "(Ctrl+1, Ctrl+2, ...) follow the sidebar: drag the spaces into the plan's order.",
  ];
}

async function inspect(plan) {
  const ctx = await getContext(plan);
  const out = [];
  for (const step of steps(plan)) {
    const entry = { n: step.n, title: step.title, items: [], notes: [], error: null };
    try {
      for (const action of await step.list(ctx)) {
        if (action.note) entry.notes.push(action.note);
        else {
          const { key, text, danger = false, details = [], refused = null } = action;
          entry.items.push({ key, text, danger, details, refused });
        }
      }
    } catch (e) {
      entry.error = errText(e);
      logError(`step ${entry.n} (${step.title}) cannot be previewed: ${entry.error}`);
    }
    out.push(entry);
  }
  return { env: describe(ctx), steps: out };
}

let lastRun = null;
let busy = false;
async function apply(plan, keys) {
  if (busy) throw new Error("a run is already in progress");
  busy = true;
  try {
    const ctx = await getContext(plan);
    const ticked = new Set(keys);
    const results = [];
    log(`apply: ${ticked.size} change(s) ticked. ${describe(ctx).join(" ")}`);
    for (const step of steps(plan)) {
      const tag = `step ${step.n} (${step.title})`;
      const result = { n: step.n, title: step.title, done: [], blocked: [], refused: [], failed: null, notRun: 0, unticked: 0, pending: [] };
      try {
        const actions = (await step.list(ctx)).filter(action => action.key);
        // A refused change never runs, whatever the caller ticked.
        const chosen = actions.filter(action => ticked.has(action.key) && !action.refused);
        result.refused = actions.filter(action => action.refused).map(action => ({ text: action.text, error: action.refused }));
        result.refused.forEach(entry => logError(`${tag}: REFUSED ${entry.text}: ${entry.error}`));
        result.unticked = actions.length - chosen.length - result.refused.length;
        for (const [j, action] of chosen.entries()) {
          try {
            (action.details ?? []).forEach(line => log(`${tag}:   ${line}`));
            const detail = await action.run();
            log(`${tag}: ${action.text}${detail ? ` [${detail}]` : ""}`);
            result.done.push(action.text);
          } catch (e) {
            if (e instanceof Blocked) {
              result.blocked.push({ key: action.key, text: action.text, error: errText(e) });
              logError(`${tag}: SKIPPED ${action.text}: ${errText(e)}`);
              continue;
            }
            // Stop this step at the first failure; later steps still run.
            result.failed = { text: action.text, error: errText(e) };
            result.notRun = chosen.length - j - 1;
            logError(`${tag}: FAILED ${action.text}: ${result.failed.error}. ${result.notRun} change(s) of this step not run.`);
            break;
          }
        }
        if (chosen.length && !result.failed) {
          const skipped = new Set(result.blocked.map(entry => entry.key));
          // "redo" rows are already in place; they are listed for the sake of a pending reset.
          const after = (await step.list(ctx)).filter(
            action => ticked.has(action.key) && !skipped.has(action.key) && !action.redo && !action.refused
          );
          result.pending = after.map(action => action.text);
          result.pending.forEach(text => logError(`${tag}: still pending after apply: ${text}`));
        }
      } catch (e) {
        result.failed = { text: "could not list this step's changes", error: errText(e) };
        logError(`${tag}: FAILED, ${result.failed.error}`);
      }
      result.status = result.failed
        ? "failed"
        : result.pending.length || result.blocked.length || result.refused.length
          ? "incomplete"
          : result.done.length
            ? "done"
            : result.unticked
              ? "unticked"
              : "nothing to do";
      log(`${tag}: ${result.status}, ${result.done.length} applied, ${result.unticked} left unticked`);
      results.push(result);
    }
    const warnings = orderWarning(ctx);
    warnings.forEach(logError);
    lastRun = { at: new Date().toISOString(), results, warnings };
    return lastRun;
  } finally {
    busy = false;
  }
}

this.zenSetup = class extends ExtensionAPI {
  getAPI() {
    const guard = fn => async (...args) => {
      try {
        return await fn(...args);
      } catch (e) {
        logError(errText(e));
        return { error: errText(e) };
      }
    };
    return {
      zenSetup: {
        inspect: guard(json => inspect(parsePlan(json))),
        apply: guard((json, keys) => apply(parsePlan(json), keys)),
        lastRun: async () => lastRun,
      },
    };
  }
};
