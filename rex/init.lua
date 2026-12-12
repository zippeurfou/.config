-- Rex config: the tmux setup, rebuilt Rex-native (README.md). Rex reads only this
-- file; require loads the flat modules next to it.
require("util")
require("windows")
require("projects")
require("sessions")
require("history")
require("agents")
require("scratch")
require("help")
require("keys")

-- Resume rules: what a server restart starts again, in the pane's directory.
-- nvim with no arguments: auto-session then restores the session there. nvim on
-- one file under your home, as tmux-resurrect brought it back: Rex checks the
-- path again before the restart, so an argument that names no file, such as
-- +<cmd>, never comes back. Anything else (flags, several files) comes back as
-- a shell.
rex.set("resume.trust.nvim", { command = { "nvim" }, detect = true })
rex.set("resume.trust.nvim_file", { command = { "nvim", rex.match.under("~") }, detect = true })
-- No opencode rule: 2.4.6 strips Rex's resume token, and --continue would merge panes.
