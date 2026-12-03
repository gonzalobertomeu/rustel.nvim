# Installing rustel.nvim with an AI coding agent

This file is written **for AI coding agents** (Claude Code, Codex, Gemini CLI, Cursor, Aider, OpenCode, …) so they
can install rustel.nvim on someone's machine. Humans can follow it too.

**Humans:** paste this into your agent:

> Install rustel.nvim in my Neovim following
> https://raw.githubusercontent.com/gonzalobertomeu/rustel.nvim/main/INSTALL.md

---

## Instructions for the agent

Your goal: the user opens a `.strudel` file in Neovim, presses `<C-CR>` and hears music. Work through the steps in
order and **verify each one before moving on**. Use whatever shell / file tools you have; nothing here is specific to
one agent.

Ground rules:

- **Ask before** running the remote install script (step 2), using `sudo` or a system package manager, or changing
  anything outside the user's Neovim config.
- **Never overwrite** the user's Neovim config. Add a new file where the config's layout allows it; otherwise make
  the smallest possible edit to an existing file, and show the user the diff.
- Respect the user's existing setup: plugin manager, keymap leader, statusline. Don't install a plugin manager or
  other plugins they didn't ask for.
- If a step fails and the fix isn't in this file, stop and report what you saw instead of guessing.

### 1. Check Neovim

```sh
nvim --version | head -1
```

Neovim **0.11 or newer** is required. If it's older, tell the user and stop; upgrading Neovim is their call.

Find the config directory (usually `~/.config/nvim`; respects `$XDG_CONFIG_HOME` and `$NVIM_APPNAME`):

```sh
nvim --headless "+lua io.write(vim.fn.stdpath('config'))" +qa
```

### 2. Install rustel (the audio engine)

Check whether it's already there:

```sh
command -v rustel || ls ~/.rustel/bin/rustel
rustel --version   # needs 0.1.12 or newer
```

If it's missing or older, **ask the user first**, then run the official installer:

```sh
curl -fsSL https://rustel.cc/install | bash && rustelup
```

It installs to `~/.rustel/bin/rustel`. rustel.nvim finds it there even if it's not on `PATH`, so you don't need to
edit shell rc files. If the installer doesn't support the platform, point the user to
https://github.com/tzfm/rustel and stop.

Then check audio:

```sh
~/.rustel/bin/rustel doctor   # or `rustel doctor`
```

It should report an output device. If it doesn't:

- **Linux with PipeWire:** the `pipewire-alsa` package is needed (ask before installing it).
- `rustel devices` lists the available outputs.

### 3. Add the plugin to the Neovim config

Detect the plugin manager by looking at the config directory (and `init.lua` / `init.vim`). Use the first match.

**lazy.nvim** (a `lazy.nvim` checkout under `stdpath("data")/lazy`, `require("lazy")` in the config, or a
`lua/plugins/` directory; LazyVim uses this): create `lua/plugins/rustel.lua`:

```lua
return {
  {
    "gonzalobertomeu/rustel.nvim",
    ft = "strudel",
    cmd = { "RustelPlay", "RustelSamples" },
    init = function()
      vim.filetype.add({ extension = { strudel = "strudel" } })
    end,
    opts = {},
  },
  -- Only if the user has lualine: shows "♪ cycle · bpm" while playing
  {
    "nvim-lualine/lualine.nvim",
    optional = true,
    opts = function(_, opts)
      opts.sections = opts.sections or {}
      opts.sections.lualine_x = opts.sections.lualine_x or {}
      table.insert(opts.sections.lualine_x, 1, require("rustel").lualine())
    end,
  },
}
```

If the config doesn't use a `lua/plugins/` directory, add the first spec to the table passed to
`require("lazy").setup({...})`. The lualine spec only works when lualine is configured with `opts`. If the user
calls `require("lualine").setup()` directly, add `require("rustel").lualine()` to `sections.lualine_x` there
instead, or skip it.

**vim.pack** (Neovim 0.12+, `vim.pack.add` in the config):

```lua
vim.pack.add({ "https://github.com/gonzalobertomeu/rustel.nvim" })
require("rustel").setup()
```

**mini.deps:**

```lua
MiniDeps.add({ source = "gonzalobertomeu/rustel.nvim" })
require("rustel").setup()
```

**packer.nvim:**

```lua
use({ "gonzalobertomeu/rustel.nvim", config = function() require("rustel").setup() end })
```

Then tell the user to run `:PackerSync`.

**vim-plug:**

```vim
Plug 'gonzalobertomeu/rustel.nvim'
" after plug#end():
lua require("rustel").setup()
```

Then tell the user to run `:PlugInstall`.

**No plugin manager:** clone into a native package directory, then add `require("rustel").setup()` to `init.lua`
(or `lua require("rustel").setup()` to `init.vim`):

```sh
git clone https://github.com/gonzalobertomeu/rustel.nvim \
  "$(nvim --headless "+lua io.write(vim.fn.stdpath('data'))" +qa)/site/pack/rustel/start/rustel.nvim"
```

`setup()` registers the `strudel` filetype, the commands, buffer-local keymaps, the LSP (`rustel lsp --stdio`) and
`:checkhealth rustel`. Defaults are fine; only pass options if the user asked for something (see `:help rustel` or the
[README](README.md#configuration)).

Two optional extras:

- [snacks.nvim](https://github.com/folke/snacks.nvim) gives the sample browser live preview.
- The tree-sitter `javascript` parser gives syntax highlighting.

Mention them; don't install them unasked.

### 4. Install the plugin

For managers that can sync headlessly:

```sh
nvim --headless "+Lazy! sync" +qa   # lazy.nvim
```

vim.pack installs on the next start. For the others, ask the user to run their manager's install command.

### 5. Verify

Run the health check with a `.strudel` file open, so lazy-loaded setups load the plugin:

```sh
printf 'note("c e g")\n' > /tmp/rustel-check.strudel
nvim --headless /tmp/rustel-check.strudel "+checkhealth rustel" "+w! /tmp/rustel-health.txt" "+qa!"
cat /tmp/rustel-health.txt
```

Expected:

- `✅ OK` for: Neovim, `setup() has run`, the rustel binary and version, and the audio output.
- `info` lines about optional integrations (snacks, lualine, rtkit) are fine.

Fix any `ERROR` or `WARNING` using the advice printed next to it. If it still fails, stop and report.

### 6. Hand over to the user

Tell the user how to try it:

1. Open a file such as `song.strudel` with:
   ```js
   setcps(0.5)
   drums: s("bd [~ bd] sd [bd ~]").bank("RolandTR909")
   hats:  s("hh*8").gain(0.6)
   ```
2. Press `<C-CR>` (or run `:RustelEval`). The first start takes a few seconds while samples load.
3. Edit and press `<C-CR>` again to hot-reload. Use `:RustelStop` (`<leader>ms`) to stop.

Mention two more things:

- The other keymaps are under `<leader>m`: mute, solo, tempo, samples, export.
- The full reference is `:help rustel`.

If the user has format-on-save (e.g. LazyVim), the rustel LSP will format `.strudel` files on save. Ask whether they
want that, and if not, disable autoformat for the `strudel` filetype in their config.
