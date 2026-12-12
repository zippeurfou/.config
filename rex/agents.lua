-- Cmd+Up: jump to the agent waiting longest; waiting counts for the Cmd+O picker.
-- An agent waits when a pane running opencode holds an OSC 7501 record from it,
-- any id: blocked (a prompt, on opencode's own record) first, then done or error
-- (a finished turn, the rex-attention plugin's record), oldest record first;
-- working and idle never count. A done record outlives its program, so a pane
-- counts only while the program in front is named opencode. Never counted: the
-- scratch shell (history is off there, so you couldn't go back), and agents seen
-- through the jump, the one you pressed it in and the one it took you to, until
-- their record changes (what you have seen is the app's, and no API tells). Reads
-- go through session.attach and block.method, which leave the focus history
-- alone (Cmd+Left).
local util = require("util")
local history = require("history")
local M = {}

local TERMINAL = "com.superlogical.terminal"
local RANK = { blocked = 0, done = 1, error = 1 }

-- pane -> updated_at of its record when you saw it there (pressed Cmd+Up in it,
-- or the jump took you to it). Memory only.
local visited = {}

local function method(session_id, block_id, name)
  return rex.call("block.method", { session_id = session_id, block_id = block_id, method = name })
end

-- updated_at is RFC 3339 in the server's zone, fraction trimmed
-- (2026-12-11T23:49:28.3779-05:00). The offset's sign sorts below any digit, so
-- string order is time order, short of a DST change repeating an hour, or two
-- records in one second at offset Z. as_agent reads a missing one as "": oldest.
local function before(a, b)
  if RANK[a.state] ~= RANK[b.state] then return RANK[a.state] < RANK[b.state] end
  if a.updated_at ~= b.updated_at then return a.updated_at < b.updated_at end
  return a.block_id < b.block_id
end

-- Every pane in a session's tabs, as { window_id, block }. Attaching also lets
-- block.method reach them.
local function panes(session_id)
  local out = {}
  local att = rex.call("session.attach", { session_id = session_id })
  for _, w in ipairs((att and att.view and att.view.windows) or {}) do
    for _, l in ipairs(w.layers or {}) do
      for _, b in ipairs(l.blocks or {}) do out[#out + 1] = { window_id = w.window_id, block = b } end
    end
  end
  return out
end

-- The pane as a waiting agent, by its best ranked record, then its oldest; or nil.
local function as_agent(session_id, window_id, block_id)
  local best
  for _, r in ipairs((method(session_id, block_id, "program_status") or {}).records or {}) do
    if RANK[r.state] and r.effective_app == "opencode" then
      local a = { session_id = session_id, window_id = window_id, block_id = block_id, state = r.state, updated_at = r.updated_at or "" }
      if not best or before(a, best) then best = a end
    end
  end
  return best
end

local function runs_opencode(session_id, block_id)
  return ((method(session_id, block_id, "process") or {}).foreground or {}).name == "opencode"
end

local function scan(skip_block_id)
  local found = {}
  for _, s in ipairs((rex.call("session.list") or {}).sessions or {}) do
    for _, p in ipairs(panes(s.session_id)) do
      local b = p.block
      if b.creator_name == TERMINAL and b.label ~= util.SCRATCH_LABEL and b.block_id ~= skip_block_id then
        local a = as_agent(s.session_id, p.window_id, b.block_id)
        if a and visited[a.block_id] ~= a.updated_at and runs_opencode(s.session_id, a.block_id) then
          found[#found + 1] = a
        end
      end
    end
  end
  table.sort(found, before)
  return found
end

-- The agents waiting, in the order the jump visits them, as { session_id,
-- window_id, block_id, state, updated_at }. Leaves out the pane ctx names.
function M.waiting(ctx)
  return scan(ctx and ctx.block_id)
end

-- session_id -> how many agents wait there. A session with none is left out.
function M.waiting_counts()
  local counts = {}
  for _, a in ipairs(scan(nil)) do counts[a.session_id] = (counts[a.session_id] or 0) + 1 end
  return counts
end

local function jump(ctx)
  if util.here(ctx).scratch then util.message(util.MSG.agents_off_in_scratch) end
  -- You are looking at the pane you press in: an agent there is seen, so the next
  -- press won't send you back to it.
  local here = ctx.block_id and as_agent(ctx.session_id, nil, ctx.block_id)
  if here then visited[ctx.block_id] = here.updated_at end
  local target = M.waiting(ctx)[1]
  if not target then util.message(util.MSG.agents_none_waiting) end
  local out = history.move(ctx, target.session_id, target.window_id, target.block_id)
  visited[target.block_id] = target.updated_at
  return out
end

rex.action{ name = "jump_waiting", title = "Jump to Waiting Agent", run = jump }

return M
