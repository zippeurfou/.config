-- Cmd+/: the persistent floating scratch shell, and its menu (C-b P). One per
-- session: the pane labeled scratch, alone in a floating layer. Closing it
-- minimizes the layer, so the same shell is there next time; a pane detached
-- from every tab would be invisible to util.here and util.is_scratch.
local util = require("util")
local M = {}

local SHELL = "com.superlogical.terminal.shell"
-- Bounds in percent of the tab, x y w h: floax's 80% x 80%, centered.
local DEFAULT = { 10, 10, 80, 80 }
local STEP = 5   -- size up and down move each edge this far
local MIN = 10   -- and leave it at least this wide and high
local SHELLS = { zsh = true, bash = true, fish = true, sh = true }   -- the only programs a cd is typed into

-- A call that must work: raises "<action>: <why>" when it doesn't.
local function must(action, method, args)
  local out, err = rex.call(method, args)
  if not out then error(action .. ": " .. tostring(err), 0) end
  return out
end

-- Read with session.attach, which records no visit in the focus history.
local function view(session_id)
  local out = rex.call("session.attach", { session_id = session_id })
  return out and out.view
end

-- The first pane MATCH(block, layer, tab) accepts, with its layer, tab and the
-- layer's bounds; nil when none does.
local function find(v, match)
  for _, w in ipairs((v and v.windows) or {}) do
    for _, l in ipairs(w.layers or {}) do
      for _, b in ipairs(l.blocks or {}) do
        if match(b, l, w) then
          return { block_id = b.block_id, layer_id = l.layer_id, window_id = w.window_id, bounds = l.bounds }
        end
      end
    end
  end
  return nil
end

local function is_scratch(b, l) return l.kind == "floating" and b.label == util.SCRATCH_LABEL end

local function fractions(p) return { p[1] / 100, p[2] / 100, p[3] / 100, p[4] / 100 } end

local function percents(bounds)
  local p = {}
  for i = 1, 4 do p[i] = math.floor(bounds[i] * 100 + 0.5) end
  return p
end

-- Moves the scratch to the tab WINDOW_ID: next to a pane of that tab's layout,
-- then out into a new floating layer with the bounds it had. Rex moves panes
-- between tabs, not layers; the pane, and so the shell, stays the same.
local function bring(s, v, session_id, window_id)
  local anchor = find(v, function(_, l, w) return w.window_id == window_id and l.kind == "tiled" end)
  must("scratch_toggle", "session.move_block",
    { session_id = session_id, block_id = s.block_id, anchor_block_id = anchor and anchor.block_id })
  s.layer_id = must("scratch_toggle", "session.float_block",
    { session_id = session_id, block_id = s.block_id, bounds = s.bounds }).layer_id
end

-- floax's cd: when the scratch's own shell sits at its prompt in another
-- directory than DIR, type a cd there; the leading space keeps it out of a
-- history that ignores such lines. A busy scratch gets nothing typed, nor one
-- where Ctrl+C sends no signal.
local function follow(session_id, block_id, dir)
  local function method(name, args)
    return rex.call("block.method", { session_id = session_id, block_id = block_id, method = name, args = args })
  end
  local p = method("process")
  local fg, child, up = p and p.foreground, p and p.child, p and p.ancestors
  -- In front is the login shell itself, login's own child, not a program it runs
  -- or one exec'd in its place.
  if not (dir and fg and SHELLS[fg.name] and child and child.name == "login" and up and #up == 1) then return end
  if fg.cwd == dir then return end
  local mode = method("input_mode")
  if not mode or mode.canonical then return end   -- no line editor reading: busy, say in read
  if not mode.signals then return end   -- stty -isig: Ctrl+C would reach zle as a key and drop nothing
  -- Ctrl+C first: a half-typed line must never run with the cd glued on. It drops
  -- the line in any zle mode (emacs, vi insert or command) and runs nothing.
  must("scratch_toggle", "block.method", { session_id = session_id, block_id = block_id, method = "write",
    args = { data = "\003 cd '" .. (dir:gsub("'", [['\'']])) .. "'\r" } })
end

-- Pressed inside the scratch: hides it. Anywhere else: shows it over your tab,
-- focused, made the first time in the pressing pane's directory.
local function toggle(ctx)
  local here = util.here(ctx)
  local v = view(ctx.session_id)
  if here.scratch then
    local s = find(v, function(b) return b.block_id == ctx.block_id end)
    must("scratch_toggle", "session.set_layer_state",
      { session_id = ctx.session_id, layer_id = s.layer_id, state = "minimized" })
    return { block_id = s.block_id, layer_id = s.layer_id }
  end
  local dir = util.block_cwd(ctx.session_id, ctx.block_id)
  local s = find(v, is_scratch)
  if not s then
    local out = must("scratch_toggle", "session.new_layer", {
      session_id = ctx.session_id,
      window_id = here.window_id,
      bounds = fractions(DEFAULT),
      focus = true,
      layout = rex.layout.block{ flavor = SHELL, label = util.SCRATCH_LABEL, options = { cwd = dir } },
    })
    return { block_id = out.block_ids[1], layer_id = out.layer_id }
  end
  if here.window_id and s.window_id ~= here.window_id then bring(s, v, ctx.session_id, here.window_id) end
  must("scratch_toggle", "session.set_layer_state",
    { session_id = ctx.session_id, layer_id = s.layer_id, state = "normal", focus = true })
  follow(ctx.session_id, s.block_id, dir)
  return { block_id = s.block_id, layer_id = s.layer_id }
end

-- Every edge D percent out (in when negative), inside the tab, and an axis
-- that would get smaller than MIN stays as it is.
local function grow(p, d)
  local out = {}
  for axis = 1, 2 do
    local lo, hi = math.max(p[axis] - d, 0), math.min(p[axis] + p[axis + 2] + d, 100)
    if hi - lo < MIN then lo, hi = p[axis], p[axis] + p[axis + 2] end
    out[axis], out[axis + 2] = lo, hi - lo
  end
  return out
end

local SIZES = {
  up = function(p) return grow(p, STEP) end,
  down = function(p) return grow(p, -STEP) end,
  full = function() return { 0, 0, 100, 100 } end,
  reset = function() return DEFAULT end,
}

local MENU = {
  { id = "up", title = "Size up" },
  { id = "down", title = "Size down" },
  { id = "full", title = "Full screen" },
  { id = "reset", title = "Reset size" },
}

-- Resizes the session's scratch, shown or hidden. The choice arg (scripts) skips
-- the picker; no scratch, or no answer, changes nothing.
local function menu(ctx, args)
  local s = find(view(ctx.session_id), is_scratch)
  if not s then return end
  local choice = args.choice or rex.ui.pick{ title = "Scratch", items = MENU }
  if choice == nil then return end
  local size = SIZES[choice]
  if not size then error("scratch_menu: choice must be up, down, full or reset", 0) end
  local bounds = fractions(size(percents(s.bounds)))
  must("scratch_menu", "session.resize_layer", { session_id = ctx.session_id, layer_id = s.layer_id, bounds = bounds })
  return { layer_id = s.layer_id, bounds = bounds }
end

rex.action{ name = "scratch_toggle", title = "Toggle Scratch Shell", run = toggle }
rex.action{ name = "scratch_menu", title = "Scratch Shell Menu…", args = { choice = "string?" }, run = menu }

return M
