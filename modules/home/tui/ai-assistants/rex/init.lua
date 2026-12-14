-- Rex keybindings.
--
-- The prefix and pane/tab bindings follow the fleet's terminal muscle memory,
-- so the switch from the old multiplexer kept the same chords. Rex resolves
-- actions from the connected client; `rex -C <client> actions` lists what the
-- Windows alpha actually provides, and `rex keymap` shows what the server
-- loaded.

local prefix = "ctrl+b>"
local repo = "/per/etc/nixos"
local shell = "com.superlogical.terminal.shell"

-- Plugin loading. The Windows bundled server has no plugin directory and does
-- not necessarily set HOME; both loads tolerate a missing path so the keymap
-- still loads.

-- Documents. rdxt's palette plugin is linked beside the config; its actions
-- also need the rdxt binary on PATH. A missing link or plugin leaves the rest
-- of the keymap loading, including on the Windows client.
local home = os.getenv("HOME") or ""
local config_home = os.getenv("XDG_CONFIG_HOME")
if config_home == nil or config_home == "" then config_home = home .. "/.config" end
local rdxt_plugin = config_home .. "/rex/plugins/rdxt/init.lua"
local rdxt_ok, rdxt = pcall(dofile, rdxt_plugin)
if rdxt_ok then
  -- The Check Rex Config action opens the managed config; edits cannot be
  -- saved through the read-only store symlink.
  rdxt.setup{
    bin = "rdxt",
    config = os.getenv("REX_CONFIG") or (config_home .. "/rex/init.lua"),
  }
else
  rex.log("debug", "rdxt: " .. tostring(rdxt))
end

-- Obsidian notes. The package is linked at the path an upstream git clone
-- would use. A missing link or plugin leaves the rest of the keymap loading;
-- a debug log avoids noise on the Windows client.
-- rex-obsidian:begin
local REX_OBSIDIAN = (os.getenv("HOME") or "") .. "/.config/rex/rex-obsidian"
package.path = REX_OBSIDIAN .. "/lua/?.lua;" .. REX_OBSIDIAN .. "/lua/?/init.lua;" .. package.path
local obsidian_ok, obsidian = pcall(require, "rex-obsidian")
if obsidian_ok then
  obsidian.setup{}
else
  rex.log("debug", "rex-obsidian: " .. tostring(obsidian))
end
-- rex-obsidian:end

-- Plannotator plan gate and annotation. The module is installed from the
-- package's own `rex install --print` output; a missing module leaves the rest
-- of the keymap loading (the Windows client has no Linux binary).
package.path = home .. "/.config/rex/?.lua;" .. package.path
local plannotator_ok, plannotator = pcall(require, "plannotator.annotate")
if plannotator_ok then
  plannotator.setup{
    placement = "popup",
    toggle = true,
    resume = false,
    keys = {
      annotate_gate = "ctrl+alt+g",
      annotate_find = "ctrl+alt+f",
    },
  }
else
  rex.log("debug", "plannotator: " .. tostring(plannotator))
end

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

-- The shared native client reports its own resume command over OSC 7577 (the
-- `osc7577` plugin is not loaded there): `opencode-native --session <id>`, and
-- --standalone only if it was started with one. Resuming by that name runs the
-- shared wrapper again, which attaches to the same server. The isolated trial
-- reports `opencode-native-trial`, has no rule here, and is started by hand.
rex.set("resume.trust.opencode-native", {
  command = { "opencode-native", "--session", rex.match.id },
  env = { OPENCODE_DB = "keep", OPENCODE_TUI_CHANNEL = "keep" },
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

-- The foreground cwd is the TUI's launch workspace, which can differ from the
-- conversation's location. Read the displayed session from the block's OSC
-- 7577 record and resolve its location from the session store; fall back to
-- the foreground cwd when either is unavailable.
local function active_root(ctx)
  local root, err = focused_root(ctx)
  if root == nil then return nil, err end
  if ctx.block_id == nil then return root end
  local script = [=[
id=$(rex block call -b "$1" program_resume_records | sed -n 's/.*"--session",[[:space:]]*"\(ses_[A-Za-z0-9]*\)".*/\1/p' | head -1)
[ -n "$id" ] || exit 1
jjseat session-dir "$id"
]=]
  local out = rex.exec.session(
    { "sh", "-c", script, "sh", ctx.block_id },
    { cwd = root, timeout = 5 })
  if out ~= nil and out.ok then
    local dir = out.output:gsub("%s+$", "")
    if dir ~= "" then return dir end
  end
  return root
end

-- Messages from a key or the palette use the native Rex picker. The Lua API
-- has no notification call, and a shell block renders as a terminal; the picker
-- is a palette row with an OK item. A call from the CLI or a script cannot
-- prompt, so it returns the text to the caller and logs it instead.
local function flash(ctx, text)
  if ctx == nil or ctx.origin == "api" or ctx.origin == "cli" or ctx.origin == "script" then
    rex.log("info", text)
    return text
  end
  rex.ui.pick{
    title = text,
    items = { { id = "ok", title = "OK" } },
  }
  return nil
end

-- The floating layer whose block carries label, if this session has one.
-- Labels are user-editable, so a renamed layer is not found and its toggle
-- opens a fresh layer instead of closing the renamed one.
local function find_floating(label)
  local view = rex.session.view{}
  if view == nil then return nil end
  for _, window in ipairs(view.windows or {}) do
    for _, layer in ipairs(window.layers or {}) do
      if layer.kind == "floating" then
        for _, block in ipairs(layer.blocks or {}) do
          if block.label == label then return layer.layer_id end
        end
      end
    end
  end
  return nil
end

local function close_floating(layer_id)
  local _, err = rex.session.close_layer{ layer_id = layer_id }
  if err ~= nil then error(err, 0) end
end

-- Open the REVIEW.md and tuicr layer for a worker seat. The orchestrator calls
-- it unfocused; the manual worker picker calls it focused. A second call
-- closes and reopens the layer so walkthrough comments load.
local function open_worker_review(ctx, dir, focus)
  local home = os.getenv("HOME") or ""
  local base = home .. "/.local/share/jjseat"
  if dir == nil or dir == "" or dir:sub(1, #base) ~= base then
    error("worker_review needs a seat under " .. base, 0)
  end
  local open = find_floating("worker-review")
  if open ~= nil then
    close_floating(open)
  end
  local stat = rex.exec.session(
    { "jj", "diff", "--stat", "-r", "main@origin..@" },
    { cwd = dir, timeout = 5 })
  if stat == nil or not stat.ok then
    return flash(ctx, "Review check failed")
  end
  if stat.output:match("^%s*$") or stat.output:match("^%s*0 files changed,") then
    return flash(ctx, "No changes to review")
  end
  local packet = rex.exec.session(
    { "test", "-f", "REVIEW.md" },
    { cwd = dir, timeout = 5 })
  if packet == nil or not packet.ok then
    return flash(ctx, "Run /review first")
  end
  local layer, lerr = rex.session.new_layer{
    bounds = { 0.04, 0.04, 0.92, 0.92 },
    focus = focus,
    layout = rex.layout.horizontal(0.42,
      rex.layout.block{
        flavor = shell,
        label = "worker-review-packet",
        options = {
          cwd = dir,
          command = { "ttt", "REVIEW.md" },
          exit = { on_completion = false },
        },
      },
      rex.layout.block{
        flavor = shell,
        label = "worker-review",
        options = {
          cwd = dir,
          command = { "tuicr", "-r", "main@origin..@", "-w", "--no-update-check" },
          exit = { on_completion = false },
        },
      }),
  }
  if layer == nil then error(lerr, 0) end
  return layer
end

-- One shortcut for a new orchestration task: the TUI plugin opens a new
-- orchestrator conversation as a tab at the primary. The Rex ctrl+alt+n action
-- is gone; ctrl+alt+t still opens a plain Rex shell.

rex.action{
  name = "review_task",
  title = "Review task",
  run = function(ctx)
    local open = find_floating("review-packet")
    if open ~= nil then
      close_floating(open)
      return
    end
    local root, err = active_root(ctx)
    if root == nil then error(err, 0) end
    -- jj reads a positional range as a fileset, so pass the revset with -r.
    -- --stat prints a zero summary even for an empty revset, so treat that
    -- line as no output too.
    local stat = rex.exec.session(
      { "jj", "diff", "--stat", "-r", "main@origin..@" },
      { cwd = root, timeout = 5 })
    if stat == nil or not stat.ok then
      flash(ctx, "Review check failed")
      return
    end
    if stat.output:match("^%s*$") or stat.output:match("^%s*0 files changed,") then
      if root == repo then
        -- The orchestrator primary has no diff; list the workers and pick one.
        local listing = rex.exec.session(
          { "sh", "-c", "jjseat workers --json | jq -r '.[] | [.workspace, .session, .state, .outcome, (.pr // \"-\")] | @tsv'" },
          { cwd = repo, timeout = 10 })
        if listing == nil or not listing.ok then
          flash(ctx, "Cannot list workers")
          return
        end
        local items = {}
        for line in listing.output:gmatch("[^\n]+") do
          local ws, _, state, outcome, pr = line:match("^([^\t]*)\t([^\t]*)\t([^\t]*)\t([^\t]*)\t(.*)$")
          if ws ~= nil and ws ~= "" then
            items[#items + 1] = {
              id = ws,
              title = ws,
              subtitle = state .. " · " .. outcome,
              detail = pr,
            }
          end
        end
        if #items == 0 then
          flash(ctx, "No workers to review")
          return
        end
        local ws = rex.ui.pick{ title = "Worker review", items = items }
        if ws == nil then return end
        local home = os.getenv("HOME") or ""
        return open_worker_review(ctx, home .. "/.local/share/jjseat/ws-" .. ws, true)
      end
      flash(ctx, "No changes to review")
      return
    end
    local packet = rex.exec.session(
      { "test", "-f", "REVIEW.md" },
      { cwd = root, timeout = 5 })
    if packet == nil or not packet.ok then
      flash(ctx, "Run /review first")
      return
    end
    -- The packet and the diff stay open when their programs exit, and the
    -- first block takes focus so the reviewer lands on the packet.
    local layer, lerr = rex.session.new_layer{
      bounds = { 0.04, 0.04, 0.92, 0.92 },
      focus = true,
      layout = rex.layout.horizontal(0.42,
        rex.layout.block{
          flavor = shell,
          label = "review-packet",
          options = {
            cwd = root,
            command = { "ttt", "REVIEW.md" },
            exit = { on_completion = false },
          },
        },
        rex.layout.block{
          flavor = shell,
          label = "review-diff",
          options = {
            cwd = root,
            command = { "tuicr", "-r", "main@origin..@", "-w", "--no-update-check" },
            exit = { on_completion = false },
          },
        }),
    }
    if layer == nil then error(lerr, 0) end
    return layer
  end,
}

-- Background review for an orchestrated worker. The orchestrator runs
-- `rex do -b <block> worker_review dir=<seat>`; the layer opens unfocused and
-- the human focuses it when ready. A second call closes and reopens it so the
-- walkthrough comments added in between are loaded. The action never sends
-- keys or focuses the review.
rex.action{
  name = "worker_review",
  title = "Worker review",
  args = { dir = "string" },
  run = function(ctx, args)
    return open_worker_review(ctx, args.dir, false)
  end,
}

-- On-demand worker popup. The Workers command runs
-- `rex do -b <block> worker_popup workspace=<name> session=<id>`; the layer
-- floats above the terminal and carries the worker's TUI. A second call for
-- the same workspace closes it. The worker session runs headless in the
-- background, so this only attaches a viewer; it never touches the owner
-- marker or claims the seat.
rex.action{
  name = "worker_popup",
  title = "Worker popup",
  args = { workspace = "string", session = "string" },
  run = function(ctx, args)
    local workspace = args.workspace
    local session = args.session
    if workspace == nil or not workspace:match("^[%w][%w._-]*$") then
      error("worker_popup needs a workspace name", 0)
    end
    if session == nil or not session:match("^ses_[%w_]+$") then
      error("worker_popup needs a session id", 0)
    end
    local home = os.getenv("HOME") or ""
    local dir = home .. "/.local/share/jjseat/ws-" .. workspace
    local check = rex.exec.session({ "test", "-d", dir }, { timeout = 5 })
    if check == nil or not check.ok then
      error("worker_popup: no seat at " .. dir, 0)
    end
    local label = "worker-" .. workspace
    local open = find_floating(label)
    if open ~= nil then
      close_floating(open)
      return
    end
    local layer, err = rex.session.new_layer{
      bounds = { 0.10, 0.06, 0.80, 0.86 },
      focus = true,
      layout = rex.layout.block{
        flavor = shell,
        label = label,
        options = {
          cwd = dir,
          command = { "opencode2", "--session", session },
          exit = { on_completion = false },
        },
      },
    }
    if layer == nil then error(err, 0) end
    return layer
  end,
}

rex.action{
  name = "jj_overview",
  title = "jj overview",
  run = function(ctx)
    local open = find_floating("jjui")
    if open ~= nil then
      close_floating(open)
      return
    end
    local root, err = active_root(ctx)
    if root == nil then error(err, 0) end
    local layer, lerr = rex.session.new_layer{
      bounds = { 0.05, 0.05, 0.90, 0.90 },
      focus = true,
      layout = rex.layout.block{
        flavor = shell,
        label = "jjui",
        options = { cwd = root, command = { "jjui" }, exit = { on_completion = false } },
      },
    }
    if layer == nil then error(lerr, 0) end
    return layer
  end,
}

-- The Windows client delivers these chords to the server (verified with
-- rex-win32 0.1.1-preview.54), so no ctrl+b fallbacks are needed. ctrl+alt+n
-- is a TUI tab command now, not a Rex chord. On EurKey the ctrl+alt chords
-- shadow AltGr characters; that is accepted for English and German.
rex.action{
  name = "show_keys",
  title = "Keyboard shortcuts",
  run = function()
    local open = find_floating("keymap")
    if open ~= nil then
      close_floating(open)
      return
    end
    local layer, err = rex.session.new_layer{
      bounds = { 0.10, 0.10, 0.80, 0.80 },
      focus = true,
      layout = rex.layout.block{
        flavor = shell,
        label = "keymap",
        options = {
          command = { "sh", "-c", "rex keymap | less" },
          exit = { on_completion = false },
        },
      },
    }
    if layer == nil then error(err, 0) end
    return layer
  end,
}

rex.bind("ctrl+alt+r", "review_task")
rex.bind("ctrl+alt+j", "jj_overview")
rex.bind("ctrl+alt+k", "show_keys")

-- Conversations start in the TUI; this opens a plain Rex shell in the current
-- session for commands or a manual TUI.
rex.bind("ctrl+alt+t", "client.tab.new")

-- A bare ? is typing, not the Rex help menu. Send it to the terminal; the
-- help and command palette stay on the prefix (ctrl+b shift+/).
rex.bind("shift+/", "pane.send_key", { key = "?" })
