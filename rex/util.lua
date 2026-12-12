-- Helpers for every module: session names, aliases, messages, where-am-I.
-- No Rex calls at load time: rex do scripts (tests) load this file too.
local util = {}

util.SCRATCH_LABEL = "scratch"

util.MSG = {
  history_no_older = "history: no older place",
  history_no_newer = "history: no newer place",
  history_off_in_scratch = "history: off in scratch",
  agents_none_waiting = "agents: none waiting",
  agents_off_in_scratch = "agents: off in scratch",
}

local function trim(s) return (s:match("^%s*(.-)%s*$")) end

-- tmux forbade . and : in session names; keep the names it made. Trimmed first,
-- as the server stores labels, so a blank name becomes session.
function util.sanitize_session_name(name)
  local s = trim(name or ""):gsub("^%.+", ""):gsub("[.:]", "_")
  if s == "" then return "session" end
  return s
end

function util.basename(path)
  local p = (path or ""):gsub("/+$", "")
  if p == "" and (path or ""):sub(1, 1) == "/" then return "/" end
  return (p:match("[^/]*$"))
end

-- The sessionizer alias file, read the way sessionizer.sh's awk -F= reads it:
-- <exact folder name>=<name>, # lines skipped, the first match wins (even an empty
-- one), the name ends at a second =. Returns folder -> name; {} without a file.
function util.read_aliases(path)
  local aliases = {}
  local f = path and io.open(path, "r")
  if not f then return aliases end
  for line in f:lines() do
    if not line:match("^%s*#") then
      local key = line:match("^[^=]*")
      if key ~= "" and aliases[key] == nil then
        aliases[key] = line:match("^[^=]*=([^=]*)") or ""
      end
    end
  end
  f:close()
  return aliases
end

-- A folder's session name: its alias, else its name (a blank alias too), then
-- sanitized.
function util.session_name_for(dir, aliases)
  local base = util.basename(dir)
  local name = aliases and aliases[base]
  name = name and trim(name)
  if name == nil or name == "" then name = base end
  return util.sanitize_session_name(name)
end

-- Sessions you were in, newest first. Memory only: a reload starts it over. The
-- server's focus history knows more, but its one reader, focus_history.reverse,
-- moves focus and records where it lands.
local recent = {}
local MAX_RECENT = 64

function util.remember_session(session_id)
  if not session_id then return end
  for i = #recent, 1, -1 do
    if recent[i] == session_id then table.remove(recent, i) end
  end
  table.insert(recent, 1, session_id)
  recent[MAX_RECENT + 1] = nil
end

-- The session you were in before CURRENT, of those ALIVE (a set of ids); nil
-- when none is remembered.
function util.previous_session(current, alive)
  for _, id in ipairs(recent) do
    if id ~= current and alive[id] then return id end
  end
  return nil
end

-- Shows text the way tmux's display-message did. Rex has no call for a passing
-- message, but an action that fails reports its error to whoever ran it: the app
-- shows it as a notice, without taking the keyboard the way a rex.ui prompt does.
-- So this ends the action with the text; level 0 keeps "util.lua:N:" out of it.
-- Call it last: nothing after it runs, and client actions queued before it are
-- dropped. Headless, rex do prints "Error: <text>" and exits 1.
function util.message(text)
  error(text, 0)
end

-- A block in one of the session's tabs (label, window_id), or nil. Read from the
-- view session.attach returns, which records nothing: session.view and
-- session.list_blocks count as a visit to the session in the server's focus
-- history, which Cmd+Left steps back through. Attaching also lets later calls
-- reach another session's blocks.
local function block_info(session_id, block_id)
  if not session_id or not block_id then return nil end
  local out = rex.call("session.attach", { session_id = session_id })
  for _, w in ipairs((out and out.view and out.view.windows) or {}) do
    for _, l in ipairs(w.layers or {}) do
      for _, b in ipairs(l.blocks or {}) do
        if b.block_id == block_id then return { label = b.label, window_id = w.window_id } end
      end
    end
  end
  return nil
end

function util.is_scratch(session_id, block_id)
  local b = block_info(session_id, block_id)
  return b ~= nil and b.label == util.SCRATCH_LABEL
end

-- Where an action was run: its session, tab (Rex window), pane, and whether that
-- pane is the scratch shell. Remembers the session as yours: every move by an
-- action asks this first.
function util.here(ctx)
  util.remember_session(ctx.session_id)
  local b = block_info(ctx.session_id, ctx.block_id)
  return {
    session_id = ctx.session_id,
    window_id = b and b.window_id,
    block_id = ctx.block_id,
    scratch = b ~= nil and b.label == util.SCRATCH_LABEL,
  }
end

-- The directory of the program in front in a pane, as tmux's pane_current_path
-- read it; nil when Rex can't tell.
function util.block_cwd(session_id, block_id)
  if not session_id or not block_id then return nil end
  rex.call("session.attach", { session_id = session_id })
  local p = rex.call("block.method", { session_id = session_id, block_id = block_id, method = "process" })
  local proc = p and (p.foreground or p.child)
  if proc and proc.cwd and proc.cwd ~= "" then return proc.cwd end
  return nil
end

-- Asks the app to show a session, and a tab in it, and remembers the session as
-- yours. False when there is no client to ask (a rex do script). An action run
-- with rex do queues fine: rex do then reports that nothing took the request.
function util.queue_select(session_id, window_id)
  util.remember_session(session_id)
  local ok, err = pcall(rex.client.queue, "session.select", { session_id = session_id, window_id = window_id })
  if ok then return true end
  if tostring(err):find("no client", 1, true) then return false end
  error(err, 0)
end

return util
