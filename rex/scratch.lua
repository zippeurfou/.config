-- Cmd+/: the persistent floating scratch shell, and its menu.
local M = {}

local function todo() error("not implemented yet", 0) end

rex.action{ name = "scratch_toggle", title = "Toggle Scratch Shell", run = todo }
rex.action{ name = "scratch_menu", title = "Scratch Shell Menu…", run = todo }

return M
