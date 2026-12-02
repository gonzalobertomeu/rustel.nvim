-- Highlights mini-notation tokens in the buffer while their events sound (like strudel.cc).
--
-- When a score is installed, rustel's `ui_layout.mini_locations` (absolute byte ranges into the file) are
-- turned into tracking extmarks, so they follow the user's edits. Each `ui_events` event names the ranges it
-- came from (`context`) and when it will be heard (`target_time` vs `device_time`); a single frame timer
-- adds and removes the highlight extmarks at the right moment.
local M = {}

local uv = vim.uv
local ns_track = vim.api.nvim_create_namespace("rustel_track")
local ns_hl = vim.api.nvim_create_namespace("rustel_active")
M.ns_track = ns_track
M.ns_hl = ns_hl

local FRAME_MS = 16
local MAX_ACTIVE = 400

local track = { buf = nil, rev = nil, ids = {} } -- ids: "from:to" -> { id = tracking extmark, text = token }
local queue = {} -- { start = ns, stop = ns, ranges = { {from, to}, ... } }
local active = {} -- { stop = ns, id = highlight extmark id }
local timer
local enabled -- nil = follow config

local function cfg()
  return require("rustel").config.highlight
end

function M.enabled()
  if enabled == nil then
    return cfg().enabled
  end
  return enabled
end

function M.define_hl()
  vim.api.nvim_set_hl(0, "RustelActive", { default = true, link = "IncSearch" })
end

-- absolute byte offset -> 0-based row/col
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

local function clear_hl()
  if track.buf and vim.api.nvim_buf_is_valid(track.buf) then
    vim.api.nvim_buf_clear_namespace(track.buf, ns_hl, 0, -1)
  end
  active = {}
  queue = {}
end

function M.reset()
  if timer then
    timer:stop()
  end
  clear_hl()
  if track.buf and vim.api.nvim_buf_is_valid(track.buf) then
    vim.api.nvim_buf_clear_namespace(track.buf, ns_track, 0, -1)
  end
  track = { buf = nil, rev = nil, ids = {} }
end

function M.tracked_revision()
  return track.rev
end

-- Places tracking extmarks for a freshly installed score. `text` must be exactly the file content rustel
-- loaded (revision `rev`) and the buffer must still hold that same text.
function M.track(buf, text, locations, rev)
  if track.buf == buf and track.rev == rev then
    return -- same score (e.g. a control command re-sent the layout); marks already follow the edits
  end
  M.reset()
  local lines = vim.split(text, "\n", { plain = true })
  local ids = {}
  for _, loc in ipairs(locations or {}) do
    local r1, c1 = byte_to_pos(lines, loc[1])
    local r2, c2 = byte_to_pos(lines, loc[2])
    local ok, id = pcall(vim.api.nvim_buf_set_extmark, buf, ns_track, r1, c1, {
      end_row = r2,
      end_col = c2,
      right_gravity = true, -- text typed right before the token stays outside it
      end_right_gravity = false, -- text typed right after the token stays outside it
    })
    if ok then
      ids[loc[1] .. ":" .. loc[2]] = { id = id, text = text:sub(loc[1] + 1, loc[2]) }
    end
  end
  track = { buf = buf, rev = rev, ids = ids }
end

-- The playing text is no longer known to match the buffer: stop highlighting until the next good reload.
function M.untrack()
  M.reset()
end

local function tick()
  local buf = track.buf
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    return M.reset()
  end
  local now = uv.hrtime()
  local hl_group = cfg().hl_group

  local still = {}
  for _, a in ipairs(active) do
    if a.stop <= now then
      pcall(vim.api.nvim_buf_del_extmark, buf, ns_hl, a.id)
    else
      still[#still + 1] = a
    end
  end
  active = still

  local pending = {}
  for _, q in ipairs(queue) do
    if q.start > now then
      pending[#pending + 1] = q
    elseif q.stop > now and #active < MAX_ACTIVE then
      for _, rng in ipairs(q.ranges) do
        local tok = track.ids[rng[1] .. ":" .. rng[2]]
        local m = tok and vim.api.nvim_buf_get_extmark_by_id(buf, ns_track, tok.id, { details = true })
        local d = m and m[3]
        -- only if the token is still there, unchanged (it may have been edited or deleted since)
        local ok_text, cur = false, nil
        if d and d.end_row then
          ok_text, cur = pcall(vim.api.nvim_buf_get_text, buf, m[1], m[2], d.end_row, d.end_col, {})
        end
        if ok_text and table.concat(cur, "\n") == tok.text then
          local ok, hid = pcall(vim.api.nvim_buf_set_extmark, buf, ns_hl, m[1], m[2], {
            end_row = d.end_row,
            end_col = d.end_col,
            hl_group = hl_group,
            priority = 250,
          })
          if ok then
            active[#active + 1] = { stop = q.stop, id = hid }
          end
        end
      end
    end
  end
  queue = pending

  if #queue == 0 and #active == 0 and timer then
    timer:stop()
  end
end

local function ensure_timer()
  timer = timer or assert(uv.new_timer())
  if not timer:is_active() then
    timer:start(0, FRAME_MS, vim.schedule_wrap(tick))
  end
end

-- one `ui_events` batch from rustel
function M.on_events(batch)
  if not M.enabled() or not track.buf or batch.source_revision ~= track.rev then
    return
  end
  if vim.fn.bufwinid(track.buf) == -1 then
    return -- not visible: nothing to draw
  end
  local c = cfg()
  local now = uv.hrtime()
  local added = false
  for _, ev in ipairs(batch.events or {}) do
    if ev.context and #ev.context > 0 and ev.target_time and batch.device_time then
      local delay_ns = ((ev.target_time - batch.device_time) * 1e3 + c.latency_ms) * 1e6
      local dur_ms = math.min(math.max((ev.duration_seconds or 0.1) * 1e3, c.min_duration_ms), c.max_duration_ms)
      queue[#queue + 1] = { start = now + delay_ns, stop = now + delay_ns + dur_ms * 1e6, ranges = ev.context }
      added = true
    end
  end
  if added then
    ensure_timer()
  end
end

function M.set_enabled(on)
  enabled = on
  if not on then
    if timer then
      timer:stop()
    end
    clear_hl()
  end
end

function M.toggle()
  M.set_enabled(not M.enabled())
  return M.enabled()
end

return M
