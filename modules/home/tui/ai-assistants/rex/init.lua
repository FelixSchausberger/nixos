-- Rex keybindings.
--
-- The prefix and pane/tab bindings mirror the herdr defaults this fleet uses,
-- so the muscle memory survives the client switch. Rex resolves actions from
-- the connected client; `rex -C <client> actions` lists what the Windows
-- alpha actually provides, and `rex keymap` shows what the server loaded.

local prefix = "ctrl+b>"
local repo = "/per/etc/nixos"
local shell = "com.superlogical.terminal.shell"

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

-- Agent seats. The actions run from the Rex server's configuration; on
-- Windows the bundled server reads %AppData%\rex\init.lua, which the WSL host
-- deploys. jjseat creates the workspace at main@origin and starts OpenCode.
local function focused_root(ctx)
  local block, err = rex.block(ctx.block_id)
  if block == nil then return nil, err end
  local info, perr = block:process{}
  if info == nil then return nil, perr end
  local fg = info.foreground or info.child
  return fg and fg.cwd or nil, "no working directory"
end

rex.action{
  name = "new_task",
  title = "New task",
  args = { name = "string?" },
  run = function(ctx, args)
    local name = args.name
    if name == nil then
      name = rex.ui.input{
        title = "New task",
        placeholder = "name (blank for a filler)",
        confirm = "Create",
      }
      if name == nil then return end
    end
    name = name:gsub("^%s+", ""):gsub("%s+$", "")
    local label = name
    if label == "" then label = "t-" .. os.date("%H%M%S") end
    local win, err = rex.session.new_window{
      window_label = label,
      layout = rex.layout.block{
        flavor = shell,
        label = label,
        options = {
          cwd = repo,
          command = { "jjseat", "new", label },
          exit = { on_completion = false },
        },
      },
    }
    if win == nil then error(err, 0) end
    return { window_id = win.window_id, block_ids = win.block_ids, label = label }
  end,
}

rex.action{
  name = "review_task",
  title = "Review task",
  run = function(ctx)
    local root, err = focused_root(ctx)
    if root == nil then error(err, 0) end
    local win, werr = rex.session.new_window{
      window_label = "Review",
      layout = rex.layout.horizontal(0.42,
        rex.layout.block{
          flavor = shell,
          label = "packet",
          options = {
            cwd = root,
            command = { "sh", "-c", 'test -f REVIEW.md || { echo "Run /review first"; sleep 5; exit 1; }; exec ttt REVIEW.md' },
            exit = { on_completion = false },
          },
        },
        rex.layout.block{
          flavor = shell,
          label = "diff",
          options = {
            cwd = root,
            command = { "tuicr", "-r", "main@origin..@", "-w", "--no-update-check" },
            exit = { on_completion = false },
          },
        }),
    }
    if win == nil then error(werr, 0) end
    return win
  end,
}

rex.action{
  name = "jj_overview",
  title = "jj overview",
  run = function(ctx)
    local root, err = focused_root(ctx)
    if root == nil then error(err, 0) end
    local win, werr = rex.session.new_window{
      window_label = "jjui",
      layout = rex.layout.block{
        flavor = shell,
        label = "jjui",
        options = { cwd = root, command = { "jjui" }, exit = { on_completion = false } },
      },
    }
    if win == nil then error(werr, 0) end
    return win
  end,
}

rex.bind("ctrl+alt+n", "new_task")
rex.bind("ctrl+alt+r", "review_task")
rex.bind("ctrl+alt+j", "jj_overview")

-- The Windows client reserves some ctrl+alt chords, so the same actions are
-- also reachable through the fleet's ctrl+b prefix. The palette lists them
-- when a chord is captured before Rex sees it.
bind("shift+s", "new_task")
bind("shift+v", "review_task")
bind("shift+o", "jj_overview")

-- A bare ? is typing, not the Rex help menu. Send it to the terminal; the
-- help and command palette stay on the prefix (ctrl+b shift+/).
rex.bind("shift+/", "pane.send_key", { key = "?" })

-- The agent-seat (prefix+shift+a), rookery board (prefix+shift+b), tuicr
-- (prefix+shift+c), and TTT (prefix+shift+e/i) bindings stay with herdr: they
-- drive herdr actions, not the Rex launcher. `rookery rex` exists; only the
-- board and seat actions still lack a Rex equivalent.
