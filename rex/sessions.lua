-- Cmd+O: tmux-sessionx. Every session, yours too, the one you were in before
-- first and chosen, so Enter goes straight back; each with its tab count, and
-- "● N" when agents wait there. Text that matches no session opens one by that
-- name in your home. The last two entries kill and rename a session. Kill's list
-- starts with Cancel, so Enter there kills nothing; a session picked there goes
-- without asking, as in sessionx. Reads go through session.list and
-- session.attach, which leave the focus history alone (Cmd+Left).
local util = require("util")
local windows = require("windows")
local history = require("history")
local agents = require("agents")
local M = {}

local KILL, RENAME, CANCEL = "kill", "rename", "cancel"

local function list()
  local out, err = rex.call("session.list")
  if not out then error("sessions: " .. tostring(err), 0) end
  return out.sessions or {}
end

-- The session REF names: its id, else its exact label.
local function find(ref)
  local sessions = list()
  for _, s in ipairs(sessions) do
    if s.session_id == ref then return s.session_id end
  end
  for _, s in ipairs(sessions) do
    if s.label == ref then return s.session_id end
  end
  error("sessions: no session " .. tostring(ref), 0)
end

local function previous(ctx, sessions)
  local alive = {}
  for _, s in ipairs(sessions) do alive[s.session_id] = true end
  return util.previous_session(ctx.session_id, alive)
end

local function tab_count(session_id)
  local out = rex.call("session.attach", { session_id = session_id })
  return #((out and out.view and out.view.windows) or {})
end

-- The sessions as picker items, the previous one first: the row Enter takes. It is
-- also marked selected, which Rex documents for multiple picks only.
local function session_items(ctx)
  util.remember_session(ctx.session_id)
  local sessions = list()
  local prev = previous(ctx, sessions)
  local waiting = agents.waiting_counts()
  local items = {}
  for _, s in ipairs(sessions) do
    local n = tab_count(s.session_id)
    local subtitle = n == 1 and "1 tab" or n .. " tabs"
    if waiting[s.session_id] then subtitle = subtitle .. "  ● " .. waiting[s.session_id] end
    local item = { id = s.session_id, title = s.label, subtitle = subtitle, icon = "terminal" }
    if s.session_id == prev then
      item.selected = true
      table.insert(items, 1, item)
    else
      items[#items + 1] = item
    end
  end
  return items
end

function M.items(ctx)
  local items = session_items(ctx)
  items[#items + 1] = { id = KILL, title = "Kill session…" }
  items[#items + 1] = { id = RENAME, title = "Rename session…" }
  return items
end

-- Kill's list: Cancel first and chosen, so a reflexive Enter kills nothing; then
-- the sessions, none chosen.
local function kill_items(ctx)
  local items = { { id = CANCEL, title = "Cancel", selected = true } }
  for _, item in ipairs(session_items(ctx)) do
    item.selected = nil
    items[#items + 1] = item
  end
  return items
end

-- The session named NAME, else a new one in your home (sessionx's zoxide lookup
-- finds nothing); a blank name opens nothing.
local function create(ctx, name)
  name = name and name:match("^%s*(.-)%s*$")
  if not name or name == "" then return nil end
  return history.move(ctx, windows.create_session(name, os.getenv("HOME")))
end

-- Killing yours takes you to the one you were in before, else the first other.
local function kill(ctx, session_id)
  local target
  if session_id == ctx.session_id then
    local sessions = list()
    target = previous(ctx, sessions)
    for _, s in ipairs(sessions) do
      if not target and s.session_id ~= session_id then target = s.session_id end
    end
  end
  rex.call("session.attach", { session_id = session_id })
  local out, err = rex.call("session.destroy", { session_id = session_id })
  if not out then error("sessions: " .. tostring(err), 0) end
  if not target then return { killed = session_id } end
  local moved = history.move(ctx, target)
  moved.killed = session_id
  return moved
end

-- NAME trimmed, as the server stores labels. Blank, or no answer, renames nothing:
-- an empty label would bring back the one the server picked.
local function rename(session_id, name)
  name = name and name:match("^%s*(.-)%s*$")
  if not name or name == "" then return nil end
  rex.call("session.attach", { session_id = session_id })
  local out, err = rex.call("session.set_label", { session_id = session_id, label = name })
  if not out then error("sessions: " .. tostring(err), 0) end
  return { session_id = session_id, label = name }
end

-- Args skip the pickers (scripts): session= switches, create= opens, kill= kills,
-- rename= renames to name= (else asks). Sessions by id or exact label.
rex.action{
  name = "sessions",
  title = "Switch Session…",
  args = { session = "string?", create = "string?", kill = "string?", rename = "string?", name = "string?" },
  run = function(ctx, args)
    if args.session then return history.move(ctx, find(args.session)) end
    if args.create then return create(ctx, args.create) end
    if args.kill then return kill(ctx, find(args.kill)) end
    if args.rename then
      local session_id = find(args.rename)
      return rename(session_id, args.name or rex.ui.input{ title = "Rename session: " })
    end
    local choice = rex.ui.pick{ title = "Sessions", items = M.items(ctx), allow_other = true }
    if choice == nil then return end   -- Esc, or no app to ask
    if type(choice) == "table" then return create(ctx, choice.text) end
    if choice == KILL or choice == RENAME then
      local session_id = rex.ui.pick{ title = choice == KILL and "Kill session" or "Rename session",
        items = choice == KILL and kill_items(ctx) or session_items(ctx) }
      if session_id == nil or session_id == CANCEL then return end
      if choice == KILL then return kill(ctx, session_id) end
      return rename(session_id, rex.ui.input{ title = "Rename session: " })
    end
    return history.move(ctx, choice)
  end,
}

return M
