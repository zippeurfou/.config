-- The binding table: Cmd layer, Ctrl+1..9, C-b prefix (feeds the cheatsheet).
-- Each entry binds `key` as is and `prefix` after C-b. Keys are written unshifted, as
-- rex.bind wants them: C-b $ is shift+4, C-b N is shift+n (Rex ignores case).
local M = {}

M.PREFIX = "ctrl+b"

M.BINDINGS = {
  { key = "cmd+t", prefix = "c", action = "new_tab_named", note = "New tab in the current dir, asks its name" },
  { key = "cmd+w", prefix = "q", action = "pane.close", note = "Close pane" },
  { key = "cmd+d", prefix = "v", action = "split_here", args = { direction = "right" }, note = "Split side by side, current dir" },
  { key = "shift+cmd+d", prefix = "s", action = "split_here", args = { direction = "down" }, note = "Split stacked, current dir" },
  { key = "ctrl+1", prefix = "1", action = "client.tab.goto", args = { index = 1 }, note = "Tab 1" },
  { key = "ctrl+2", prefix = "2", action = "client.tab.goto", args = { index = 2 }, note = "Tab 2" },
  { key = "ctrl+3", prefix = "3", action = "client.tab.goto", args = { index = 3 }, note = "Tab 3" },
  { key = "ctrl+4", prefix = "4", action = "client.tab.goto", args = { index = 4 }, note = "Tab 4" },
  { key = "ctrl+5", prefix = "5", action = "client.tab.goto", args = { index = 5 }, note = "Tab 5" },
  { key = "ctrl+6", prefix = "6", action = "client.tab.goto", args = { index = 6 }, note = "Tab 6" },
  { key = "ctrl+7", prefix = "7", action = "client.tab.goto", args = { index = 7 }, note = "Tab 7" },
  { key = "ctrl+8", prefix = "8", action = "client.tab.goto", args = { index = 8 }, note = "Tab 8" },
  { key = "ctrl+9", prefix = "9", action = "client.tab.goto", args = { index = 9 }, note = "Tab 9" },
  { key = "shift+cmd+[", prefix = "b", action = "client.tab.previous", note = "Previous tab" },
  { key = "shift+cmd+]", prefix = "n", action = "client.tab.next", note = "Next tab" },
  { key = "ctrl+shift+up", prefix = "shift+,", action = "client.tab.move.backward", note = "Move tab left" },
  { key = "ctrl+shift+down", prefix = "shift+.", action = "client.tab.move.forward", note = "Move tab right" }, -- gitleaks:allow (a key chord, not a secret)
  { key = "cmd+i", prefix = "k", action = "pane.focus", args = { direction = "up" }, note = "Focus pane up" },
  { key = "cmd+j", prefix = "h", action = "pane.focus", args = { direction = "left" }, note = "Focus pane left" },
  { key = "cmd+k", prefix = "j", action = "pane.focus", args = { direction = "down" }, note = "Focus pane down" },
  { key = "cmd+l", prefix = "l", action = "pane.focus", args = { direction = "right" }, note = "Focus pane right" },
  { key = "cmd+enter", prefix = "m", action = "pane.zoom", note = "Zoom pane (toggle)" },
  { key = "cmd+p", prefix = "f", action = "projects", note = "Projects picker" },
  { key = "cmd+o", prefix = "tab", action = "sessions", note = "Sessions picker" },
  { key = "cmd+/", prefix = "p", action = "scratch_toggle", note = "Scratch shell (toggle)" },
  { prefix = "shift+p", action = "scratch_menu", note = "Scratch menu: size, full screen, reset" },
  { key = "cmd+left", prefix = "left", action = "history_back", note = "History back" },
  { key = "cmd+right", prefix = "right", action = "history_forward", note = "History forward" },
  { key = "cmd+up", prefix = "up", action = "jump_waiting", note = "Jump to the agent waiting longest" },
  -- tmux repeated these (bind -r). Rex modes have no timeout, so one resize per C-b.
  { prefix = "shift+h", action = "pane.resize", args = { direction = "left", amount = 5 }, note = "Resize pane left by 5" },
  { prefix = "shift+j", action = "pane.resize", args = { direction = "down", amount = 5 }, note = "Resize pane down by 5" },
  { prefix = "shift+k", action = "pane.resize", args = { direction = "up", amount = 5 }, note = "Resize pane up by 5" },
  { prefix = "shift+l", action = "pane.resize", args = { direction = "right", amount = 5 }, note = "Resize pane right by 5" },
  { prefix = "o", action = "pane.close_others", note = "Close other panes" },
  { prefix = ",", action = "rename_tab", note = "Rename tab" },
  { prefix = "shift+4", action = "rename_session", note = "Rename session" },
  { prefix = "shift+7", action = "client.tab.close", note = "Close tab" },
  { prefix = "shift+9", action = "session.previous", note = "Previous session" },
  { prefix = "shift+0", action = "session.next", note = "Next session" },
  { prefix = "shift+n", action = "session_here", note = "New session named after the current folder" },
  { prefix = "shift+8", action = "pane.new_floating", note = "Floating pane" },
  { prefix = "[", action = "pane.copy_mode.enter", note = "Copy mode (vi keys)" },
  { prefix = "shift+/", action = "cheatsheet", note = "This cheatsheet" },
  { prefix = "r", action = "client.config.reload", note = "Reload config" },
  { prefix = "ctrl+b", action = "pane.send_key", args = { key = "ctrl+b" }, note = "Send C-b to the program (remote tmux)" },
}

-- Labels, the way the README writes chords: Cmd+Shift+D, Cmd+Return, C-b $, C-b Tab.
local NAMES = { enter = "Return", tab = "Tab", left = "Left", right = "Right", up = "Up", down = "Down" }
-- US layout: what shift types on each key.
local SHIFTED = {
  ["1"] = "!", ["2"] = "@", ["3"] = "#", ["4"] = "$", ["5"] = "%", ["6"] = "^", ["7"] = "&",
  ["8"] = "*", ["9"] = "(", ["0"] = ")", ["-"] = "_", ["="] = "+", ["["] = "{", ["]"] = "}",
  ["\\"] = "|", [";"] = ":", ["'"] = '"', [","] = "<", ["."] = ">", ["/"] = "?", ["`"] = "~",
}

-- "shift+cmd+d" -> { shift = true, cmd = true }, "d"
local function parse(key)
  local mods, last = {}, nil
  for part in key:gmatch("[^+]+") do
    if last then mods[last] = true end
    last = part
  end
  return mods, last
end

-- A direct key: "shift+cmd+d" -> "Cmd+Shift+D".
function M.key_label(key)
  local mods, k = parse(key)
  local out = {}
  for _, m in ipairs({ { "ctrl", "Ctrl" }, { "alt", "Opt" }, { "cmd", "Cmd" }, { "shift", "Shift" } }) do
    if mods[m[1]] then out[#out + 1] = m[2] end
  end
  out[#out + 1] = NAMES[k] or (k:gsub("^%l", string.upper))
  return table.concat(out, "+")
end

-- A key after C-b, tmux style: "shift+4" -> "C-b $", "ctrl+b" -> "C-b C-b".
function M.prefix_label(prefix)
  local mods, k = parse(prefix)
  local name = NAMES[k] or k
  if mods.shift then name = k:match("^%a$") and k:upper() or SHIFTED[k] or ("S-" .. name) end
  if mods.alt then name = "M-" .. name end
  if mods.ctrl then name = "C-" .. name end
  return "C-b " .. name
end

for _, b in ipairs(M.BINDINGS) do
  if b.key then rex.bind(b.key, b.action, b.args) end
  if b.prefix then rex.bind(M.PREFIX .. ">" .. b.prefix, b.action, b.args) end
end

return M
