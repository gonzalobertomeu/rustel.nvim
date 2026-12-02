-- Sample picker with live preview (`rustel samples audition --stdio`) and export.
local M = {}

local cache -- sounds from `rustel samples list --json`
local worker -- `samples audition --stdio` job
local req = 0

local function notify(msg, level)
  vim.notify(msg, level or vim.log.levels.INFO, { title = "rustel" })
end

local function bin()
  return require("rustel").bin()
end

function M.list(cb)
  if cache then
    return cb(cache)
  end
  vim.system(
    { bin(), "samples", "list", "--json", "--no-update-check" },
    { text = true },
    vim.schedule_wrap(function(res)
      local ok, d = pcall(vim.json.decode, res.stdout or "")
      if res.code ~= 0 or not ok or type(d) ~= "table" or not d.sounds then
        notify("could not list samples:\n" .. (res.stderr or ""), vim.log.levels.ERROR)
        return
      end
      cache = d.sounds
      cb(cache)
    end)
  )
end

local function ensure_worker()
  if worker then
    return worker
  end
  local job = vim.fn.jobstart({ bin(), "samples", "audition", "--stdio", "--no-update-check" }, {
    on_exit = function(j)
      if worker == j then
        worker = nil
      end
    end,
  })
  if job <= 0 then
    notify("could not start the rustel sample preview", vim.log.levels.ERROR)
    return nil
  end
  worker = job
  return job
end

function M.audition(sound, n)
  local job = ensure_worker()
  if not job then
    return
  end
  req = req + 1
  local gain = require("rustel").config.audition_gain
  vim.fn.chansend(job, vim.json.encode({
    ui_control = { version = 1, kind = "audition", sound = sound, n = n or 0, gain = gain, request = "a" .. req },
  }) .. "\n")
end

-- closing stdin ends the worker and frees the audio device
function M.stop_worker()
  local job = worker
  if not job then
    return
  end
  worker = nil
  pcall(vim.fn.chanclose, job, "stdin")
  vim.defer_fn(function()
    pcall(vim.fn.jobstop, job)
  end, 1000)
end

local function insert_at(win, text)
  if not vim.api.nvim_win_is_valid(win) then
    return
  end
  vim.api.nvim_set_current_win(win)
  vim.api.nvim_put({ text }, "c", true, true)
end

function M.pick()
  local win = vim.api.nvim_get_current_win()
  M.list(function(sounds)
    local items = {}
    for i, s in ipairs(sounds) do
      items[#items + 1] = {
        idx = i,
        text = s.sound .. " " .. s.pack .. " " .. (s.category or ""),
        sound = s.sound,
        pack = s.pack,
        variants = s.variants or 1,
        cached = s.cache_state == "cached",
      }
    end

    local ok, Snacks = pcall(require, "snacks")
    if not (ok and Snacks.picker) then
      vim.ui.select(items, {
        prompt = "rustel samples",
        format_item = function(it)
          return it.sound .. "  (" .. it.pack .. ", " .. it.variants .. ")"
        end,
      }, function(it)
        if it then
          insert_at(win, it.sound)
        end
      end)
      return
    end

    local timer = assert(vim.uv.new_timer())
    Snacks.picker.pick({
      title = "rustel samples  (↑↓ preview · <CR> insert)",
      items = items,
      layout = { preset = "select" },
      format = function(it)
        return {
          { it.sound, "SnacksPickerLabel" },
          { "  " .. it.pack .. " · " .. it.variants .. (it.variants == 1 and " variant" or " variants"), "Comment" },
          { it.cached and "  ●" or "", "DiagnosticOk" },
        }
      end,
      -- preview with a small debounce so scrolling doesn't fire 20 sounds
      on_change = function(_, it)
        timer:stop()
        if it then
          timer:start(
            150,
            0,
            vim.schedule_wrap(function()
              M.audition(it.sound, 0)
            end)
          )
        end
      end,
      on_close = function()
        timer:stop()
        if not timer:is_closing() then
          timer:close()
        end
        M.stop_worker()
      end,
      confirm = function(picker, it)
        picker:close()
        if it then
          vim.schedule(function()
            insert_at(win, it.sound)
          end)
        end
      end,
    })
  end)
end

---------------------------------------------------------------------------
-- export
---------------------------------------------------------------------------

local FORMATS = { mid = "midi", midi = "midi", mp3 = "mp3", wav = nil }

-- fargs: [out] [cycles]; default out = <file>.wav; format from the extension
function M.export(fargs)
  fargs = fargs or {}
  local ok, file = pcall(require("rustel.player").sync, 0)
  if not ok then
    notify("could not write the buffer: " .. tostring(file), vim.log.levels.ERROR)
    return
  end
  local out = fargs[1] and vim.fn.fnamemodify(vim.fn.expand(fargs[1]), ":p")
    or (vim.fn.fnamemodify(file, ":r") .. ".wav")
  local cycles = tonumber(fargs[2]) or require("rustel").config.export_cycles
  local args = { bin(), "export", file, "-o", out, "--cycles", tostring(cycles), "--no-update-check" }
  local fmt = FORMATS[(out:match("%.(%w+)$") or ""):lower()]
  if fmt then
    vim.list_extend(args, { "--format", fmt })
  end
  local t0 = vim.uv.hrtime()
  notify("exporting " .. cycles .. " cycles → " .. vim.fn.fnamemodify(out, ":~") .. "…")
  vim.system(
    args,
    { text = true, cwd = vim.fn.fnamemodify(file, ":h") },
    vim.schedule_wrap(function(res)
      if res.code == 0 then
        notify(string.format("✓ exported %s (%.1f s)", vim.fn.fnamemodify(out, ":~"), (vim.uv.hrtime() - t0) / 1e9))
      else
        local lines = vim.split(vim.trim(res.stderr or ""), "\n")
        notify(
          "✗ export failed (exit code "
            .. res.code
            .. "):\n"
            .. table.concat(vim.list_slice(lines, math.max(1, #lines - 5)), "\n"),
          vim.log.levels.ERROR
        )
      end
    end)
  )
end

return M
