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

-- The jjseat base, resolved on the session host. The Windows client runs its
-- own bundled server with no HOME, so os.getenv there names
-- /.local/share/jjseat; ask the session host once and cache the answer. The
-- actions ignore JJSEAT_BASE, a test override, and follow the documented
-- default so a value left in a shell profile cannot point the action at a
-- scratch directory the jjseat command never sees.
local seat_base_cache = nil
local function seat_base()
  if seat_base_cache ~= nil then return seat_base_cache end
  local out = rex.exec.session(
    { "sh", "-c", 'printf %s "${XDG_DATA_HOME:-$HOME/.local/share}/jjseat"' },
    { timeout = 5 })
  local base = nil
  if out ~= nil and out.ok then
    base = (out.output or ""):match("^%s*(.-)%s*$")
  end
  if base == nil or base == "" or base:sub(1, 1) ~= "/" then
    error("Cannot resolve the jjseat base on the session host", 0)
  end
  seat_base_cache = base
  return base
end

-- jjseat runs without the test overrides, so a variable left in a shell
-- profile cannot split the action from the command it runs. The values are
-- empty, not false: Rex passes the value through to the shell, where jjseat's
-- `${JJSEAT_BASE:-...}` only applies its default for an unset or empty value,
-- and a literal "false" became a base directory named false.
local seat_env = {
  JJSEAT_BASE = "",
  OPENCODE_DB = "",
}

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

-- Plannotator plan gate and annotation. The module is installed from the
-- package's own `rex install --print` output; a missing module leaves the rest
-- of the keymap loading (the Windows client has no Linux binary). The Windows
-- bundled server sets no HOME, so its config file's own directory joins
-- package.path where the activation deploys plannotator/annotate.lua.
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
    keys = {
      annotate_gate = "ctrl+alt+g",
      annotate_find = "ctrl+alt+s",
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

-- OpenCode reports its displayed session over OSC 7577. Rex matches the
-- reported command against the running process, so each rule names the
-- command it resumes. opencode2 is the TypeScript fallback client and keeps
-- its rule so sessions started with it still resume. Resume in the same store:
-- keep the topology flags, drop the ones that picked a session or started a
-- task. --auto is dropped so a resumed worker does not silently approve
-- permissions it was not started with.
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
-- The working directory of the process running in a block. A block's
-- foreground or only child is the program the terminal hosts; a dead block or
-- one with no child yields nothing.
local function block_cwd(block_id)
  if block_id == nil then return nil, "no block" end
  local block, err = rex.block(block_id)
  if block == nil then return nil, err end
  local info, perr = block:process{}
  if info == nil then return nil, perr end
  local fg = info.foreground or info.child
  return fg and fg.cwd or nil, "no working directory"
end

local function focused_root(ctx)
  return block_cwd(ctx.block_id)
end

-- The OpenCode session displayed in a block, from the record the TUI reports
-- over OSC 7577 (the resume record carries the session id). A plain shell or a
-- review pane has no record and yields nil.
local function focused_session(ctx)
  if ctx == nil or ctx.block_id == nil then return nil end
  local root = focused_root(ctx)
  if root == nil then return nil end
  local script = [=[
rex block call -b "$1" program_resume_records | sed -n 's/.*"--session",[[:space:]]*"\(ses_[A-Za-z0-9]*\)".*/\1/p' | head -1
]=]
  local out = rex.exec.session(
    { "sh", "-c", script, "sh", ctx.block_id },
    { cwd = root, timeout = 5 })
  if out == nil or not out.ok then return nil end
  return (out.output or ""):match("^%s*(ses_[%w_]+)")
end

-- The foreground cwd is the TUI's launch workspace, which can differ from the
-- conversation's location. Read the displayed session from the block's OSC
-- 7577 record and resolve its location from the session store; fall back to
-- the foreground cwd when either is unavailable.
local function active_root(ctx)
  local root, err = focused_root(ctx)
  if root == nil then return nil, err end
  local id = focused_session(ctx)
  if id == nil then return root end
  local out = rex.exec.session(
    { "jjseat", "session-dir", id },
    { cwd = root, timeout = 5, env = seat_env })
  if out ~= nil and out.ok then
    local dir = (out.output or ""):gsub("%s+$", "")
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

-- The floating layer whose block carries label, if this session has one, and
-- the id of that block. Labels are user-editable, so a renamed layer is not
-- found and its toggle opens a fresh layer instead of closing the renamed one.
local function find_floating(label)
  local view = rex.session.view{}
  if view == nil then return nil end
  for _, window in ipairs(view.windows or {}) do
    for _, layer in ipairs(window.layers or {}) do
      if layer.kind == "floating" then
        for _, block in ipairs(layer.blocks or {}) do
          if block.label == label then return layer.layer_id, block.block_id end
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

-- The workspace a directory belongs to. Every review decision refuses a
-- directory outside the jjseat base, so the primary checkout can never be
-- approved or followed up by accident.
local function seat_at(dir)
  if dir == nil then return nil end
  local prefix = seat_base() .. "/ws-"
  if dir:sub(1, #prefix) ~= prefix then return nil end
  local name = dir:sub(#prefix + 1):match("^([^/]+)")
  if name == nil or name == "" then return nil end
  return name, prefix .. name
end

-- The primary checkout, as the fleet deploys it. A trailing slash in a
-- session's recorded directory must not turn it into an unknown workspace.
local function is_primary(dir)
  return dir ~= nil and dir:gsub("/+$", "") == repo
end

-- The first line of a command's terminal output, so a failure flash names the
-- error instead of pasting a whole log.
local function first_line(result, fallback)
  if result == nil then return fallback end
  local text = (result.output or ""):gsub("^%s+", ""):gsub("%s+$", "")
  return text:match("^[^\n]+") or fallback
end

-- The worker list for the picker. The listing is read through a terminal, so
-- it uses jjseat's space-separated --short form (not a jq TSV: the terminal
-- renders a tab as spaces) and its leading count exposes a wrapped or
-- truncated line instead of silently hiding a worker. An orchestrator session
-- id narrows the listing to that orchestrator's workers.
local function worker_lines(orch)
  local argv = { "jjseat", "workers", "--short" }
  if orch ~= nil then
    argv[#argv + 1] = "--orchestrator"
    argv[#argv + 1] = orch
  end
  local out = rex.exec.session(
    argv,
    { cwd = repo, timeout = 10, env = seat_env })
  if out == nil then
    return nil, "jjseat is not reachable from this Rex session"
  end
  local text = (out.output or ""):gsub("\r", "")
  local declared = tonumber(text:match("^%s*#workers%s+(%d+)"))
  if declared == nil then
    return nil, "Worker listing failed: " .. first_line(out, "no output")
  end
  local items = {}
  for line in text:gmatch("[^\n]+") do
    local ws, state, rest = line:match("^([^%s]+) ([^%s]+) (.+)$")
    if ws ~= nil then
      items[#items + 1] = {
        id = ws,
        title = ws,
        subtitle = state .. " · " .. rest,
      }
    end
  end
  if #items ~= declared then
    return nil, "Worker listing was cut off (" .. #items .. " of " .. declared .. "); use jjseat ls to pick"
  end
  return items
end

-- The workers a review can target, from the primary checkout. An empty listing
-- is an error that names the base, never an empty picker.
local function pick_worker()
  local items, err = worker_lines()
  if items == nil then return nil, err end
  if #items == 0 then
    return nil, "No workers under " .. seat_base() .. "; jjseat ls shows the seats"
  end
  return rex.ui.pick{ title = "Worker review", items = items }, nil
end

-- The workers one orchestrator session owns, from the owner markers. The
-- listing runs on the session host through the same terminal-safe parser as
-- the generic picker.
local function orchestrator_workers(orch)
  return worker_lines(orch)
end

-- The picker for one orchestrator's workers. The workspace is the row; the
-- subtitle names the state and outcome from the terminal-safe listing.
local function pick_orchestrator_worker(workers)
  return rex.ui.pick{ title = "Worker review", items = workers }
end

-- The seat the focused pane belongs to: the review pane, a worker popup or a
-- seat terminal names it by its working directory. The focused block decides;
-- nothing is remembered from an earlier review.
local function review_seat(ctx, pick)
  local name, dir = seat_at(focused_root(ctx))
  if name ~= nil then return name, dir end
  if not pick then
    return nil, nil, "Focus the worker review pane first"
  end
  local ws, err = pick_worker()
  if ws == nil then return nil, nil, err end
  return ws, seat_base() .. "/ws-" .. ws
end

-- The directory the packet renders: the focused pane when it is a seat or the
-- primary, else the picker. A packet is read-only context, so it may follow
-- the primary checkout; the decision actions keep the stricter seat check in
-- review_seat.
local function packet_dir(ctx)
  local cwd = focused_root(ctx)
  if cwd ~= nil and (seat_at(cwd) ~= nil or is_primary(cwd)) then return cwd end
  local ws, err = pick_worker()
  if ws == nil then return nil, err end
  return seat_base() .. "/ws-" .. ws
end

-- One persisted tuicr session per seat: prefer the session the TUI has open,
-- fall back to the newest local one, and treat two open sessions as an error
-- rather than guess which review the human is reading.
local review_list_script = [=[
tuicr review list --repo "$1" | jq -r '
  [.[] | select(.active == true)] as $active
  | (if ($active | length) > 0 then $active
     else [.[] | select(.kind == "local")] | sort_by(.updated_at) end) as $cand
  | if ($active | length) > 1 then
      "ambiguous\t" + ($active | map(.slug) | join(", "))
    elif ($cand | length) == 0 then
      "none"
    else
      $cand[-1]
      | ["one", .slug, (.file_count // 0), (.reviewed_count // 0), (.comment_count // 0)]
      | @tsv
    end'
]=]

local function active_review(dir)
  local out = rex.exec.session(
    { "sh", "-c", review_list_script, "sh", dir },
    { cwd = dir, timeout = 15 })
  if out == nil then return nil, nil, "Cannot run tuicr in " .. dir end
  local text = (out.output or ""):gsub("^%s+", ""):gsub("%s+$", "")
  local line = text:match("^[^\n]+") or ""
  if line == "none" then return nil, nil, "No tuicr review for this seat" end
  if line:sub(1, 9) == "ambiguous" then
    return nil, nil, "More than one active tuicr session: " .. (line:match("\t(.*)") or "")
  end
  local slug, files, reviewed, comments = line:match("^one\t([^\t]+)\t(%d+)\t(%d+)\t(%d+)$")
  if slug == nil then
    return nil, nil, "tuicr review list failed: " .. first_line(out, "no output")
  end
  return slug, tonumber(files), tonumber(reviewed), tonumber(comments)
end

-- Comment totals for the follow-up decision: how many comments the session has
-- and how many are this exact human note. A retried follow-up must not save the
-- note twice, and the pair is one short space-separated row because the output
-- passes through a terminal.
local review_comments_script = [=[
tuicr review comments --repo "$1" --session "$2" | jq -r --arg text "$3" '
  [length, ([.[] | select(.author == "human" and .comment_type == "note" and .content == $text)] | length)]
  | join(" ")'
]=]

local function review_comment_counts(dir, slug, reason)
  local out = rex.exec.session(
    { "sh", "-c", review_comments_script, "sh", dir, slug, reason },
    { cwd = dir, timeout = 15 })
  if out == nil then return nil end
  local total, matching = (out.output or ""):match("^%s*(%d+)%s+(%d+)")
  if total == nil then return nil end
  return tonumber(total), tonumber(matching)
end

-- Queue a decision on the orchestrator named in the owner marker. `jjseat
-- tell` targets the worker, so a fallback would deliver the decision to the
-- wrong session; the action reports the failure and leaves the layer open.
local function wake_orchestrator(ctx, dir, ws, text)
  local out = rex.exec.session(
    { "jjseat", "tell-orchestrator", ws, text },
    { cwd = dir, timeout = 20, env = seat_env })
  if out == nil or not out.ok then
    flash(ctx, "Orchestrator wake failed: " .. first_line(out, "jjseat is not reachable"))
    return false
  end
  return true
end

-- Open the tuicr layer for a worker seat. The layer is open-only: the toggle in
-- toggle_worker_review closes it without a close-and-reopen flicker.
local function open_worker_review(ctx, dir)
  local name, seat = seat_at(dir)
  if name == nil then
    error("review needs a seat under " .. seat_base(), 0)
  end
  local stat = rex.exec.session(
    { "jj", "diff", "--stat", "-r", "main@origin..@" },
    { cwd = seat, timeout = 5 })
  if stat == nil or not stat.ok then
    return flash(ctx, "Review check failed")
  end
  if stat.output:match("^%s*$") or stat.output:match("^%s*0 files changed,") then
    return flash(ctx, "No changes to review")
  end
  local packet = rex.exec.session(
    { "test", "-f", "REVIEW.md" },
    { cwd = seat, timeout = 5 })
  if packet == nil or not packet.ok then
    return flash(ctx, "Run /review first")
  end
  -- One block: the diff gets the whole layer, and the packet is one chord away
  -- (ctrl+alt+p) instead of splitting the width in a second block.
  local layer, lerr = rex.session.new_layer{
    bounds = { 0.04, 0.04, 0.92, 0.92 },
    focus = true,
    layout = rex.layout.block{
      flavor = shell,
      label = "worker-review",
      options = {
        cwd = seat,
        command = { "tuicr", "-r", "main@origin..@", "-w", "--no-update-check" },
        exit = { on_completion = false },
      },
    },
  }
  if layer == nil then error(lerr, 0) end
  return layer
end

-- Show the worker review for one seat against a layer that may already be open:
-- the same seat closes it, another seat is closed and replaced. The open
-- layer's block runs in its seat directory, so the view says which seat it
-- shows without remembering the last review.
local function toggle_worker_review(ctx, seat_dir)
  local layer, block = find_floating("worker-review")
  if layer ~= nil then
    local open_dir = block_cwd(block)
    if open_dir ~= nil and open_dir == seat_dir then
      close_floating(layer)
      return
    end
    close_floating(layer)
  end
  return open_worker_review(ctx, seat_dir)
end

-- One shortcut for a new orchestration task: the TUI plugin opens a new
-- orchestrator conversation as a tab at the primary. The Rex ctrl+alt+n action
-- is gone; ctrl+alt+t still opens a plain Rex shell.

rex.action{
  name = "review_task",
  title = "Review task",
  run = function(ctx)
    local root, err = active_root(ctx)
    if root == nil then error(err, 0) end

    -- Resolve the seat this press reviews. A focused seat pane (the review
    -- itself, a worker popup or a seat terminal) names its own seat. An
    -- orchestrator tab at the primary names its workers through the OpenCode
    -- session in its block's OSC 7577 record: one worker opens directly,
    -- several prompt, none says so.
    local _, seat_dir = seat_at(root)
    if seat_dir == nil and is_primary(root) then
      local sid = focused_session(ctx)
      if sid ~= nil then
        local workers, lerr = orchestrator_workers(sid)
        if workers == nil then
          flash(ctx, lerr)
          return
        end
        if #workers == 0 then
          flash(ctx, "No workers to review for this orchestrator")
          return
        end
        local worker = workers[1]
        if #workers > 1 then
          local chosen = pick_orchestrator_worker(workers)
          worker = nil
          for _, candidate in ipairs(workers) do
            if candidate.id == chosen then worker = candidate end
          end
          if worker == nil then return end
        end
        seat_dir = seat_base() .. "/ws-" .. worker.id
      end
    end
    if seat_dir ~= nil then
      return toggle_worker_review(ctx, seat_dir)
    end

    local open = find_floating("review-diff")
    if open ~= nil then
      close_floating(open)
      return
    end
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
      if is_primary(root) then
        -- A plain terminal at the primary has no session to name workers:
        -- list every worker and pick one.
        local ws, perr = pick_worker()
        if ws == nil then
          if perr ~= nil then flash(ctx, perr) end
          return
        end
        return toggle_worker_review(ctx, seat_base() .. "/ws-" .. ws)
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
    -- One block for the same reason as the worker review: the diff keeps the
    -- width and ctrl+alt+p opens the packet over it on demand.
    local layer, lerr = rex.session.new_layer{
      bounds = { 0.04, 0.04, 0.92, 0.92 },
      focus = true,
      layout = rex.layout.block{
        flavor = shell,
        label = "review-diff",
        options = {
          cwd = root,
          command = { "tuicr", "-r", "main@origin..@", "-w", "--no-update-check" },
          exit = { on_completion = false },
        },
      },
    }
    if layer == nil then error(lerr, 0) end
    return layer
  end,
}

-- The review packet on demand. The layer carries a unique label because the
-- manual review's block used to be `review-packet`, and find_floating matches
-- block labels: reusing it would close the whole manual review layer instead
-- of the popup.
rex.action{
  name = "review_packet",
  title = "Review packet",
  run = function(ctx)
    local open = find_floating("review-packet-popup")
    if open ~= nil then
      close_floating(open)
      return
    end
    local dir, err = packet_dir(ctx)
    if dir == nil then
      if err ~= nil then flash(ctx, err) end
      return
    end
    local packet = rex.exec.session(
      { "test", "-f", "REVIEW.md" },
      { cwd = dir, timeout = 5 })
    if packet == nil or not packet.ok then return flash(ctx, "Run /review first") end
    local layer, lerr = rex.session.new_layer{
      bounds = { 0.10, 0.08, 0.80, 0.84 },
      focus = true,
      layout = rex.layout.block{
        flavor = shell,
        label = "review-packet-popup",
        options = {
          cwd = dir,
          command = { "rdxt", "REVIEW.md" },
          exit = { on_completion = false },
        },
      },
    }
    if layer == nil then error(lerr, 0) end
    return layer
  end,
}

-- The human's approve decision. It wakes the orchestrator named in the seat's
-- owner marker and never tells the worker directly: the orchestrator relays
-- "land it", so the landing path stays serialized and reviewed.
rex.action{
  name = "review_approve",
  title = "Review: approve",
  run = function(ctx)
    local ws, dir, err = review_seat(ctx, false)
    if ws == nil then return flash(ctx, err or "Focus the worker review pane first") end
    local owner = rex.exec.session(
      { "test", "-f", seat_base() .. "/" .. ws .. ".owner" },
      { cwd = dir, timeout = 5 })
    if owner == nil or not owner.ok then
      return flash(ctx, "No owner marker for " .. ws .. "; decisions need an orchestrated seat")
    end
    local slug, files, reviewed, comments, rerr = active_review(dir)
    if slug == nil then return flash(ctx, rerr) end
    local choice = rex.ui.pick{
      title = "Approve " .. ws .. "? " .. reviewed .. "/" .. files .. " files reviewed, " .. comments .. " comments",
      items = {
        {
          id = "approve",
          title = "Approve and land",
          subtitle = "Wakes the orchestrator; it tells the worker to land the change",
        },
        { id = "cancel", title = "Cancel" },
      },
    }
    if choice ~= "approve" then return end
    local text = "The human pressed Approve in the tuicr review pane for " .. ws
      .. " (session " .. slug .. "). This is the human's decision; do not re-review."
      .. " Relay 'land it' to the worker."
    if wake_orchestrator(ctx, dir, ws, text) then
      flash(ctx, "Approval queued for " .. ws)
    end
  end,
}

-- The human's follow-up decision. The reason is persisted as a review-level
-- note so the worker can read it in tuicr after the pane reloads, and the
-- orchestrator is told explicitly not to push.
rex.action{
  name = "review_followup",
  title = "Review: follow-up",
  run = function(ctx)
    local ws, dir, err = review_seat(ctx, false)
    if ws == nil then return flash(ctx, err or "Focus the worker review pane first") end
    local owner = rex.exec.session(
      { "test", "-f", seat_base() .. "/" .. ws .. ".owner" },
      { cwd = dir, timeout = 5 })
    if owner == nil or not owner.ok then
      return flash(ctx, "No owner marker for " .. ws .. "; decisions need an orchestrated seat")
    end
    local slug, _, _, _, rerr = active_review(dir)
    if slug == nil then return flash(ctx, rerr) end
    local reason = rex.ui.input{
      title = "Follow-up for " .. ws,
      placeholder = "Reason; leave empty to use the tuicr comments",
      confirm = "Send follow-up",
    }
    if reason == nil then return end
    reason = reason:gsub("^%s+", ""):gsub("%s+$", "")
    local total, matching = review_comment_counts(dir, slug, reason)
    if total == nil then return flash(ctx, "Cannot read the tuicr comments") end
    if reason ~= "" and matching == 0 then
      local add = rex.exec.session(
        { "tuicr", "review", "add", "--repo", dir, "--session", slug,
          "--type", "note", "--username", "human", reason },
        { cwd = dir, timeout = 15 })
      if add == nil or not add.ok then
        return flash(ctx, "Cannot save the follow-up note: " .. first_line(add, "tuicr failed"))
      end
    end
    if reason == "" and total == 0 then return flash(ctx, "No comments or reason to send") end
    local text = "The human requested a follow-up for " .. ws .. " (session " .. slug .. "). Do not push."
      .. " Read the comments and tell the worker to address them, re-run /review, and stop."
    if wake_orchestrator(ctx, dir, ws, text) then
      flash(ctx, "Follow-up queued for " .. ws)
    end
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
    local dir = seat_base() .. "/ws-" .. workspace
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
          -- A TUI whose route is a session admits that session into the
          -- durable, cross-client tab store while tabs are on, which would draw
          -- the worker in the orchestrator's vertical strip. Disabling tabs for
          -- this process only keeps the worker in the floating layer; the
          -- orchestrator's own TUI keeps its tabs.
          command = {
            "env",
            'OPENCODE_CLI_CONFIG_CONTENT={"tabs":{"enabled":false}}',
            "opencode",
            "--session",
            session,
          },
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

-- The review pane's decision surface: p opens the packet, a approves, and f
-- requests a follow-up. Plannotator's Annotate find moves to ctrl+alt+s so the
-- follow-up chord keeps the muscle memory and the two never collide.
rex.bind("ctrl+alt+p", "review_packet")
rex.bind("ctrl+alt+a", "review_approve")
rex.bind("ctrl+alt+f", "review_followup")

-- Conversations start in the TUI; this opens a plain Rex shell in the current
-- session for commands or a manual TUI.
rex.bind("ctrl+alt+t", "client.tab.new")

-- A bare ? is typing, not the Rex help menu. Send it to the terminal; the
-- help and command palette stay on the prefix (ctrl+b shift+/).
rex.bind("shift+/", "pane.send_key", { key = "?" })
