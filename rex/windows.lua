-- Named tab, rename tab and session, split in the current dir, session here.
local M = {}

local function todo() error("not implemented yet", 0) end

rex.action{ name = "new_tab_named", title = "New Named Tab…", run = todo }
rex.action{ name = "rename_tab", title = "Rename This Tab…", run = todo }
rex.action{ name = "rename_session", title = "Rename This Session…", run = todo }
rex.action{ name = "split_here", title = "Split in Current Folder", run = todo }
rex.action{ name = "session_here", title = "Session from Current Folder", run = todo }

return M
