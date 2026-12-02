-- rustel.nvim: live coding con Strudel desde Neovim usando rustel (sin terminal)
local M = {}

M.config = {
  -- ruta al binario; nil = buscar `rustel` en PATH o en ~/.rustel/bin
  cmd = nil,
  -- flags extra para `rustel play` (p.ej. { "--output", "silent" } o { "--no-save-session" })
  play_args = {},
  -- registrar `rustel lsp --stdio` para archivos .strudel
  lsp = true,
  -- avisar con vim.notify cuando rustel rechaza el código (además del diagnóstico en el buffer)
  notify_errors = true,
  -- parser de tree-sitter usado para resaltar .strudel
  treesitter_lang = "javascript",
  -- atajos buffer-local en archivos strudel (false para desactivar)
  keymaps = {
    toggle = "<leader>mp",
    stop = "<leader>ms",
    eval = "<leader>me",
    eval_quick = "<C-CR>",
    log = "<leader>ml",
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

-- texto de estado para cualquier statusline ("" si rustel no está corriendo)
function M.statusline()
  local p = package.loaded["rustel.player"]
  return p and p.status_text() or ""
end

local STATUS_HL = { starting = "Comment", error = "DiagnosticError", warn = "DiagnosticWarn", playing = "DiagnosticOk" }

-- componente listo para lualine: table.insert(opts.sections.lualine_x, 1, require("rustel").lualine())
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
  map("n", km.toggle, function() player.toggle(buf) end, "Rustel: play/stop")
  map("n", km.stop, player.stop, "Rustel: stop")
  map("n", km.eval, function() player.eval(buf) end, "Rustel: evaluar")
  map({ "n", "i" }, km.eval_quick, function() player.eval(buf) end, "Rustel: evaluar")
  map("n", km.log, player.show_log, "Rustel: log")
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
  cmd("RustelPlay", function() player.play(0) end, { desc = "Reproducir el buffer con rustel" })
  cmd("RustelStop", function() player.stop() end, { desc = "Parar rustel" })
  cmd("RustelEval", function() player.eval(0) end, { desc = "Evaluar el buffer en rustel" })
  cmd("RustelToggle", function() player.toggle(0) end, { desc = "Play/stop" })
  cmd("RustelLog", function() player.show_log() end, { desc = "Ver el log de rustel" })

  local group = vim.api.nvim_create_augroup("rustel", { clear = true })
  vim.api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = "strudel",
    callback = function(ev) attach(ev.buf) end,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function() player.shutdown() end,
  })

  if M.config.lsp then
    vim.lsp.config("rustel", {
      cmd = { M.bin(), "lsp", "--stdio" },
      filetypes = { "strudel" },
      root_markers = { "rustel-set.json", ".git" },
    })
    vim.lsp.enable("rustel")
  end

  -- buffers que ya estaban abiertos antes de cargar el plugin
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
