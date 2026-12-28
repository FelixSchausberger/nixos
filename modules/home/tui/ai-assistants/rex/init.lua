-- Rex keybindings.
--
-- The prefix and pane/tab bindings follow the fleet's terminal muscle memory,
-- so the switch from the old multiplexer kept the same chords. Rex resolves
-- actions from the connected client; `rex -C <client> actions` lists what the
-- Windows alpha actually provides, and `rex keymap` shows what the server
-- loaded.

local prefix = "ctrl+b>"
local shell = "com.superlogical.terminal.shell"
local terminal = "com.superlogical.terminal"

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

-- The directory of this configuration file, when Rex loaded it from a file.
-- The Windows bundled server sets no HOME and reads %AppData%\rex\init.lua;
-- modules deployed beside that file resolve from here instead of the empty
-- HOME. Windows paths use backslashes; Lua accepts forward slashes.
local config_dir = nil
if debug ~= nil and debug.getinfo ~= nil then
  local source = (debug.getinfo(1, "S").source or ""):match("^@(.+)$")
  if source ~= nil then
    config_dir = source:match("^(.*)[/\\][^/\\]+$")
    if config_dir ~= nil then config_dir = config_dir:gsub("\\", "/") end
  end
end

-- Plannotator annotation. The module is installed from the package's own
-- `rex install --print` output; a missing module leaves the rest of the keymap
-- loading (the Windows client has no Linux binary). The Windows bundled server
-- sets no HOME, so its config file's own directory joins package.path where
-- the activation deploys plannotator/annotate.lua. Plan review is a dedicated
-- action below because the orchestrator announces a per-session plan path
-- rather than the focused pane's folder.
package.path = home .. "/.config/rex/?.lua;" .. package.path
if config_dir ~= nil and config_dir ~= "" then
  package.path = config_dir .. "/?.lua;" .. package.path
end
local plannotator_ok, plannotator = pcall(require, "plannotator.annotate")
if plannotator_ok then
  plannotator.setup{
    placement = "popup",
    toggle = true,
    resume = false,
    -- Annotate actions stay in the command palette; no direct Annotate keys
    -- are bound, leaving every ctrl+alt chord to this keymap.
    keys = false,
  }
else
  rex.log("debug", "plannotator: " .. tostring(plannotator))
end

local function bind(key, action, args)
  rex.bind(prefix .. key, action, args)
end

-- Rex's Windows client default binds pane_split:right = super+d and Windows
-- maps super to Ctrl, so Ctrl+D would split a pane instead of reaching the
-- focused TUI. Bind both spellings to send Ctrl+D to the focused terminal: a
-- binding overrides the default without the "nothing is bound" warning an
-- unbind gives on a client where that key has no default. The fleet splits
-- with ctrl+b v/ctrl+b -.
rex.bind("ctrl+d", "pane.send_key", { key = "ctrl+d" })
rex.bind("cmd+d", "pane.send_key", { key = "ctrl+d" })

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

-- OpenCode reports its displayed session as a program-resume record, and Rex
-- matches the reported command against the running process, so the rule names
-- the command it resumes. The shared native client reports
-- `opencode-native --session <id>`, and --standalone only if it was started
-- with one. Resuming by that name runs the shared wrapper again, which
-- attaches to the same server. Resume in the same store: keep the topology
-- flags, drop the ones that picked a session or started a task. --auto is
-- dropped so a resumed worker does not silently approve permissions it was
-- not started with.
rex.set("resume.trust.opencode-native", {
  command = { "opencode-native", "--session", rex.match.id },
  -- Keep the store selection when a worker was started against a non-default
  -- database; the built-in rule does the same.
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

-- Rex actions run from the Rex server's configuration; on Windows the bundled
-- server reads %AppData%\rex\init.lua, which the WSL host deploys. The live
-- process description for a terminal block, or nil when the block is
-- gone, not a terminal or Rex cannot read its processes. The process method
-- belongs to the block's creator, so it works for any block in the session
-- view, not only the focused block.
local function block_process(block_id)
  if block_id == nil then return nil end
  local ok, info = pcall(rex.block.call, terminal, "process", { block_id = block_id })
  if not ok or type(info) ~= "table" then return nil end
  return info
end

-- The working directory recorded for a block's process description.
local function process_cwd(info)
  if type(info) ~= "table" then return nil end
  local fg = info.foreground or info.child
  if type(fg) ~= "table" then return nil end
  local cwd = fg.cwd
  if type(cwd) ~= "string" or cwd == "" then return nil end
  return cwd
end

-- The working directory of the process running in a block. A block's
-- foreground or only child is the program the terminal hosts; a dead block or
-- one with no child yields nothing.
local function block_cwd(block_id)
  if block_id == nil then return nil, "no block" end
  local info = block_process(block_id)
  if info == nil then return nil, "no process" end
  local cwd = process_cwd(info)
  if cwd == nil then return nil, "no working directory" end
  return cwd
end

local function focused_root(ctx)
  return block_cwd(ctx.block_id)
end

-- The OpenCode session shown by the focused terminal block, from the
-- program-resume record the TUI reports (the record carries the session id). A
-- plain shell or another program has no record and yields nil.
local function plan_session(ctx)
  if ctx == nil or ctx.block_id == nil then return nil end
  local root = focused_root(ctx)
  if root == nil then return nil end
  local script = [=[
rex block call -b "$1" program_resume_records | sed -n 's/.*"--session",[[:space:]]*"\(ses_[A-Za-z0-9][A-Za-z0-9]*\)".*/\1/p' | head -1
]=]
  local out = rex.exec.session(
    { "sh", "-c", script, "sh", ctx.block_id },
    { cwd = root, timeout = 5 })
  if out == nil or not out.ok then return nil end
  return (out.output or ""):match("^%s*(ses_[A-Za-z0-9]+)")
end

-- The floating terminal blocks of the current session as { layer_id, block_id,
-- label } rows, in the order session.view reports them.
local function floating_blocks()
  local view = rex.session.view{}
  if view == nil then return nil end
  local blocks = {}
  for _, window in ipairs(view.windows or {}) do
    for _, layer in ipairs(window.layers or {}) do
      if layer.kind == "floating" then
        for _, block in ipairs(layer.blocks or {}) do
          blocks[#blocks + 1] = {
            layer_id = layer.layer_id,
            block_id = block.block_id,
            label = block.label,
          }
        end
      end
    end
  end
  return blocks
end

-- Whether a process description names one of programs. The first argument a
-- program shows for itself can differ from its executable name for a script or
-- a login shell, so check the name, argv0, path and script basenames.
local function process_is(proc, programs)
  if type(proc) ~= "table" then return false end
  for _, value in ipairs({ proc.name, proc.argv0, proc.path, proc.script }) do
    if type(value) == "string" and value ~= "" then
      local base = value:match("([^/\\]+)$") or value
      base = base:gsub("^-", "")
      for _, program in ipairs(programs) do
        if base == program then return true end
      end
    end
  end
  return false
end

-- The floating layer whose block label is label, if this session has one, and
-- the id of that block. Labels follow the program's terminal title and are
-- user-editable, so this is the cheap path and compatibility fallback for an
-- older layer; find_floating_process matches the live process when the label
-- changed.
local function find_floating(label)
  local blocks = floating_blocks()
  if blocks == nil then return nil end
  for _, block in ipairs(blocks) do
    if block.label == label then return block.layer_id, block.block_id end
  end
  return nil
end

-- The floating layer whose block's live foreground process is one of programs
-- and whose block cwd satisfies dir_ok when dir_ok is given. Returns the layer
-- id, block id and block cwd.
local function find_floating_process(programs, dir_ok)
  local blocks = floating_blocks()
  if blocks == nil then return nil end
  for _, block in ipairs(blocks) do
    local info = block_process(block.block_id)
    if info ~= nil then
      local proc = info.foreground or info.child
      local cwd = process_cwd(info)
      if process_is(proc, programs) and (dir_ok == nil or (cwd ~= nil and dir_ok(cwd))) then
        return block.layer_id, block.block_id, cwd
      end
    end
  end
  return nil
end

-- A floating layer found by its label first and by process identity when the
-- label changed, such as when a program overwrites the terminal title.
local function find_floating_layer(label, programs, dir_ok)
  local layer, block = find_floating(label)
  if layer ~= nil then return layer, block, block_cwd(block) end
  return find_floating_process(programs, dir_ok)
end

local function close_floating(layer_id)
  local _, err = rex.session.close_layer{ layer_id = layer_id }
  if err ~= nil then error(err, 0) end
end

-- The plan gate opens a Markdown document from the focused OpenCode
-- session's orchestrator directory (plan.md first/default, picker for extra
-- files). The focused block names the OpenCode session, so the review result
-- posts only to that session; the review runs in a floating layer whose shell
-- wrapper waits for the gate result and exits, closing the layer.
rex.action{
  name = "plan_review",
  title = "Review plan",
  run = function(ctx)
    local open = find_floating("plan-review")
    if open ~= nil then
      close_floating(open)
      return
    end
    local root, err = focused_root(ctx)
    if root == nil then error(err or "No working directory in the focused pane", 0) end
    local sid = plan_session(ctx)
    if sid == nil or not sid:match("^ses_[A-Za-z0-9]+$") then
      error("Focus the OpenCode orchestrator conversation that wrote the plan", 0)
    end
    local dir_script = [=[
printf %s "${XDG_STATE_HOME:-$HOME/.local/state}/opencode/orchestrator/$1"
]=]
    local dir_out = rex.exec.session(
      { "sh", "-c", dir_script, "sh", sid },
      { cwd = root, timeout = 5 })
    if dir_out == nil or not dir_out.ok then
      error("Cannot resolve the plan directory for session " .. sid, 0)
    end
    local dir = (dir_out.output or ""):match("^%s*([^\n]+)") or ""
    dir = dir:gsub("%s+$", "")
    if dir == "" or dir:sub(1, 1) ~= "/" then
      error("Invalid plan directory for session " .. sid, 0)
    end
    local dir_ok = rex.exec.session(
      { "test", "-d", dir },
      { cwd = root, timeout = 5 })
    if dir_ok == nil or not dir_ok.ok then
      error("No plan directory at " .. dir .. " for session " .. sid, 0)
    end
    local list_script = [=[
find "$1" -mindepth 1 -maxdepth 1 -type f -name '*.md' -printf '%f\n' | LC_ALL=C sort
]=]
    local list_out = rex.exec.session(
      { "sh", "-c", list_script, "sh", dir },
      { cwd = root, timeout = 5 })
    if list_out == nil or not list_out.ok then
      error("Cannot list Markdown documents in " .. dir, 0)
    end
    local names = {}
    for name in (list_out.output or ""):gmatch("[^\r\n]+") do
      if name ~= "" then names[#names + 1] = name end
    end
    local docs = {}
    for _, name in ipairs(names) do
      if name == "plan.md" then docs[#docs + 1] = { name = name, path = dir .. "/" .. name } end
    end
    for _, name in ipairs(names) do
      if name ~= "plan.md" then docs[#docs + 1] = { name = name, path = dir .. "/" .. name } end
    end
    if #docs == 0 then
      error("No Markdown plans in " .. dir .. " for session " .. sid, 0)
    end
    local plan
    if #docs == 1 then
      plan = docs[1].path
    else
      local items = {}
      for _, doc in ipairs(docs) do
        items[#items + 1] = {
          id = doc.path,
          title = doc.name,
          subtitle = (doc.name == "plan.md" and "default plan" or nil),
        }
      end
      local choice = rex.ui.pick{ title = "Review plan or document", items = items }
      if choice == nil then return end
      for _, doc in ipairs(docs) do
        if doc.path == choice then
          plan = doc.path
          break
        end
      end
      if plan == nil then return end
    end
    local wrapper = [=[
plan=$1
session=$2
dir=$(mktemp -d "${TMPDIR:-/tmp}/plan-review.XXXXXX") || exit 1
result="$dir/result.json"
trap 'rm -rf "$dir"' EXIT
plannotator-tui rex pane open "$plan" --gate --result-file "$result" || true
if [ ! -f "$result" ]; then exit 0; fi
decision=$(jq -r '.decision // empty' "$result" 2>/dev/null) || decision=
feedback=$(jq -r '.feedback // empty' "$result" 2>/dev/null) || feedback=
text=
case "$decision" in
  approved|approved-with-notes)
    if [ -n "$feedback" ]; then
      text="The human approved $plan with notes:

$feedback"
    else
      text="The human approved $plan."
    fi
    ;;
  annotated)
    text="The human reviewed $plan with notes:

$feedback"
    ;;
  *)
    exit 0
    ;;
esac
payload=$(jq -n --arg text "$text" '{text: $text, delivery: "queue"}') || exit 1
opencode api post "/api/session/$session/prompt" -d "$payload" || exit 1
]=]
    local layer, lerr = rex.session.new_layer{
      bounds = { 0.04, 0.04, 0.92, 0.92 },
      focus = true,
      layout = rex.layout.block{
        flavor = shell,
        label = "plan-review",
        options = {
          cwd = root,
          command = { "sh", "-c", wrapper, "sh", plan, sid },
        },
      },
    }
    if layer == nil then error(lerr, 0) end
    return layer
  end,
}

rex.action{
  name = "jj_overview",
  title = "jj overview",
  run = function(ctx)
    local open = find_floating_layer("jjui", { "jjui" }, nil)
    if open ~= nil then
      close_floating(open)
      return
    end
    local root, err = focused_root(ctx)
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

-- The Rookery seat shell action lists every Rookery workspace, lets the human
-- pick one, and opens a floating shell at that workspace directory for
-- tuicr/REVIEW.md review. It toggles one floating layer by label so a second
-- chord press closes the open shell.
rex.action{
  name = "rookery_open_seat",
  title = "Rookery workspace shell",
  run = function(ctx)
    local open = find_floating("rookery-seat")
    if open ~= nil then
      close_floating(open)
      return
    end
    local root, err = focused_root(ctx)
    if root == nil then error(err or "No working directory in the focused pane", 0) end
    local out = rex.exec.session(
      { "sh", "-c", "rookery ls --json", "sh" },
      { cwd = root, timeout = 15 })
    if out == nil or not out.ok then
      local detail = ""
      if out ~= nil then
        detail = (out.output or ""):gsub("%s+$", "")
      end
      if detail == "" then detail = "rookery ls --json failed" end
      error("rookery_open_seat: " .. detail, 0)
    end
    local workspaces = {}
    for line in (out.output or ""):gmatch("[^\r\n]+") do
      local ok, row = pcall(rex.json.decode, line)
      if ok
        and type(row) == "table"
        and type(row.workspace) == "string"
        and type(row.path) == "string"
        and row.workspace ~= "default"
      then
        workspaces[#workspaces + 1] = row
      end
    end
    if #workspaces == 0 then
      error("rookery_open_seat: no Rookery workspaces found", 0)
    end
    local items = {}
    for _, ws in ipairs(workspaces) do
      local bits = {}
      if type(ws.state) == "string" and ws.state ~= "" then bits[#bits + 1] = ws.state end
      if type(ws.task) == "string" and ws.task ~= "" then bits[#bits + 1] = ws.task end
      if type(ws.description) == "string" and ws.description ~= "" then
        bits[#bits + 1] = ws.description
      end
      items[#items + 1] = {
        id = ws.path,
        title = ws.workspace,
        subtitle = table.concat(bits, " | "),
      }
    end
    local choice = rex.ui.pick{
      title = "Open workspace shell",
      placeholder = "Filter workspaces",
      items = items,
    }
    if choice == nil then return end
    local selected = nil
    for _, ws in ipairs(workspaces) do
      if ws.path == choice then
        selected = ws
        break
      end
    end
    if selected == nil then return end
    local layer, lerr = rex.session.new_layer{
      bounds = { 0.04, 0.04, 0.92, 0.92 },
      focus = true,
      layout = rex.layout.block{
        flavor = shell,
        label = "rookery-seat",
        options = { cwd = selected.path },
      },
    }
    if layer == nil then error(lerr, 0) end
    return layer
  end,
}

-- The Windows client delivers these chords to the server (verified with
-- rex-win32 0.1.1-preview.54), so no ctrl+b fallbacks are needed. On EurKey the
-- ctrl+alt chords shadow AltGr characters; that is accepted for English and
-- German.
rex.action{
  name = "show_keys",
  title = "Keyboard shortcuts",
  run = function()
    local open = find_floating_layer("keymap", {
      "less", "more", "most", "moar", "bat", "batcat", "pg",
      "sh", "bash", "dash", "zsh", "fish",
    }, nil)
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

rex.bind("ctrl+alt+p", "plan_review")
rex.bind("ctrl+alt+j", "jj_overview")
rex.bind("ctrl+alt+k", "show_keys")
rex.bind("ctrl+alt+w", "rookery_open_seat")

-- Conversations start in the TUI; this opens a plain Rex shell in the current
-- session for commands or a manual TUI.
rex.bind("ctrl+alt+t", "client.tab.new")

-- A bare ? is typing, not the Rex help menu. Send it to the terminal; the
-- help and command palette stay on the prefix (ctrl+b shift+/).
rex.bind("shift+/", "pane.send_key", { key = "?" })
