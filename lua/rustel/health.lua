-- :checkhealth rustel
local M = {}

local health = vim.health
local MIN_RUSTEL = { 0, 1, 12 }
local INSTALL_HINT = "Install it: curl -fsSL https://rustel.cc/install | bash && rustelup"

local function parse_version(s)
  local a, b, c = tostring(s or ""):match("(%d+)%.(%d+)%.(%d+)")
  if a then
    return { tonumber(a), tonumber(b), tonumber(c) }
  end
end

local function at_least(v, min)
  for i = 1, 3 do
    if v[i] ~= min[i] then
      return v[i] > min[i]
    end
  end
  return true
end

local function run(cmd, timeout)
  local ok, res = pcall(function()
    return vim.system(cmd, { text = true }):wait(timeout or 5000)
  end)
  if not ok then
    return nil, tostring(res)
  end
  return res
end

local function check_neovim()
  health.start("Neovim")
  if vim.fn.has("nvim-0.11") == 1 then
    health.ok("Neovim " .. tostring(vim.version()))
  else
    health.error("Neovim 0.11+ is required (vim.lsp.config / vim.lsp.enable)")
  end
  if vim.fn.exists(":RustelPlay") == 2 then
    health.ok("setup() has run")
  else
    health.warn("setup() has not run yet", {
      'Call require("rustel").setup() (lazy.nvim does it for you with `opts = {}`)',
    })
  end
end

-- returns the doctor report (table) when rustel is usable
local function check_rustel()
  health.start("rustel")
  local rustel = require("rustel")
  local bin = rustel.bin()
  if vim.fn.executable(bin) ~= 1 then
    health.error("rustel not found (looked for `" .. bin .. "`)", {
      INSTALL_HINT,
      "Or set `cmd` in setup() to the binary's path",
    })
    return nil
  end
  health.ok("binary: " .. vim.fn.exepath(bin))

  local vres = run({ bin, "--version" })
  local version = vres and vres.code == 0 and (vres.stdout or ""):match("(%d+%.%d+%.%d+)") or nil
  local v = parse_version(version)
  if v and at_least(v, MIN_RUSTEL) then
    health.ok("version " .. version)
  elseif v then
    health.warn(
      "version " .. version .. " is older than the tested " .. table.concat(MIN_RUSTEL, "."),
      { "Update with `rustelup`" }
    )
  else
    health.warn("unknown rustel version (`rustel --version` failed)")
  end

  -- `rustel doctor` may exit non-zero when there is no audio device; its JSON is still useful
  local res, err = run({ bin, "doctor", "--json", "--no-update-check" })
  local ok, doc = pcall(vim.json.decode, res and res.stdout or "")
  if not ok or type(doc) ~= "table" then
    health.error("`rustel doctor` failed", {
      err or vim.trim(res and res.stderr or ""),
      "Run `rustel doctor` in a terminal",
    })
    return nil
  end
  return doc
end

local function check_audio(doc)
  health.start("Audio")
  local audio = doc.audio or {}
  if doc.audio_unavailable_reason ~= nil and doc.audio_unavailable_reason ~= vim.NIL then
    health.error("no audio output: " .. tostring(doc.audio_unavailable_reason), {
      "Run `rustel devices` to list outputs",
      "On Linux, PipeWire needs `pipewire-alsa`",
    })
    return
  end
  if not audio.output_device_id or audio.output_device_id == vim.NIL then
    health.error("rustel did not open an output device", { "Run `rustel doctor` and `rustel devices`" })
    return
  end
  local host = audio.host and audio.host.id or "?"
  health.ok(string.format("output: %s (%s)", audio.output_device_id, host))
  if audio.sample_rate_hz then
    local buf_ms = audio.estimated_buffer_nanos and (" · buffer %.1f ms"):format(audio.estimated_buffer_nanos / 1e6)
      or ""
    health.info(string.format("%d Hz · %s ch%s", audio.sample_rate_hz, tostring(audio.output_channels), buf_ms))
  end
  if vim.fn.has("linux") == 1 and audio.realtime_priority_active ~= true and vim.fn.executable("rtkitctl") ~= 1 then
    health.info("realtime priority is not available; if you hear crackles under CPU load, install `rtkit`")
  end
end

local function check_editor()
  local cfg = require("rustel").config
  health.start("Editor integration")

  local lang = cfg.treesitter_lang
  if pcall(vim.treesitter.language.add, lang) then
    health.ok("tree-sitter parser `" .. lang .. "` (highlighting)")
  else
    health.warn("tree-sitter parser `" .. lang .. "` not installed: .strudel files won't be highlighted", {
      "Install it, e.g. :TSInstall " .. lang,
    })
  end

  if not cfg.lsp then
    health.info("LSP disabled (`lsp = false`)")
  elseif vim.lsp.config and vim.lsp.config.rustel then
    health.ok("LSP configured: rustel lsp --stdio")
  else
    health.warn("LSP not configured; did setup() run?")
  end

  if pcall(require, "snacks") then
    health.ok("snacks.nvim found: :RustelSamples uses its picker")
  else
    health.info("snacks.nvim not found: :RustelSamples falls back to vim.ui.select (no live preview)")
  end
  local has_lualine, lualine = pcall(require, "lualine")
  if has_lualine then
    local shown = false
    local ok, conf = pcall(lualine.get_config)
    for _, section in pairs(ok and conf.sections or {}) do
      for _, comp in ipairs(type(section) == "table" and section or {}) do
        if type(comp) == "table" and comp[1] == require("rustel").statusline then
          shown = true
        end
      end
    end
    if shown then
      health.ok("lualine shows the rustel status")
    else
      health.info('lualine found: add require("rustel").lualine() to a section to see the status')
    end
  end

  local p = package.loaded["rustel.player"]
  if p and p.running() then
    health.info("currently running: " .. p.status_text())
  end
end

function M.check()
  check_neovim()
  local doc = check_rustel()
  if doc then
    check_audio(doc)
  end
  check_editor()
end

return M
