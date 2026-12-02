# rustel.nvim

Live coding con Strudel desde Neovim usando [rustel](https://github.com/tzfm/rustel), sin terminal ni TUI.
Neovim lanza `rustel play <archivo> --watch --ui-events` como job: evaluar = guardar el archivo.

## Comandos
- `:RustelPlay` / `:RustelStop` / `:RustelToggle`
- `:RustelEval` — guarda el buffer y rustel lo recarga (si falla, sigue sonando lo anterior)
- `:RustelLog` — log NDJSON de rustel

Buffers sin archivo se reproducen desde `stdpath("cache")/rustel/scratch-N.strudel`.

## Errores y estado
- Si rustel rechaza el código, sigue sonando lo anterior y la línea culpable se marca como diagnóstico
  (fuente `rustel`, posición refinada con `rustel check --json`). Se borra en la siguiente recarga buena.
- El LSP (`rustel lsp`) marca además errores de sintaxis, mini-notación y funciones desconocidas mientras escribes.
- Statusline: `require("rustel").lualine()` (componente lualine) o `require("rustel").statusline()` (texto).
  `♪ …` arrancando · `♪ 12 · 120bpm` sonando · `♪ 12 · 120bpm ✗` último eval falló · `♪ ✗` no suena nada.

## Atajos (buffers `strudel`)
`<leader>mp` play/stop · `<leader>ms` stop · `<leader>me` / `<C-CR>` evaluar · `<leader>ml` log

## Config
```lua
require("rustel").setup({
  cmd = nil,          -- ruta a rustel (por defecto PATH o ~/.rustel/bin/rustel)
  play_args = {},     -- p.ej. { "--no-save-session" }
  lsp = true,         -- rustel lsp --stdio
  notify_errors = true, -- además del diagnóstico, avisar con vim.notify
  treesitter_lang = "javascript",
  keymaps = { toggle = "<leader>mp", stop = "<leader>ms", eval = "<leader>me", eval_quick = "<C-CR>", log = "<leader>ml" },
})
```
