-- C-b ? cheatsheet, generated from keys.BINDINGS. C-b r is Rex's own Reload Config.
local keys = require("keys")
local M = {}

local HEADER = "  rex: prefix (C-b) and Cmd keys"

-- tmux's cheatsheet look: the header in bold magenta, then per binding its C-b chord
-- and its Cmd/Ctrl key in bold cyan, padded to 16 columns, then its note.
function M.render(bindings)
  local out = { "\27[1;35m" .. HEADER .. "\27[0m", "" }
  for _, b in ipairs(bindings) do
    out[#out + 1] = string.format("  \27[1;36m%-16s\27[0m \27[1;36m%-16s\27[0m %s",
      b.prefix and keys.prefix_label(b.prefix) or "", b.key and keys.key_label(b.key) or "", b.note)
  end
  return table.concat(out, "\n") .. "\n"
end

-- With the server's own files when it has a runtime dir of its own, so servers that
-- share a temp dir never page each other's copy. Else in the temp dir.
local function sheet_path()
  local dir = os.getenv("REX_RUNTIME_DIR") or os.getenv("TMPDIR") or "/tmp"
  return (dir:gsub("/+$", "")) .. "/rex-cheatsheet.txt"
end

rex.action{
  name = "cheatsheet",
  title = "Key Cheatsheet",
  run = function()
    local path = sheet_path()
    local f = assert(io.open(path, "w"))
    f:write(M.render(keys.BINDINGS))
    f:close()
    -- Like tmux's display-popup -E: 80% x 80% centered, gone when less quits.
    -- -Q: less never rings the bell, not even past (END).
    local out, err = rex.session.new_layer{
      bounds = { 0.1, 0.1, 0.8, 0.8 },
      focus = true,
      layout = rex.layout.block{
        flavor = "com.superlogical.terminal.shell",
        options = { shell = "none", login = false, command = { "less", "-RQ", path } },
      },
    }
    if not out then error("cheatsheet: " .. tostring(err), 0) end
    return { layer_id = out.layer_id, block_id = out.block_ids[1], file = path }
  end,
}

return M
