-- Controla un proceso `rustel play <file> --watch --ui-events` como job de Neovim.
-- stdout: NDJSON (ui_layout, ui_events, ui_control_ack); stderr: NDJSON de estado (live, reload, live_error...).
-- stdin: órdenes {"ui_control": {...}}. Evaluar = escribir el archivo (rustel lo vigila).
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
    file = nil, -- archivo que rustel está vigilando
    bufnr = nil, -- buffer que lo alimenta
    scratch = false, -- true si el buffer no tiene archivo y usamos uno temporal
    started = false, -- rustel emitió live:started (el watcher está armado)
    playing = false, -- hay un score válido sonando (generation >= 1)
    pending = false, -- hubo un eval antes de arrancar; reenviar al arrancar
    stopping = false,
    generation = 0,
    cycle = nil,
    cps = nil,
    last_error = nil, -- error de la última evaluación (si falló, sigue lo anterior)
    lanes = {}, -- de ui_layout: { id, label, line (base 1) }
    muted = {}, -- [lane id] = true (rustel lo mantiene entre recargas)
    solo = nil, -- lane id en solo
    req = 0,
  }
end

local state = fresh_state()
local log = {}
local last_status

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

-- jobstart entrega trozos; el primer elemento continúa la línea anterior y el último puede estar incompleto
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
-- estado / statusline
---------------------------------------------------------------------------

function M.running()
  return state.job ~= nil
end

function M.state()
  return vim.deepcopy(state)
end

-- "starting" | "error" (nada sonando) | "warn" (suena lo anterior, último eval falló) | "playing" | nil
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

-- refresca la statusline solo cuando cambia el texto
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
-- diagnósticos
---------------------------------------------------------------------------

-- offset absoluto en bytes (como los da rustel) -> fila/columna base 0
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

-- Marca en el buffer el error con el que rustel rechazó el código.
-- El "line N" del mensaje apunta al final de la sentencia, así que se refina con `rustel check --json`,
-- que da rangos exactos (offsets en bytes).
local function set_error_diagnostic(bufnr, file, msg)
  if not (bufnr and vim.api.nvim_buf_is_valid(bufnr)) then
    return
  end
  local prefix = state.playing and "rustel rechazó el código (sigue lo anterior): " or "rustel: no suena nada: "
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

  vim.system({ require("rustel").bin(), "check", file, "--json" }, { text = true }, vim.schedule_wrap(function(res)
    if state.last_error ~= msg or state.bufnr ~= bufnr then
      return -- ya se corrigió o cambió de buffer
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
  end))
end

local function report_error(msg)
  msg = tostring(msg or "error desconocido")
  state.last_error = msg
  set_error_diagnostic(state.bufnr, state.file, msg)
  if cfg().notify_errors then
    local what = state.playing and "✗ recarga rechazada (sigue lo anterior)" or "✗ el código tiene errores, no suena nada"
    notify(what .. ":\n" .. msg, vim.log.levels.WARN)
  end
  status_changed()
end

---------------------------------------------------------------------------
-- marcas de lanes (mute / solo) al final de la línea de cada lane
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
    vim.api.nvim_echo({ { "rustel: ↻ recargado (gen " .. (gen or state.generation) .. ")", "MoreMsg" } }, false, {})
  else
    notify("▶ sonando " .. vim.fn.fnamemodify(state.file, ":t"))
  end
  status_changed()
end

---------------------------------------------------------------------------
-- salida del proceso
---------------------------------------------------------------------------

local function on_stderr(line)
  local d = decode(line)
  if d and d.live_recovered then
    return -- rustel lo repite cada ~0.5 s cuando no hay score; ruido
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
      -- generation 0 = arrancó pero el código inicial no evaluó (llegará un live_error)
      if (d.live.generation or 0) >= 1 then
        mark_playing()
      end
      status_changed()
    end
  elseif d.live_error then
    report_error(d.live_error.message)
  elseif d.reload then
    -- "installed" es la única señal fiable de recarga buena: las órdenes de control
    -- (mute, solo, tempo, restart) también suben `generation` en ui_layout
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
    return -- demasiado frecuente para el log
  end
  add_log("out ", line)
  if d.ui_layout then
    state.generation = math.max(state.generation, d.ui_layout.generation or 0)
    state.lanes = d.ui_layout.lanes or {}
    refresh_lane_marks()
  elseif d.ui_control_ack and d.ui_control_ack.accepted == false then
    notify("orden rechazada: " .. tostring(d.ui_control_ack.message or d.ui_control_ack.request), vim.log.levels.WARN)
  end
end

local function on_exit(job, code)
  if state.job ~= job then
    return
  end
  local was_started, err, stopping = state.started, state.last_error, state.stopping
  clear_diagnostics(state.bufnr)
  clear_lane_marks(state.bufnr)
  state = fresh_state()
  status_changed()
  if stopping then
    notify("■ detenido")
  elseif not was_started then
    notify("rustel no pudo arrancar (código " .. code .. ")" .. (err and (":\n" .. err) or "") .. "\n:RustelLog para detalles",
      vim.log.levels.ERROR)
  elseif not NORMAL_EXIT[code] then
    notify("rustel terminó con código " .. code .. "\n:RustelLog para detalles", vim.log.levels.ERROR)
  else
    notify("■ detenido")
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

-- deja en disco el contenido actual del buffer; devuelve el archivo y si es temporal
local function sync_buffer(bufnr)
  local name = vim.api.nvim_buf_get_name(bufnr)
  if name ~= "" and vim.bo[bufnr].buftype == "" then
    vim.api.nvim_buf_call(bufnr, function()
      vim.cmd("silent write")
    end)
    return vim.fn.fnamemodify(name, ":p"), false
  end
  local path = scratch_path(bufnr)
  vim.fn.writefile(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), path)
  return path, true
end

-- vuelve a escribir el buffer en curso para que el watcher (recién armado) lo recargue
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
    notify("no pude guardar el buffer: " .. tostring(file), vim.log.levels.ERROR)
    return
  end

  local args = { require("rustel").bin(), "play", file, "--watch", "--ui-events", "--no-update-check" }
  vim.list_extend(args, cfg().play_args or {})
  add_log("--- ", table.concat(args, " "))

  local job = vim.fn.jobstart(args, {
    cwd = vim.fn.fnamemodify(file, ":h"),
    on_stdout = line_reader(on_stdout),
    on_stderr = line_reader(on_stderr),
    on_exit = function(j, code) on_exit(j, code) end,
  })
  if job <= 0 then
    notify("no pude ejecutar rustel (" .. args[1] .. ")", vim.log.levels.ERROR)
    return
  end
  state.job, state.file, state.bufnr, state.scratch = job, file, bufnr, scratch
  notify("arrancando " .. vim.fn.fnamemodify(file, ":t") .. "…")
  status_changed()
end

function M.eval(bufnr)
  bufnr = (bufnr == nil or bufnr == 0) and vim.api.nvim_get_current_buf() or bufnr
  if not state.job or state.bufnr ~= bufnr then
    return M.play(bufnr)
  end
  sync_buffer(bufnr)
  if not state.started then
    state.pending = true -- el watcher aún no está armado; se reenvía al arrancar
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
-- control en vivo: tempo, transport, lanes
---------------------------------------------------------------------------

local function require_live()
  if not (state.job and state.started) then
    notify("rustel no está sonando", vim.log.levels.WARN)
    return false
  end
  return true
end

function M.current_bpm()
  return state.cps and math.floor(state.cps * 240 + 0.5) or nil
end

-- bpm absoluto ("128") o relativo ("+5", "-10")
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
      notify("todavía no sé el tempo actual", vim.log.levels.WARN)
      return
    end
    bpm = cur + (sign == "+" and 1 or -1) * tonumber(delta)
  else
    bpm = tonumber(arg)
  end
  if not bpm or bpm < 10 or bpm > 999 then
    notify("tempo inválido: " .. arg .. " (usa p.ej. 128, +5, -10)", vim.log.levels.WARN)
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

-- arg: nil = lane bajo el cursor, número = id, texto = label
local function resolve_lane(arg)
  if #state.lanes == 0 then
    notify("el score no tiene lanes (usa `$:` o `nombre:` para separar patrones)", vim.log.levels.WARN)
    return nil
  end
  if arg == nil or arg == "" then
    if vim.api.nvim_get_current_buf() ~= state.bufnr then
      notify("el cursor no está en el buffer que suena; indica la lane", vim.log.levels.WARN)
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
  notify("no existe la lane " .. tostring(arg), vim.log.levels.WARN)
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
  vim.api.nvim_echo({ { "rustel: " .. lane_name(id) .. (muted and " muteada" or " suena"), "MoreMsg" } }, false, {})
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
  vim.api.nvim_echo({ { "rustel: " .. (state.solo and ("solo " .. lane_name(id)) or "sin solo"), "MoreMsg" } }, false, {})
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

-- guarda el buffer y devuelve el archivo que lo representa (para export, etc.)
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
  vim.cmd("botright new")
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.api.nvim_buf_set_name(buf, "rustel://log")
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, #log > 0 and log or { "(log vacío)" })
  vim.bo[buf].modifiable = false
  vim.cmd("normal! G")
end

return M
