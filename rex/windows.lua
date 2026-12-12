-- Named tab, rename tab and session, split in the current dir, session here.
local util = require("util")
local history = require("history")
local M = {}

local SHELL = "com.superlogical.terminal.shell"
-- split-window -h and -v, in new_split's terms.
local SPLIT = { right = "horizontal", down = "vertical" }

-- A pane running your shell in DIR, like tmux's -c (your home when nil).
local function shell_in(dir)
  return rex.layout.block{ flavor = SHELL, options = { cwd = dir } }
end

-- The name arg (scripts skip the prompt), else the answer to PROMPT, trimmed like
-- read -r. nil when blank or unanswered: the caller then changes nothing. Call it
-- straight from run: a prompt cannot wait anywhere else.
local function ask(args, prompt)
  local name = args.name
  if name == nil then name = rex.ui.input{ title = prompt } end
  name = name and name:match("^%s*(.-)%s*$")
  if name == "" then return nil end
  return name
end

-- The session labeled exactly NAME, whatever its directory (has-session -t=NAME),
-- else a new one in CWD with one tab labeled term. Returns its id. NAME is trimmed
-- first, as the server stores labels. Raises on an empty NAME or a failed call. A
-- new session is left unattached: attach before calling into it.
function M.create_session(name, cwd)
  name = tostring(name or ""):match("^%s*(.-)%s*$")
  if name == "" then error("create_session: empty name", 0) end
  local list, err = rex.call("session.list")
  if not list then error("create_session: " .. tostring(err), 0) end
  for _, s in ipairs(list.sessions or {}) do
    if s.label == name then return s.session_id end
  end
  local out
  out, err = rex.call("session.create", {
    label = name,
    initial_windows = { { window_label = "term", layout = shell_in(cwd) } },
  })
  if not out then error("create_session: " .. tostring(err), 0) end
  return out.session_id
end

rex.action{
  name = "new_tab_named",
  title = "New Named Tab…",
  args = { name = "string?" },
  run = function(ctx, args)
    local dir = util.block_cwd(ctx.session_id, ctx.block_id)
    local name = ask(args, "New window name: ")
    if not name then return end
    local out, err = rex.session.new_window{ window_label = name, layout = shell_in(dir) }
    if not out then error("new_tab_named: " .. tostring(err), 0) end
    -- The app shows the tab it picks, not the server's active one: history.move asks
    -- it to, after recording this pane so Cmd+Left comes back here.
    -- The app hears about the new tab a moment after new_window returns, and drops a
    -- request to show a tab it doesn't know yet. Give it that moment.
    rex.exec{ "/bin/sleep", "0.15" }
    return history.move(ctx, ctx.session_id, out.window_id, out.block_ids[1])
  end,
}

rex.action{
  name = "rename_tab",
  title = "Rename This Tab…",
  args = { name = "string?" },
  run = function(ctx, args)
    -- The tab the key was pressed in, taken before the prompt (rename-window.sh's stash).
    local window_id = util.here(ctx).window_id
    local name = ask(args, "Rename window: ")
    if not name then return end
    local out, err = rex.session.set_window_label{ window_id = window_id, label = name }
    if not out then error("rename_tab: " .. tostring(err), 0) end
    return { window_id = window_id, label = name }
  end,
}

rex.action{
  name = "rename_session",
  title = "Rename This Session…",
  args = { name = "string?" },
  run = function(ctx, args)
    local name = ask(args, "Rename session: ")
    if not name then return end
    local out, err = rex.session.set_label{ label = name }
    if not out then error("rename_session: " .. tostring(err), 0) end
    return { session_id = ctx.session_id, label = name }
  end,
}

rex.action{
  name = "split_here",
  title = "Split in Current Folder",
  args = { direction = "string" },
  run = function(ctx, args)
    local direction = SPLIT[args.direction]
    if not direction then error("split_here: direction must be right or down", 0) end
    -- As split-window does: after the pressing pane, in its dir, with focus.
    local out, err = rex.session.new_split{
      anchor_id = ctx.block_id,
      direction = direction,
      side = "after",
      focus = true,
      layout = shell_in(util.block_cwd(ctx.session_id, ctx.block_id)),
    }
    if not out then error("split_here: " .. tostring(err), 0) end
    return { block_id = out.block_ids[1] }
  end,
}

rex.action{
  name = "session_here",
  title = "Session from Current Folder",
  run = function(ctx)
    local dir = util.block_cwd(ctx.session_id, ctx.block_id)
    history.record(ctx)
    -- The folder's own name: unlike projects, session-here.sh never read the aliases.
    local session_id = M.create_session(util.session_name_for(dir), dir)
    util.queue_select(session_id)
    return { session_id = session_id }
  end,
}

return M
