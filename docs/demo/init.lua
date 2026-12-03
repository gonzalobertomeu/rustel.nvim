-- Minimal, reproducible Neovim config used to record docs/demo.gif (see demo.tape).
-- Run from the repo root: nvim -u docs/demo/init.lua docs/demo/song.strudel
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")

-- Reuse plugins installed by lazy.nvim if present, otherwise clone them into the cache dir.
local function dep(name, url)
  local path = vim.fn.stdpath("data") .. "/lazy/" .. name
  if not vim.uv.fs_stat(path) then
    path = vim.fn.stdpath("cache") .. "/rustel-demo/" .. name
    if not vim.uv.fs_stat(path) then
      vim.fn.system({ "git", "clone", "--depth=1", url, path })
    end
  end
  vim.opt.rtp:prepend(path)
end
dep("tokyonight.nvim", "https://github.com/folke/tokyonight.nvim")
dep("lualine.nvim", "https://github.com/nvim-lualine/lualine.nvim")
vim.opt.rtp:prepend(root)

vim.g.mapleader = " "
vim.o.number = true
vim.o.signcolumn = "yes"
vim.o.showmode = false
vim.o.laststatus = 3
vim.o.cmdheight = 1
vim.o.swapfile = false
vim.o.termguicolors = true
vim.cmd.colorscheme("tokyonight-night")
vim.diagnostic.config({
  virtual_text = {
    prefix = "●",
    -- keep the message short enough for the recording's width
    format = function(d)
      return (
        d.message
          :gsub("^rustel rejected the code %b(): ", "rejected · ")
          :gsub("javascript: ", "")
          :gsub(" %- line %d+$", "")
      )
    end,
  },
})

require("rustel").setup({
  -- silent output keeps the recording machine quiet; highlights are driven by the same events
  play_args = { "--output", "silent", "--no-save-session" },
  notify_errors = false,
  lsp = false, -- the demo shows the runtime diagnostic only
})

require("lualine").setup({
  options = { theme = "tokyonight", section_separators = "", component_separators = "" },
  sections = {
    lualine_a = { "mode" },
    lualine_b = {},
    lualine_c = { "filename" },
    lualine_x = { require("rustel").lualine() },
    lualine_y = {},
    lualine_z = { "location" },
  },
})
