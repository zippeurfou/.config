-- Cmd+Left/Right: browser-style back and forward through the tabs you visit,
-- across sessions. Where you were comes from Rex's focus history, which the
-- server keeps of your focus changes (tab switches, clicks, these actions),
-- skipping closed tabs and killed sessions; focus_history.reverse with
-- not_window_id steps back by tab. It has no forward, records the places it
-- lands on, and dedupes panes, not tabs. So a back press starts a walk from the
-- pane you press in, kept here: forward, and back over tabs the walk holds, move
-- within it; a step past its oldest tab asks the server from where the walk
-- stopped, skipping the scratch shell and tabs the walk holds, and undoing what
-- those skipped landings changed. Any other move ends the walk, dropping what was
-- ahead. Memory only: a reload drops the walk, not the server's history.
local util = require("util")
local M = {}

local MAX_LANDINGS = 64   -- server landings one press may skip

-- Tabs as { session_id, window_id }, oldest first; idx is the one you are on;
-- cursor is where the server's history stopped, for the next step back.
local walk = nil

local function same_tab(p, here) return p ~= nil and p.window_id == here.window_id end

local function in_walk(window_id)
  for _, p in ipairs(walk.places) do
    if p.window_id == window_id then return true end
  end
  return false
end

local function view(session_id)
  local out = rex.call("session.attach", { session_id = session_id })
  return out and out.view
end

local function focus_block(session_id, block_id)
  return rex.call("session.focus_block", { session_id = session_id, block_id = block_id })
end

-- Shows the tab, on the pane last used there. False when the tab is gone.
local function focus_tab(p)
  if not view(p.session_id) then return false end
  return rex.call("session.focus_window", { session_id = p.session_id, window_id = p.window_id }) ~= nil
end

local function arrive(p)
  util.queue_select(p.session_id, p.window_id)
  return { session_id = p.session_id, window_id = p.window_id }
end

-- What a landing can change, in every session: the tab it shows, the pane each
-- tab last used, and the hidden layers.
local function snapshot()
  local snap = {}
  for _, s in ipairs((rex.call("session.list") or {}).sessions or {}) do
    local v = view(s.session_id)
    if v then
      local st = { active = v.active_window_id, focused = {}, hidden = {} }
      for _, w in ipairs(v.windows or {}) do
        st.focused[w.window_id] = w.focused_block_id
        for _, l in ipairs(w.layers or {}) do
          if l.state == "minimized" then
            for _, b in ipairs(l.blocks or {}) do st.hidden[b.block_id] = l.layer_id end
          end
        end
      end
      snap[s.session_id] = st
    end
  end
  return snap
end

-- Undoes a landing the walk skips: hides the layer it showed, and gives its tab
-- and its session back the pane and the tab they had.
local function undo(r, snap)
  local st = snap and snap[r.session_id]
  if not st then return end
  if st.hidden[r.block_id] then
    rex.call("session.set_layer_state", { session_id = r.session_id, layer_id = st.hidden[r.block_id], state = "minimized" })
  end
  local pane = st.focused[r.window_id]
  if pane and pane ~= r.block_id then focus_block(r.session_id, pane) end
  if st.active and st.active ~= r.window_id then
    rex.call("session.focus_window", { session_id = r.session_id, window_id = st.active })
  end
end

-- One step back past the walk's oldest tab, which you are on, from where the
-- server's history stopped. The server moves focus as it goes. Returns the new
-- place, or nil when none is left.
local function step_past_oldest()
  local here, snap, skipped = walk.places[1], nil, false
  for _ = 1, MAX_LANDINGS do
    -- A first step lands on the newest place, a tab just as you left it, which
    -- changes nothing; later ones may land on what the walk can't keep, so note
    -- what they could change.
    if walk.cursor and not snap then snap = snapshot() end
    local r = rex.call("focus_history.reverse", { not_window_id = here.window_id, cursor = walk.cursor })
    if not (r and r.reversed) then break end
    walk.cursor = r.cursor
    if not in_walk(r.window_id) and not util.is_scratch(r.session_id, r.block_id) then
      local p = { session_id = r.session_id, window_id = r.window_id }
      table.insert(walk.places, 1, p)
      return p
    end
    undo(r, snap)
    skipped = true
  end
  -- The undos are now the newest places the server has; you are still here.
  if skipped then focus_tab(here) end
  return nil
end

local function back(ctx)
  local here = util.here(ctx)
  if here.scratch then util.message(util.MSG.history_off_in_scratch) end
  if not (walk and same_tab(walk.places[walk.idx], here)) then
    -- A new walk. The pane you press in goes on top of the server's history
    -- first, in case you came here some way it didn't see.
    focus_block(here.session_id, here.block_id)
    walk = { places = { { session_id = here.session_id, window_id = here.window_id } }, idx = 1 }
  end
  while walk.idx > 1 do
    walk.idx = walk.idx - 1
    local p = walk.places[walk.idx]
    if focus_tab(p) then return arrive(p) end
    table.remove(walk.places, walk.idx)   -- closed since: forget it
  end
  local p = step_past_oldest()
  if not p then util.message(util.MSG.history_no_older) end
  return arrive(p)
end

local function forward(ctx)
  local here = util.here(ctx)
  if here.scratch then util.message(util.MSG.history_off_in_scratch) end
  if not (walk and same_tab(walk.places[walk.idx], here)) then
    walk = nil   -- you moved since: nothing is ahead
    util.message(util.MSG.history_no_newer)
  end
  while walk.idx < #walk.places do
    local p = walk.places[walk.idx + 1]
    if focus_tab(p) then
      walk.idx = walk.idx + 1
      return arrive(p)
    end
    table.remove(walk.places, walk.idx + 1)
  end
  util.message(util.MSG.history_no_newer)
end

-- Call before any move that isn't back or forward: puts where you are on top of
-- the server's history, so back returns here even if you came some way the
-- server didn't see. The next press, from wherever you went, ends the walk.
function M.record(ctx)
  local here = util.here(ctx)
  if here.scratch or not here.window_id then return end
  focus_block(here.session_id, here.block_id)
end

-- A move that back can undo: records, focuses the block (else the tab, else the
-- tab the session shows) on the server, and asks the app to show it. A move to
-- another tab ends the walk, so what was ahead stays dropped if you come back.
function M.move(ctx, session_id, window_id, block_id)
  M.record(ctx)
  local v = view(session_id)
  local out, err
  if block_id then
    out, err = focus_block(session_id, block_id)
    v = out and view(session_id)
    window_id = window_id or (v and v.active_window_id)
  else
    window_id = window_id or (v and v.active_window_id)
    out, err = rex.call("session.focus_window", { session_id = session_id, window_id = window_id })
  end
  if not out then error("history.move: " .. tostring(err), 0) end
  if walk and not same_tab(walk.places[walk.idx], { window_id = window_id }) then walk = nil end
  util.queue_select(session_id, window_id)
  return { session_id = session_id, window_id = window_id, block_id = block_id }
end

rex.action{ name = "history_back", title = "History Back", run = back }
rex.action{ name = "history_forward", title = "History Forward", run = forward }

return M
