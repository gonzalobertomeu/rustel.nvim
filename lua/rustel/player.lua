-- Drives a `rustel play <file> --watch --ui-events` process as a Neovim job.
-- stdout: NDJSON (ui_layout, ui_events, ui_control_ack); stderr: NDJSON status (live, reload, live_error...).
-- stdin: {"ui_control": {...}} commands. Evaluating = writing the file (rustel watches it).
-- See docs/PROTOCOL.md for the details this relies on.
local M = {}

local LOG_MAX = 2000
local NORMAL_EXIT = { [0] = true, [1] = true, [130] = true, [143] = true }
local ns = vim.api.nvim_create_namespace("rustel")
local ns_lanes = vim.api.nvim_create_namespace("rustel_lanes")
M.ns = ns
M.ns_lanes = ns_lanes

local function fresh_state()
  return {
    job = nil,
    file = nil, -- file rustel is watching
    bufnr = nil, -- buffer that feeds it
    scratch = false, -- true when the buffer has no file and we use a temp one
    started = false, -- rustel emitted live:started (the watcher is armed)
    playing = false, -- a valid score is playing (generation >= 1)
    pending = false, -- an eval happened during startup; resend once started
    stopping = false,
    generation = 0,
    cycle = nil,
    cps = nil,
    last_error = nil, -- error of the last evaluation (the previous score keeps playing)
    lanes = {}, -- from ui_layout: { id, label, line (1-based) }
    muted = {}, -- [lane id] = true (rustel keeps it across reloads)
    solo = nil, -- soloed lane id
    req = 0,
  }
end

local state = fresh_state()
local log = {}
local last_status
local hl = require("rustel.highlight")

-- What we wrote to disk, keyed by its sha256 (= rustel's `source_revision`), with the buffer's
-- changedtick at that moment. Lets us map a `ui_layout` back to the exact buffer text it came from.
local snapshots, snapshot_order = {}, {}
local SNAPSHOTS_MAX = 8

local function read_file(path)
  local fd = vim.uv.fs_open(path, "r", 438)
  if not fd then
    return nil
  end
  local stat = vim.uv.fs_fstat(fd)
  local data = stat and vim.uv.fs_read(fd, stat.size, 0)
  vim.uv.fs_close(fd)
  return data
end

local function remember_snapshot(bufnr, file)
  local data = read_file(file)
  if not data then
    return
  end
  local rev = vim.fn.sha256(data)
  if not snapshots[rev] then
    snapshot_order[#snapshot_order + 1] = rev
    if #snapshot_order > SNAPSHOTS_MAX then
      snapshots[table.remove(snapshot_order, 1)] = nil
    end
  end
  snapshots[rev] = { text = data, tick = vim.api.nvim_buf_get_changedtick(bufnr) }
end

local function forget_snapshots()
  snapshots, snapshot_order = {}, {}
end

-- a new layout: (re)place the tracking marks if the buffer still holds exactly that text
local function on_layout(layout)
  local buf, rev = state.bufnr, layout.source_revision
  if not (buf and vim.api.nvim_buf_is_valid(buf) and rev) or rev == hl.tracked_revision() then
    return
  end
  local snap = snapshots[rev]
  if snap and vim.api.nvim_buf_get_changedtick(buf) == snap.tick then
    hl.track(buf, snap.text, layout.mini_locations, rev)
  else
    hl.untrack() -- edited since: positions unknown until the next good reload
  end
end

local function cfg()
  return require("rustel").config
end

local function notify(msg, level)
  vim.notify(msg, level or vim.log.levels.INFO, { title = "rustel" })
end

local function add_log(prefix, line)
  log[#log + 1] = prefix .. line
  if #log > LOG_MAX then
    table.remove(log, 1)
  end
end

local function decode(line)
  local ok, d = pcall(vim.json.decode, line)
  if ok and type(d) == "table" then
    return d
  end
end

-- jobstart delivers chunks: the first item continues the previous line and the last one may be partial
local function line_reader(cb)
  local partial = ""
  return function(_, data)
    if not data then
      return
    end
    data[1] = partial .. data[1]
    partial = table.remove(data)
    for _, l in ipairs(data) do
      if l ~= "" then
        cb(l)
      end
    end
  end
end

---------------------------------------------------------------------------
-- state / statusline
---------------------------------------------------------------------------

function M.running()
  return state.job ~= nil
end

function M.state()
  return vim.deepcopy(state)
end

-- "starting" | "error" (nothing playing) | "warn" (previous score playing, last eval failed) | "playing" | nil
function M.status_kind()
  if not state.job then
    return nil
  elseif not state.started then
    return "starting"
  elseif not state.playing then
    return "error"
  elseif state.last_error then
    return "warn"
  end
  return "playing"
end

function M.status_text()
  local kind = M.status_kind()
  if not kind then
    return ""
  elseif kind == "starting" then
    return "♪ …"
  elseif kind == "error" then
    return "♪ ✗"
  end
  local s = "♪ " .. math.max(0, math.floor(state.cycle or 0))
  if state.cps then
    s = s .. " · " .. math.floor(state.cps * 240 + 0.5) .. "bpm"
  end
  local n_muted = vim.tbl_count(state.muted)
  if state.solo then
    s = s .. " ◉"
  end
  if n_muted > 0 then
    s = s .. " ⊘" .. n_muted
  end
  if kind == "warn" then
    s = s .. " ✗"
  end
  return s
end

-- refresh the statusline only when the text changes
local function status_changed()
  local s = M.status_text()
  if s == last_status then
    return
  end
  last_status = s
  local ok, lualine = pcall(require, "lualine")
  if ok and lualine.refresh then
    pcall(lualine.refresh, { place = { "statusline" } })
  else
    vim.cmd("redrawstatus")
  end
end

---------------------------------------------------------------------------
-- diagnostics
---------------------------------------------------------------------------

-- absolute byte offset (as rustel reports them) -> 0-based row/col
local function byte_to_pos(lines, off)
  for i, l in ipairs(lines) do
    local len = #l + 1
    if off < len then
      return i - 1, off
    end
    off = off - len
  end
  return math.max(#lines - 1, 0), 0
end
M._byte_to_pos = byte_to_pos

local function clear_diagnostics(bufnr)
  if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
    vim.diagnostic.reset(ns, bufnr)
  end
end

local CHECK_PRIORITY = { syntax = 1, value = 2 }

-- Marks the error rustel rejected the code with.
-- The message's "line N" points at the end of the statement, so it is refined with `rustel check --json`,
-- which reports exact ranges (byte offsets).
local function set_error_diagnostic(bufnr, file, msg)
  if not (bufnr and vim.api.nvim_buf_is_valid(bufnr)) then
    return
  end
  local prefix = state.playing and "rustel rejected the code (previous score keeps playing): "
    or "rustel: nothing is playing: "
  local function apply(lnum, col, end_lnum, end_col)
    if not vim.api.nvim_buf_is_valid(bufnr) then
      return
    end
    local last = math.max(vim.api.nvim_buf_line_count(bufnr) - 1, 0)
    lnum = math.min(lnum, last)
    vim.diagnostic.set(ns, bufnr, {
      {
        lnum = lnum,
        col = col or 0,
        end_lnum = end_lnum and math.min(end_lnum, last) or nil,
        end_col = end_col,
        severity = vim.diagnostic.severity.ERROR,
        source = "rustel",
        message = prefix .. msg,
      },
    })
  end

  local line = tonumber(msg:match("line (%d+)"))
  apply(line and line - 1 or 0)

  vim.system(
    { require("rustel").bin(), "check", file, "--json" },
    { text = true },
    vim.schedule_wrap(function(res)
      if state.last_error ~= msg or state.bufnr ~= bufnr then
        return -- already fixed, or another buffer is playing
      end
      local best
      for l in (res.stdout or ""):gmatch("[^\n]+") do
        local d = decode(l)
        local c = d and d.check
        if c and c.from and c.to then
          local prio = CHECK_PRIORITY[c.level] or 3
          if not best or prio < best.prio then
            best = { prio = prio, from = c.from, to = c.to }
          end
        end
      end
      if best then
        local ok, lines = pcall(vim.fn.readfile, file)
        if ok then
          local r1, c1 = byte_to_pos(lines, best.from)
          local r2, c2 = byte_to_pos(lines, best.to)
          apply(r1, c1, r2, c2)
        end
      end
    end)
  )
end

local function report_error(msg)
  msg = tostring(msg or "unknown error")
  state.last_error = msg
  set_error_diagnostic(state.bufnr, state.file, msg)
  if cfg().notify_errors then
    local what = state.playing and "✗ reload rejected (previous score keeps playing)"
      or "✗ the code has errors, nothing is playing"
    notify(what .. ":\n" .. msg, vim.log.levels.WARN)
  end
  status_changed()
end

---------------------------------------------------------------------------
-- lane marks (mute / solo) at the end of each lane's line
---------------------------------------------------------------------------

local function clear_lane_marks(bufnr)
  if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_buf_clear_namespace(bufnr, ns_lanes, 0, -1)
  end
end

local function refresh_lane_marks()
  local buf = state.bufnr
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    return
  end
  vim.api.nvim_buf_clear_namespace(buf, ns_lanes, 0, -1)
  local last = vim.api.nvim_buf_line_count(buf) - 1
  for _, lane in ipairs(state.lanes) do
    local chunks = {}
    if state.solo == lane.id then
      chunks[#chunks + 1] = { " ◉ solo", "DiagnosticOk" }
    end
    if state.muted[lane.id] then
      chunks[#chunks + 1] = { " ⊘ mute", "DiagnosticWarn" }
    end
    if #chunks > 0 and lane.line then
      vim.api.nvim_buf_set_extmark(buf, ns_lanes, math.min(lane.line - 1, last), 0, {
        virt_text = chunks,
        virt_text_pos = "eol",
      })
    end
  end
end

local function mark_playing(gen)
  local was_playing = state.playing
  state.playing = true
  state.last_error = nil
  clear_diagnostics(state.bufnr)
  if was_playing then
    vim.api.nvim_echo({ { "rustel: ↻ reloaded (gen " .. (gen or state.generation) .. ")", "MoreMsg" } }, false, {})
  else
    notify("▶ playing " .. vim.fn.fnamemodify(state.file, ":t"))
  end
  status_changed()
end

---------------------------------------------------------------------------
-- process output
---------------------------------------------------------------------------

local function on_stderr(line)
  local d = decode(line)
  if d and d.live_recovered then
    return -- repeated every ~0.5 s while there is no score; noise
  end
  add_log("err ", line)
  if not d then
    return
  end
  if d.live then
    if d.live.status == "started" and not state.started then
      state.started = true
      if state.pending then
        state.pending = false
        M._resync()
      end
      -- generation 0 = started, but the initial code failed (a live_error follows)
      if (d.live.generation or 0) >= 1 then
        mark_playing()
      end
      status_changed()
    end
  elseif d.live_error then
    report_error(d.live_error.message)
  elseif d.reload then
    -- "installed" is the only reliable signal of a good reload: control commands
    -- (mute, solo, tempo, restart) also bump `generation` in ui_layout
    if d.reload.status == "installed" then
      mark_playing(d.reload.generation_after)
    elseif d.reload.status == "rejected" then
      report_error(d.reload.message)
    end
  end
end

local function on_stdout(line)
  local d = decode(line)
  if not d then
    add_log("out ", line)
    return
  end
  if d.ui_events then
    state.cycle = d.ui_events.cycle
    state.cps = d.ui_events.cps
    status_changed()
    hl.on_events(d.ui_events)
    return -- too frequent for the log
  end
  add_log("out ", line)
  if d.ui_layout then
    state.generation = math.max(state.generation, d.ui_layout.generation or 0)
    state.lanes = d.ui_layout.lanes or {}
    refresh_lane_marks()
    on_layout(d.ui_layout)
  elseif d.ui_control_ack and d.ui_control_ack.accepted == false then
    notify("command rejected: " .. tostring(d.ui_control_ack.message or d.ui_control_ack.request), vim.log.levels.WARN)
  end
end

local function on_exit(job, code)
  if state.job ~= job then
    return
  end
  local was_started, err, stopping = state.started, state.last_error, state.stopping
  clear_diagnostics(state.bufnr)
  clear_lane_marks(state.bufnr)
  hl.reset()
  forget_snapshots()
  state = fresh_state()
  status_changed()
  if stopping then
    notify("■ stopped")
  elseif not was_started then
    notify(
      "rustel failed to start (exit code "
        .. code
        .. ")"
        .. (err and (":\n" .. err) or "")
        .. "\n:RustelLog for details",
      vim.log.levels.ERROR
    )
  elseif not NORMAL_EXIT[code] then
    notify("rustel exited with code " .. code .. "\n:RustelLog for details", vim.log.levels.ERROR)
  else
    notify("■ stopped")
  end
end

---------------------------------------------------------------------------
-- control
---------------------------------------------------------------------------

local function scratch_path(bufnr)
  local dir = vim.fn.stdpath("cache") .. "/rustel"
  vim.fn.mkdir(dir, "p")
  return dir .. "/scratch-" .. bufnr .. ".strudel"
end

-- puts the buffer's current content on disk; returns the file and whether it is a temp file
local function sync_buffer(bufnr)
  local name = vim.api.nvim_buf_get_name(bufnr)
  if name ~= "" and vim.bo[bufnr].buftype == "" then
    vim.api.nvim_buf_call(bufnr, function()
      vim.cmd("silent write")
    end)
    local file = vim.fn.fnamemodify(name, ":p")
    remember_snapshot(bufnr, file)
    return file, false
  end
  local path = scratch_path(bufnr)
  vim.fn.writefile(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), path)
  remember_snapshot(bufnr, path)
  return path, true
end

-- rewrites the playing buffer so the (just armed) watcher reloads it
function M._resync()
  if state.bufnr and vim.api.nvim_buf_is_valid(state.bufnr) then
    pcall(sync_buffer, state.bufnr)
  end
end

local function kill()
  if state.job then
    local job = state.job
    state.job = nil
    vim.fn.jobstop(job)
  end
  clear_diagnostics(state.bufnr)
  clear_lane_marks(state.bufnr)
  hl.reset()
  forget_snapshots()
  state = fresh_state()
  status_changed()
end

function M.send(control)
  if not state.job then
    return false
  end
  state.req = state.req + 1
  control.version = 1
  control.request = control.request or ("nvim-" .. state.req)
  vim.fn.chansend(state.job, vim.json.encode({ ui_control = control }) .. "\n")
  return true
end

function M.play(bufnr)
  bufnr = (bufnr == nil or bufnr == 0) and vim.api.nvim_get_current_buf() or bufnr
  if state.job then
    kill()
  end
  local ok, file, scratch = pcall(sync_buffer, bufnr)
  if not ok then
    notify("could not write the buffer: " .. tostring(file), vim.log.levels.ERROR)
    return
  end

  local args = { require("rustel").bin(), "play", file, "--watch", "--ui-events", "--no-update-check" }
  vim.list_extend(args, cfg().play_args or {})
  add_log("--- ", table.concat(args, " "))

  local job = vim.fn.jobstart(args, {
    cwd = vim.fn.fnamemodify(file, ":h"),
    on_stdout = line_reader(on_stdout),
    on_stderr = line_reader(on_stderr),
    on_exit = function(j, code)
      on_exit(j, code)
    end,
  })
  if job <= 0 then
    notify("could not run rustel (" .. args[1] .. ")", vim.log.levels.ERROR)
    return
  end
  state.job, state.file, state.bufnr, state.scratch = job, file, bufnr, scratch
  notify("starting " .. vim.fn.fnamemodify(file, ":t") .. "…")
  status_changed()
end

function M.eval(bufnr)
  bufnr = (bufnr == nil or bufnr == 0) and vim.api.nvim_get_current_buf() or bufnr
  if not state.job or state.bufnr ~= bufnr then
    return M.play(bufnr)
  end
  sync_buffer(bufnr)
  if not state.started then
    state.pending = true -- the watcher is not armed yet; resent once started
  end
end

function M.stop()
  if not state.job then
    return
  end
  local job = state.job
  state.stopping = true
  if state.started then
    M.send({ kind = "transport", action = "stop" })
    vim.defer_fn(function()
      if state.job == job then
        vim.fn.jobstop(job)
      end
    end, 2000)
  else
    vim.fn.jobstop(job)
  end
end

function M.toggle(bufnr)
  if state.job then
    M.stop()
  else
    M.play(bufnr)
  end
end

---------------------------------------------------------------------------
-- live control: tempo, transport, lanes
---------------------------------------------------------------------------

local function require_live()
  if not (state.job and state.started) then
    notify("rustel is not playing", vim.log.levels.WARN)
    return false
  end
  return true
end

function M.current_bpm()
  return state.cps and math.floor(state.cps * 240 + 0.5) or nil
end

-- absolute ("128") or relative ("+5", "-10") bpm
function M.tempo(arg)
  if not require_live() then
    return
  end
  arg = vim.trim(tostring(arg or ""))
  local bpm
  local sign, delta = arg:match("^([+-])(%d+%.?%d*)$")
  if sign then
    local cur = M.current_bpm()
    if not cur then
      notify("current tempo not known yet", vim.log.levels.WARN)
      return
    end
    bpm = cur + (sign == "+" and 1 or -1) * tonumber(delta)
  else
    bpm = tonumber(arg)
  end
  if not bpm or bpm < 10 or bpm > 999 then
    notify("invalid tempo: " .. arg .. " (use e.g. 128, +5, -10)", vim.log.levels.WARN)
    return
  end
  M.send({ kind = "tempo", bpm = bpm })
  vim.api.nvim_echo({ { "rustel: tempo " .. bpm .. " bpm", "MoreMsg" } }, false, {})
end

function M.restart()
  if require_live() then
    M.send({ kind = "transport", action = "restart" })
  end
end

function M.lanes()
  return vim.deepcopy(state.lanes)
end

-- arg: nil = lane under the cursor, number = id, text = label
local function resolve_lane(arg)
  if #state.lanes == 0 then
    notify("the score has no lanes (use `$:` or `name:` to split patterns)", vim.log.levels.WARN)
    return nil
  end
  if arg == nil or arg == "" then
    if vim.api.nvim_get_current_buf() ~= state.bufnr then
      notify("the cursor is not in the playing buffer; name the lane", vim.log.levels.WARN)
      return nil
    end
    local row = vim.api.nvim_win_get_cursor(0)[1]
    local best
    for _, lane in ipairs(state.lanes) do
      if lane.line and lane.line <= row and (not best or lane.line > best.line) then
        best = lane
      end
    end
    best = best or state.lanes[1]
    return best.id
  end
  local n = tonumber(arg)
  for _, lane in ipairs(state.lanes) do
    if (n and lane.id == n) or lane.label == arg then
      return lane.id
    end
  end
  notify("no such lane: " .. tostring(arg), vim.log.levels.WARN)
end

local function lane_name(id)
  for _, lane in ipairs(state.lanes) do
    if lane.id == id then
      return (lane.label ~= "" and lane.label ~= "$") and lane.label or ("#" .. id)
    end
  end
  return "#" .. id
end

function M.mute(arg)
  if not require_live() then
    return
  end
  local id = resolve_lane(arg)
  if not id then
    return
  end
  local muted = not state.muted[id]
  state.muted[id] = muted or nil
  M.send({ kind = "lane_mute", lane = id, muted = muted })
  refresh_lane_marks()
  status_changed()
  vim.api.nvim_echo({ { "rustel: " .. lane_name(id) .. (muted and " muted" or " unmuted"), "MoreMsg" } }, false, {})
end

function M.solo(arg)
  if not require_live() then
    return
  end
  local id = resolve_lane(arg)
  if not id then
    return
  end
  if state.solo == id then
    state.solo = nil
    M.send({ kind = "lane_solo", lane = vim.NIL })
  else
    state.solo = id
    M.send({ kind = "lane_solo", lane = id })
  end
  refresh_lane_marks()
  status_changed()
  vim.api.nvim_echo(
    { { "rustel: " .. (state.solo and ("solo " .. lane_name(id)) or "solo off"), "MoreMsg" } },
    false,
    {}
  )
end

function M.unmute_all()
  if not require_live() then
    return
  end
  for id in pairs(state.muted) do
    M.send({ kind = "lane_mute", lane = id, muted = false })
  end
  if state.solo then
    M.send({ kind = "lane_solo", lane = vim.NIL })
  end
  state.muted, state.solo = {}, nil
  refresh_lane_marks()
  status_changed()
end

-- writes the buffer and returns the file that backs it (for export, etc.)
function M.sync(bufnr)
  bufnr = (bufnr == nil or bufnr == 0) and vim.api.nvim_get_current_buf() or bufnr
  return sync_buffer(bufnr)
end

function M.shutdown()
  if state.job then
    vim.fn.jobstop(state.job)
  end
end

function M.show_log()
  local old = vim.fn.bufnr("rustel://log")
  if old ~= -1 then
    pcall(vim.api.nvim_buf_delete, old, { force = true })
  end
  vim.cmd("botright new")
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.api.nvim_buf_set_name(buf, "rustel://log")
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, #log > 0 and log or { "(empty log)" })
  vim.bo[buf].modifiable = false
  vim.cmd("normal! G")
end

return M
