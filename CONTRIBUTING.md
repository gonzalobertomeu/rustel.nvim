# Contributing

Thanks for helping! Bug reports, ideas and PRs are all welcome.

## Setup

1. Install [rustel](https://github.com/tzfm/rustel) and Neovim 0.11+.
2. Clone the repo and point your plugin manager at the local checkout, e.g. with lazy.nvim:
   ```lua
   { dir = "~/src/rustel.nvim", opts = {} }
   ```

## Layout

```
lua/rustel/init.lua       setup, config, commands, keymaps, filetype, LSP, statusline
lua/rustel/player.lua     the `rustel play` job: protocol parsing, state, diagnostics, live control
lua/rustel/samples.lua    sample picker / preview and export
lua/rustel/highlight.lua  flashing tokens as they play
lua/rustel/health.lua     :checkhealth rustel
docs/PROTOCOL.md          what we know about rustel's NDJSON protocol (keep it up to date!)
docs/ROADMAP.md           plan and phases
docs/demo/                the README GIF: `vhs docs/demo/demo.tape` re-records it
tests/                    end-to-end tests against a real rustel, with silent audio
```

## Tests

```sh
./tests/run.sh
```

Runs headless Neovim with a clean config against the real `rustel` binary using `--output silent`, so it
makes no sound. Please add a check to `tests/e2e.lua` for any behaviour you add or fix.

## Style

- Format with [StyLua](https://github.com/JohnnyMorganz/StyLua) (`stylua lua tests docs/demo`) and lint with
  [selene](https://github.com/Kampfkarren/selene) (`selene lua tests docs/demo`); CI checks both.
- Keep the plugin dependency-free; optional integrations (snacks, lualine, which-key) must be guarded with `pcall`.
- User-facing messages go through `vim.notify` with `title = "rustel"`.
- If you discover something about rustel's protocol, document it in `docs/PROTOCOL.md`.

## Reporting bugs

Include the output of `:checkhealth rustel`, your OS, and the output of `:RustelLog` if rustel is involved.
