-- Pure-function cases for util.lua. harness.test.sh (t03) runs this as a rex do
-- script with dir=<the config dir>, so util.lua loads the way init.lua loads it.
-- Returns { passed = N, failed = { "case: want X, got Y", ... } }.
package.path = assert(rex.args.dir, "pass dir=<the config dir>") .. "/?.lua;" .. package.path
local util = require("util")

local passed, failed = 0, {}
local function show(v) return type(v) == "string" and string.format("%q", v) or tostring(v) end
local function eq(case, want, got)
  if got == want then
    passed = passed + 1
  else
    failed[#failed + 1] = case .. ": want " .. show(want) .. ", got " .. show(got)
  end
end

-- read_aliases on a file holding these lines.
local function aliases_from(...)
  local path = os.tmpname()
  local f = assert(io.open(path, "w"))
  f:write(table.concat({ ... }, "\n"), "\n")
  f:close()
  local t = util.read_aliases(path)
  os.remove(path)
  return t
end

-- Names must match the sessions tmux made: it forbade . and :.
eq("sanitize uv.nvim", "uv_nvim", util.sanitize_session_name("uv.nvim"))
eq("sanitize ..dots", "dots", util.sanitize_session_name("..dots"))
eq("sanitize a:b", "a_b", util.sanitize_session_name("a:b"))
eq("sanitize ...", "session", util.sanitize_session_name("..."))
eq("sanitize empty", "session", util.sanitize_session_name(""))

eq("basename", "uv.nvim", util.basename("/x/uv.nvim"))
eq("basename, trailing slash", "uv.nvim", util.basename("/x/uv.nvim/"))

-- The alias file, read the way sessionizer.sh's awk -F= reads it.
local a = aliases_from("#x=commented", "  #y=indented", "foo=bar")
eq("a # line is ignored", nil, a["#x"])
eq("an indented # line is ignored", nil, a["  #y"])
eq("foo=bar maps", "bar", a.foo)
eq("the name stops at a second =", "bar", aliases_from("foo=bar=baz").foo)
eq("first match wins", "one", aliases_from("foo=one", "foo=two").foo)
eq("an empty first match still wins: the folder name", "foo",
  util.session_name_for("/p/foo", aliases_from("foo=", "foo=two")))
eq("the key matches exactly (case, whitespace)", nil, aliases_from(" foo=x", "Foo=y", "foo =z").foo)
eq("no alias file, no aliases", nil, next(util.read_aliases("/nonexistent/sessionizer.aliases")))

eq("session_name_for, no alias", "uv_nvim", util.session_name_for("/x/uv.nvim", {}))
eq("session_name_for, alias", "uv", util.session_name_for("/x/uv.nvim", { ["uv.nvim"] = "uv" }))
eq("session_name_for sanitizes the alias too", "my_proj", util.session_name_for("/x/foo", { foo = "my.proj" }))

-- The server trims labels: a blank name must never reach create_session, which
-- refuses it.
eq("sanitize blank", "session", util.sanitize_session_name("   "))
eq("sanitize trims", "uv_nvim", util.sanitize_session_name("  uv.nvim  "))
eq("sanitize a dot then a space", "session", util.sanitize_session_name(". "))
eq("a blank alias falls back to the folder name", "foo", util.session_name_for("/p/foo", { foo = "   " }))
eq("a blank folder name", "session", util.session_name_for("/p/   ", {}))

-- The Cmd+O picker's previous session: the newest remembered one besides yours,
-- among those still alive.
local alive = { ["s:a"] = true, ["s:b"] = true, ["s:c"] = true }
eq("previous: none remembered", nil, util.previous_session("s:a", alive))
util.remember_session("s:a")
util.remember_session("s:b")
util.remember_session("s:c")
eq("previous: the newest besides yours", "s:b", util.previous_session("s:c", alive))
eq("previous: a killed one is skipped", "s:a", util.previous_session("s:c", { ["s:a"] = true, ["s:c"] = true }))
util.remember_session("s:a")
eq("previous: a revisit moves it to the front", "s:c", util.previous_session("s:a", alive))
eq("previous: from a session never remembered", "s:a", util.previous_session("s:x", alive))

return { passed = passed, failed = failed }
