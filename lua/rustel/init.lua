-- rustel.nvim: live coding Strudel from Neovim through rustel (no terminal needed)
local M = {}

M.config = {
  -- path to the binary; nil = look for `rustel` in PATH, then ~/.rustel/bin
  cmd = nil,
  -- extra flags for `rustel play` (e.g. { "--output", "silent" } or { "--no-save-session" })
  play_args = {},
  -- register `rustel lsp --stdio` for .strudel files
  lsp = true,
  -- vim.notify when rustel rejects the code (in addition to the buffer diagnostic)
  notify_errors = true,
  -- preview volume for :RustelSamples (0..4)
  audition_gain = 0.8,
  -- default number of cycles for :RustelExport
  export_cycles = 16,
  -- flash mini-notation tokens in the buffer while their events sound
  highlight = {
    enabled = true,
    hl_group = "RustelActive", -- links to IncSearch by default
    latency_ms = 0, -- shift the flashes if they feel early (+) or late (-) against what you hear
    min_duration_ms = 80,
    max_duration_ms = 1000,
  },
  -- tree-sitter parser used to highlight .strudel
  treesitter_lang = "javascript",
  -- buffer-local keymaps in strudel buffers (false to disable all)
  keymaps = {
    toggle = "<leader>mp",
    stop = "<leader>ms",
    eval = "<leader>me",
    eval_quick = "<C-CR>",
    log = "<leader>ml",
    mute = "<leader>mm", -- lane under the cursor
    solo = "<leader>mo",
    unmute_all = "<leader>mu",
    restart = "<leader>mr",
    tempo = "<leader>mt",
    samples = "<leader>mk",
    export = "<leader>mx",
    highlight = "<leader>mh",
  },
}

function M.bin()
  if M.config.cmd then
    return vim.fn.expand(M.config.cmd)
  end
  local found = vim.fn.exepath("rustel")
  if found ~= "" then
    return found
  end
  local fallback = vim.fn.expand("~/.rustel/bin/rustel")
  if vim.fn.executable(fallback) == 1 then
    return fallback
  end
  return "rustel"
end

-- status text for any statusline ("" when rustel is not running)
function M.statusline()
  local p = package.loaded["rustel.player"]
  return p and p.status_text() or ""
end

local STATUS_HL = { starting = "Comment", error = "DiagnosticError", warn = "DiagnosticWarn", playing = "DiagnosticOk" }

-- ready-made lualine component: table.insert(opts.sections.lualine_x, 1, require("rustel").lualine())
function M.lualine()
  return {
    M.statusline,
    cond = function()
      local p = package.loaded["rustel.player"]
      return p ~= nil and p.running()
    end,
    color = function()
      local p = package.loaded["rustel.player"]
      local hl = STATUS_HL[p and p.status_kind() or ""] or "Comment"
      local fg = vim.api.nvim_get_hl(0, { name = hl, link = false }).fg
      return fg and { fg = string.format("#%06x", fg) } or nil
    end,
  }
end

-- arg: "on" | "off" | "" (toggle)
function M.toggle_highlight(arg)
  local h = require("rustel.highlight")
  if arg == "on" or arg == "off" then
    h.set_enabled(arg == "on")
  else
    h.toggle()
  end
  vim.api.nvim_echo({ { "rustel: highlighting " .. (h.enabled() and "on" or "off"), "MoreMsg" } }, false, {})
end

function M.prompt_tempo()
  local player = require("rustel.player")
  local cur = player.current_bpm()
  vim.ui.input({ prompt = "Tempo bpm (128, +5, -10): ", default = cur and tostring(cur) or "" }, function(v)
    if v and v ~= "" then
      player.tempo(v)
    end
  end)
end

local function complete_lanes()
  local out = {}
  for _, lane in ipairs(require("rustel.player").lanes()) do
    out[#out + 1] = (lane.label ~= "" and lane.label ~= "$") and lane.label or tostring(lane.id)
  end
  return out
end

local function attach(buf)
  if vim.b[buf].rustel_attached then
    return
  end
  vim.b[buf].rustel_attached = true
  vim.bo[buf].commentstring = "// %s"
  pcall(vim.treesitter.start, buf, M.config.treesitter_lang)

  local km = M.config.keymaps
  if not km then
    return
  end
  local player = require("rustel.player")
  local function map(modes, lhs, fn, desc)
    if lhs then
      vim.keymap.set(modes, lhs, fn, { buffer = buf, desc = desc, silent = true })
    end
  end
  map("n", km.toggle, function()
    player.toggle(buf)
  end, "Rustel: play/stop")
  map("n", km.stop, player.stop, "Rustel: stop")
  map("n", km.eval, function()
    player.eval(buf)
  end, "Rustel: evaluate")
  map({ "n", "i" }, km.eval_quick, function()
    player.eval(buf)
  end, "Rustel: evaluate")
  map("n", km.log, player.show_log, "Rustel: log")
  map("n", km.mute, function()
    player.mute()
  end, "Rustel: mute lane")
  map("n", km.solo, function()
    player.solo()
  end, "Rustel: solo lane")
  map("n", km.unmute_all, player.unmute_all, "Rustel: clear mute/solo")
  map("n", km.restart, player.restart, "Rustel: restart at cycle 0")
  map("n", km.tempo, function()
    M.prompt_tempo()
  end, "Rustel: tempo")
  map("n", km.samples, function()
    require("rustel.samples").pick()
  end, "Rustel: samples")
  map("n", km.export, function()
    require("rustel.samples").export()
  end, "Rustel: export")
  map("n", km.highlight, function()
    M.toggle_highlight()
  end, "Rustel: toggle highlighting")
  pcall(function()
    require("which-key").add({ { "<leader>m", group = "rustel", buffer = buf } })
  end)
end

function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", M.config, opts or {})
  local player = require("rustel.player")

  vim.filetype.add({ extension = { strudel = "strudel" } })
  pcall(vim.treesitter.language.register, M.config.treesitter_lang, "strudel")

  local cmd = vim.api.nvim_create_user_command
  cmd("RustelPlay", function()
    player.play(0)
  end, { desc = "Play the buffer with rustel" })
  cmd("RustelStop", function()
    player.stop()
  end, { desc = "Stop rustel" })
  cmd("RustelEval", function()
    player.eval(0)
  end, { desc = "Evaluate the buffer in rustel" })
  cmd("RustelToggle", function()
    player.toggle(0)
  end, { desc = "Play/stop" })
  cmd("RustelLog", function()
    player.show_log()
  end, { desc = "Show the rustel log" })
  cmd("RustelTempo", function(a)
    if a.args == "" then
      M.prompt_tempo()
    else
      player.tempo(a.args)
    end
  end, { nargs = "?", desc = "Tempo in bpm: 128, +5, -10" })
  cmd("RustelRestart", function()
    player.restart()
  end, { desc = "Restart at cycle 0" })
  cmd("RustelMute", function(a)
    player.mute(a.args)
  end, { nargs = "?", complete = complete_lanes, desc = "Mute/unmute a lane (cursor, id or label)" })
  cmd("RustelSolo", function(a)
    player.solo(a.args)
  end, { nargs = "?", complete = complete_lanes, desc = "Solo a lane (again = unsolo)" })
  cmd("RustelUnmuteAll", function()
    player.unmute_all()
  end, { desc = "Clear all mutes and solo" })
  cmd("RustelSamples", function()
    require("rustel.samples").pick()
  end, { desc = "Pick a sample with live preview" })
  cmd("RustelExport", function(a)
    require("rustel.samples").export(a.fargs)
  end, { nargs = "*", complete = "file", desc = "Export: [out.wav|.mid|.mp3] [cycles]" })
  cmd("RustelHighlight", function(a)
    M.toggle_highlight(a.args)
  end, {
    nargs = "?",
    complete = function()
      return { "on", "off" }
    end,
    desc = "Toggle highlighting of playing tokens",
  })

  local group = vim.api.nvim_create_augroup("rustel", { clear = true })
  vim.api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = "strudel",
    callback = function(ev)
      attach(ev.buf)
    end,
  })
  require("rustel.highlight").define_hl()
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = group,
    callback = function()
      require("rustel.highlight").define_hl()
    end,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      player.shutdown()
    end,
  })

  if M.config.lsp then
    vim.lsp.config("rustel", {
      cmd = { M.bin(), "lsp", "--stdio" },
      filetypes = { "strudel" },
      root_markers = { "rustel-set.json", ".git" },
    })
    vim.lsp.enable("rustel")
  end

  -- buffers that were already open before the plugin loaded
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then
      if vim.bo[buf].filetype == "" and vim.api.nvim_buf_get_name(buf):match("%.strudel$") then
        vim.bo[buf].filetype = "strudel"
      elseif vim.bo[buf].filetype == "strudel" then
        attach(buf)
      end
    end
  end
end

return M
