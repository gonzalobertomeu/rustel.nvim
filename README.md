# rustel.nvim

Live coding con Strudel desde Neovim usando [rustel](https://github.com/tzfm/rustel), sin terminal ni TUI.
Neovim lanza `rustel play <archivo> --watch --ui-events` como job: evaluar = guardar el archivo.

## Comandos
- `:RustelPlay` / `:RustelStop` / `:RustelToggle`
- `:RustelEval` — guarda el buffer y rustel lo recarga (si falla, sigue sonando lo anterior)
- `:RustelLog` — log NDJSON de rustel
- `:RustelTempo [bpm|+N|-N]` — cambia el tempo en vivo (sin argumento, pregunta)
- `:RustelRestart` — vuelve al ciclo 0
- `:RustelMute [lane]` / `:RustelSolo [lane]` / `:RustelUnmuteAll` — lane = la del cursor, su id o su label
  (`$: ...` o `hats: ...`). Se marcan al final de la línea con `⊘ mute` / `◉ solo` y se mantienen entre recargas.
- `:RustelSamples` — selector de samples (snacks): se preescuchan al moverte, `<CR>` inserta el nombre
- `:RustelExport [salida] [ciclos]` — exporta a `.wav` (por defecto `<archivo>.wav`, 16 ciclos), `.mid` o `.mp3`

Buffers sin archivo se reproducen desde `stdpath("cache")/rustel/scratch-N.strudel`.

## Errores y estado
- Si rustel rechaza el código, sigue sonando lo anterior y la línea culpable se marca como diagnóstico
  (fuente `rustel`, posición refinada con `rustel check --json`). Se borra en la siguiente recarga buena.
- El LSP (`rustel lsp`) marca además errores de sintaxis, mini-notación y funciones desconocidas mientras escribes.
- Statusline: `require("rustel").lualine()` (componente lualine) o `require("rustel").statusline()` (texto).
  `♪ …` arrancando · `♪ 12 · 120bpm` sonando · `♪ 12 · 120bpm ✗` último eval falló · `◉` hay solo · `⊘2` lanes muteadas · `♪ ✗` no suena nada.

## Atajos (buffers `strudel`)
`<leader>mp` play/stop · `<leader>ms` stop · `<leader>me` / `<C-CR>` evaluar · `<leader>ml` log
`<leader>mm` mute lane · `<leader>mo` solo · `<leader>mu` quitar mute/solo · `<leader>mr` restart · `<leader>mt` tempo · `<leader>mk` samples · `<leader>mx` exportar

## Config
```lua
require("rustel").setup({
  cmd = nil,          -- ruta a rustel (por defecto PATH o ~/.rustel/bin/rustel)
  play_args = {},     -- p.ej. { "--no-save-session" }
  lsp = true,         -- rustel lsp --stdio
  notify_errors = true, -- además del diagnóstico, avisar con vim.notify
  audition_gain = 0.8, -- volumen de la preescucha
  export_cycles = 16,
  treesitter_lang = "javascript",
  keymaps = { toggle = "<leader>mp", stop = "<leader>ms", eval = "<leader>me", eval_quick = "<C-CR>", log = "<leader>ml",
    mute = "<leader>mm", solo = "<leader>mo", unmute_all = "<leader>mu", restart = "<leader>mr",
    tempo = "<leader>mt", samples = "<leader>mk", export = "<leader>mx" }, -- o keymaps = false
})
```
