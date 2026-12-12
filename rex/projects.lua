-- Cmd+P: tmux's sessionizer.sh. Lists the folders one level down in each root, by
-- name, and takes you to the session for the one you pick: named after its alias,
-- else the folder; the session with exactly that name, else a new one in the
-- folder. Roots and the alias file come from the server's environment, as
-- sessionizer.sh read them from its own.
local util = require("util")
local windows = require("windows")
local history = require("history")
local M = {}

local FIND = "/usr/bin/find"

-- An environment variable; nil when unset or empty, as bash's ${VAR:-...} reads it.
local function env(name)
  local v = os.getenv(name)
  if v == "" then return nil end
  return v
end

local function home() return os.getenv("HOME") or "" end

-- Space-separated words, as read -a splits them.
local function words(s)
  local out = {}
  for w in s:gmatch("%S+") do out[#out + 1] = w end
  return out
end

-- sessionizer.sh's ROOTS and EXTRAS: SESSIONIZER_ROOTS replaces the one default
-- root, PROJECTS_DIR, else ~/Projects; SESSIONIZER_EXTRAS adds single folders.
function M.roots()
  local roots, extras = env("SESSIONIZER_ROOTS"), env("SESSIONIZER_EXTRAS")
  if roots then roots = words(roots) else roots = { env("PROJECTS_DIR") or home() .. "/Projects" } end
  return roots, extras and words(extras) or {}
end

-- The paths find prints, one per line; none when it can't run.
local function find(argv)
  local out, r = {}, rex.exec(argv)
  for line in ((r and r.stdout) or ""):gmatch("[^\n]+") do out[#out + 1] = line end
  return out
end

-- The folders to pick from, as { name, path }: each root's folders one level down,
-- hidden ones too, no symlinks (find -type d), then each extra that is a folder
-- (test -d, which follows a symlink). Each path once, in path order ignoring case:
-- sort -u in your locale did not set capitals apart either.
function M.candidates(roots, extras)
  local seen, out = {}, {}
  local function add(path)
    if seen[path] then return end
    seen[path] = true
    out[#out + 1] = { name = util.basename(path), path = path }
  end
  for _, root in ipairs(roots or {}) do
    for _, path in ipairs(find({ FIND, root, "-mindepth", "1", "-maxdepth", "1", "-type", "d" })) do add(path) end
  end
  for _, dir in ipairs(extras or {}) do
    for _, path in ipairs(find({ FIND, "-H", dir, "-maxdepth", "0", "-type", "d" })) do add(path) end
  end
  table.sort(out, function(a, b)
    local la, lb = a.path:lower(), b.path:lower()
    if la ~= lb then return la < lb end
    return a.path < b.path
  end)
  return out
end

-- A path under your home as ~/...
local function short(path)
  local h = home()
  if h ~= "" and path:sub(1, #h + 1) == h .. "/" then return "~" .. path:sub(#h + 1) end
  return path
end

-- Its session: the alias in TMUX_SESSIONIZER_ALIASES, else in
-- ~/.config/tmux/sessionizer.aliases, or the folder's name.
local function open(ctx, dir)
  local aliases = util.read_aliases(env("TMUX_SESSIONIZER_ALIASES") or home() .. "/.config/tmux/sessionizer.aliases")
  local session_id = windows.create_session(util.session_name_for(dir, aliases), dir)
  return history.move(ctx, session_id)
end

rex.action{
  name = "projects",
  title = "Open Project…",
  args = { dir = "string?" },
  run = function(ctx, args)
    local dir = args.dir
    if dir == nil or dir == "" then
      local items = {}
      for i, c in ipairs(M.candidates(M.roots())) do
        items[i] = { id = c.path, title = c.name, subtitle = short(c.path), icon = "folder" }
      end
      dir = rex.ui.pick{ title = "Open project", items = items }
      if dir == nil then return end   -- Esc, or no app to ask
    end
    return open(ctx, dir)
  end,
}

return M
