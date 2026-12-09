-- Rex keybindings.
--
-- The prefix and pane/tab bindings mirror the herdr defaults this fleet uses,
-- so the muscle memory survives the client switch. Rex resolves actions from
-- the connected client; `rex -C <client> actions` lists what the Windows
-- alpha actually provides, and `rex keymap` shows what the server loaded.

local prefix = "ctrl+b>"

local function bind(key, action, args)
  rex.bind(prefix .. key, action, args)
end

-- Tabs and sessions
bind("c", "client.tab.new")
bind("n", "client.tab.next")
bind("p", "client.tab.previous")
bind("shift+x", "client.tab.close")
bind("shift+t", "client.tab.rename")
bind("w", "session.switch")
bind("shift+w", "session.rename")
bind("shift+n", "session.new")
for i = 1, 9 do
  bind(tostring(i), "client.tab.goto", { index = i })
end

-- Panes
bind("v", "pane.split", { direction = "right" })
bind("-", "pane.split", { direction = "down" })
bind("h", "pane.focus", { direction = "left" })
bind("j", "pane.focus", { direction = "down" })
bind("k", "pane.focus", { direction = "up" })
bind("l", "pane.focus", { direction = "right" })
bind("tab", "pane.focus_next")
bind("shift+tab", "pane.focus_previous")
bind("z", "pane.zoom")
bind("x", "pane.close")
bind("shift+p", "pane.rename")
bind("shift+m", "pane.new_floating")

-- Resize mode, entered with prefix+r and left with Enter or Escape.
rex.mode("resize", { exclusive = true })
bind("r", "client.mode.enter", { name = "resize" })
rex.bind("resize/left", "pane.resize", { direction = "left" })
rex.bind("resize/right", "pane.resize", { direction = "right" })
rex.bind("resize/up", "pane.resize", { direction = "up" })
rex.bind("resize/down", "pane.resize", { direction = "down" })
rex.bind("resize/=", "pane.balance")
rex.bind("resize/enter", "client.mode.exit")

-- Inspection and app surfaces
bind("e", "pane.copy_mode.enter")
bind("g", "pane.go_to")
bind("b", "client.sidebar.toggle")
bind("s", "client.settings")
bind("shift+/", "client.palette.toggle")
bind("shift+r", "client.config.reload")

-- ctrl+b alone starts a sequence, so send a literal one to the terminal when
-- a program needs it.
bind("ctrl+b", "pane.send_key", { key = "ctrl+b" })

-- OpenCode reports its displayed session over OSC 7577. The fleet starts the
-- V2 TUI as `opencode2`, and Rex matches the reported command against the
-- running process, so the rule names that command. Resume it in the same
-- store: keep the topology flags, drop the ones that picked a session or
-- started a task. --auto is dropped so a resumed worker does not silently
-- approve permissions it was not started with.
rex.set("resume.trust.opencode2", {
  command = { "opencode2", "--session", rex.match.id },
  -- Keep the store selection when a worker was started against a non-default
  -- database; the built-in rule does the same.
  env = { OPENCODE_DB = "keep" },
  flags = {
    ["--standalone"] = "keep",
    ["--server"] = { "keep", values = 1 },
    ["--auto"] = "drop",
    ["--session"] = { "drop", values = 1 },
    ["-s"] = { "drop", values = 1 },
    ["--continue"] = "drop",
    ["-c"] = "drop",
    ["--prompt"] = { "drop", values = 1 },
  },
})

-- The agent-seat (prefix+shift+a), rookery board (prefix+shift+b), tuicr
-- (prefix+shift+c), and TTT (prefix+shift+e/i) bindings stay with herdr: they
-- drive herdr actions, not the Rex launcher. `rookery rex` exists; only the
-- board and seat actions still lack a Rex equivalent.
