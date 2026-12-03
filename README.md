# rustel.nvim

Live code [Strudel](https://strudel.cc) patterns **inside Neovim**, with no browser and no terminal pane.

rustel.nvim drives [rustel](https://github.com/tzfm/rustel), a native Rust engine for the Strudel pattern
language, as a background job. You write `.strudel` files in your editor, hit a key, and hear the result.
If your edit breaks, rustel keeps playing the last good version and Neovim shows you exactly what went wrong.

![rustel.nvim demo: tokens flash as they play, a bass line is hot-reloaded, a lane is muted, the tempo changes and a typo is rejected while the music keeps going](docs/demo.gif)

```js
// song.strudel
setcps(0.5)

drums: s("bd [~ bd] sd [bd ~]").bank("RolandTR909")
hats:  s("hh*8").gain(perlin.range(0.4, 0.8))
bass:  note("<c2 eb2 f2 g2>").s("sawtooth").lpf(600)
```

`<C-CR>` to play / re-evaluate and watch the tokens flash as they sound · `<leader>mm` on the `hats:` line to
mute it · `<leader>mt` to change tempo.

> **Status:** early (0.x), developed and tested on Linux. Feedback and contributions are very welcome —
> see the [roadmap](docs/ROADMAP.md).

## Features

- **Play and re-evaluate from the buffer.** Evaluating writes the file; rustel hot-reloads it while audio keeps
  running. Unsaved / unnamed buffers work too.
- **Errors where you're looking.** A rejected reload never stops the music. The culprit is marked as a
  diagnostic at its exact range, plus a notification.
- **LSP for free.** Completion, hover docs, signature help and diagnostics via `rustel lsp`.
- **Statusline.** `♪ 12 · 120bpm` with mute/solo/error state, as a ready-made lualine component.
- **Live control.** Tempo (absolute or relative), restart, mute / solo per lane (`$:` / `name:` blocks) with
  inline markers.
- **Sample browser.** Fuzzy-find among ~1700 sounds and *hear them as you scroll*; `<CR>` inserts the name.
- **Export.** Render to WAV, MIDI or MP3 without leaving the editor.
- **See it play.** Like strudel.cc, each mini-notation token flashes in the buffer the moment it sounds,
  and keeps doing so while you edit around it.

## Requirements

- Neovim **0.11+**
- [rustel](https://github.com/tzfm/rustel) **0.1.12+** in `PATH` (or at `~/.rustel/bin/rustel`):
  ```sh
  curl -fsSL https://rustel.cc/install | bash && rustelup
  ```
  Then run `:checkhealth rustel` in Neovim to verify everything (binary, version, audio, parser, LSP).
- Optional: [snacks.nvim](https://github.com/folke/snacks.nvim) (sample picker; falls back to `vim.ui.select`),
  [lualine.nvim](https://github.com/nvim-lualine/lualine.nvim), and the tree-sitter `javascript` parser for
  highlighting.

## Installation

> **Using an AI coding agent?** (Claude Code, Codex, Gemini CLI, …) Ask it to
> *"Install rustel.nvim following https://raw.githubusercontent.com/gonzalobertomeu/rustel.nvim/main/INSTALL.md"*.
> [INSTALL.md](INSTALL.md) walks it through installing rustel, wiring the plugin into your plugin manager and
> verifying with `:checkhealth rustel`.

[lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "gonzalobertomeu/rustel.nvim",
  ft = "strudel",
  cmd = { "RustelPlay", "RustelSamples" },
  init = function()
    vim.filetype.add({ extension = { strudel = "strudel" } })
  end,
  opts = {},
},
-- optional: show rustel's state in lualine
{
  "nvim-lualine/lualine.nvim",
  optional = true,
  opts = function(_, opts)
    table.insert(opts.sections.lualine_x, 1, require("rustel").lualine())
  end,
},
```

Any other plugin manager: put the repo on your `runtimepath` and call `require("rustel").setup()`.

## Usage

Open a `.strudel` file and press `<C-CR>`. That's it.

| Command | Keymap | Description |
|---|---|---|
| `:RustelEval` | `<C-CR>`, `<leader>me` | Write and (re)evaluate; starts playback if needed |
| `:RustelToggle` | `<leader>mp` | Play / stop |
| `:RustelPlay` / `:RustelStop` | `<leader>ms` (stop) | |
| `:RustelTempo [bpm\|+N\|-N]` | `<leader>mt` | Change tempo live (prompts when no argument) |
| `:RustelRestart` | `<leader>mr` | Jump back to cycle 0 |
| `:RustelMute [lane]` | `<leader>mm` | Toggle mute on the lane under the cursor (or by id / label) |
| `:RustelSolo [lane]` | `<leader>mo` | Toggle solo |
| `:RustelUnmuteAll` | `<leader>mu` | Clear all mutes and solo |
| `:RustelSamples` | `<leader>mk` | Sample picker with live preview |
| `:RustelExport [out] [cycles]` | `<leader>mx` | Export to `.wav` (default `<file>.wav`, 16 cycles), `.mid` or `.mp3` |
| `:RustelHighlight [on\|off]` | `<leader>mh` | Toggle flashing of the tokens that are playing |
| `:RustelLog` | `<leader>ml` | Raw rustel output, for debugging |

Keymaps are buffer-local to `strudel` buffers. Lanes are the `$: ...` / `name: ...` blocks of your score.
Mutes survive reloads, and so does a `:RustelTempo` change unless the score calls `setcps()`, which wins.

### Statusline

| Text | Meaning |
|---|---|
| `♪ …` | starting (rustel warms up samples for a few seconds) |
| `♪ 12 · 120bpm` | playing: current cycle and tempo |
| `♪ 12 · 120bpm ✗` | still playing the previous score; the last evaluation failed |
| `♪ ✗` | nothing is playing; the code has errors |
| `◉` / `⊘2` | a lane is soloed / two lanes are muted |

Not using lualine? `require("rustel").statusline()` returns the text.

## Configuration

Defaults:

```lua
require("rustel").setup({
  cmd = nil,             -- path to rustel; nil = PATH, then ~/.rustel/bin/rustel
  play_args = {},        -- extra `rustel play` flags, e.g. { "--no-save-session" }
  lsp = true,            -- register `rustel lsp --stdio` for strudel buffers
  notify_errors = true,  -- vim.notify on rejected code (the diagnostic is always set)
  audition_gain = 0.8,   -- sample preview volume (0..4)
  export_cycles = 16,
  highlight = {
    enabled = true,
    hl_group = "RustelActive", -- links to IncSearch; override it in your colorscheme
    latency_ms = 0,            -- shift flashes if they feel early (+) or late (-) against what you hear
    min_duration_ms = 80,
    max_duration_ms = 1000,
  },
  treesitter_lang = "javascript",
  keymaps = {            -- set any to false, or keymaps = false to disable all
    toggle = "<leader>mp", stop = "<leader>ms", eval = "<leader>me", eval_quick = "<C-CR>",
    log = "<leader>ml", mute = "<leader>mm", solo = "<leader>mo", unmute_all = "<leader>mu",
    restart = "<leader>mr", tempo = "<leader>mt", samples = "<leader>mk", export = "<leader>mx",
    highlight = "<leader>mh",
  },
})
```

Full reference: `:help rustel`.

## How it works

```
 Neovim                                   rustel play song.strudel --watch --ui-events
 ──────                                   ─────────────────────────────────────────────
 :RustelEval ── writes song.strudel ────▶ file watcher hot-reloads the score
 :RustelMute ── NDJSON on stdin ────────▶ {"ui_control": {"kind": "lane_mute", ...}}
 statusline, ◀─ NDJSON on stdout ──────── ui_events (cycle, cps, events), ui_layout (lanes, tokens)
 highlights
 diagnostics ◀─ NDJSON on stderr ──────── reload installed / rejected, live_error
```

There is no daemon or network port: one child process per playing buffer, killed when Neovim exits.
The details of rustel's protocol that this relies on are written down in [docs/PROTOCOL.md](docs/PROTOCOL.md).

## Troubleshooting

Start with `:checkhealth rustel`: it checks the binary and version, opens the audio device through
`rustel doctor`, and reports the tree-sitter parser, LSP and optional integrations.

- **No sound:** run `rustel doctor` and `rustel devices` in a terminal; on PipeWire you need `pipewire-alsa`.
  Crackles under load? Install `rtkit`.
- **"rustel failed to start":** `:RustelLog` shows everything rustel printed.
- **Code gets reformatted on save:** the rustel LSP supports formatting, and format-on-save setups (e.g. LazyVim)
  will use it. Disable autoformat for the `strudel` filetype if you don't want that.

## Contributing

Issues and PRs welcome! Start with [CONTRIBUTING.md](CONTRIBUTING.md) and the [roadmap](docs/ROADMAP.md).

## Credits

- [rustel](https://github.com/tzfm/rustel) by tzfm: the engine doing all the heavy lifting.
- [Strudel](https://strudel.cc) and [TidalCycles](https://tidalcycles.org): the pattern language and community.

## License

[AGPL-3.0](LICENSE), same as rustel.
