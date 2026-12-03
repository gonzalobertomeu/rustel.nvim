-- End-to-end tests against a real `rustel` binary, with audio output disabled.
-- Run with: ./tests/run.sh
local failures, passed = 0, 0
local function check(name, cond, extra)
  if cond then
    passed = passed + 1
    io.write("  ok   " .. name .. "\n")
  else
    failures = failures + 1
    io.write("  FAIL " .. name .. (extra and ("  -- " .. tostring(extra)) or "") .. "\n")
  end
end
local function section(name)
  io.write("\n" .. name .. "\n")
end

local notes = {}
vim.notify = function(msg)
  notes[#notes + 1] = msg
end

vim.cmd("filetype on")
require("rustel").setup({
  play_args = { "--output", "silent", "--no-save-session" },
  lsp = true,
  audition_gain = 0,
})
local p = require("rustel.player")

local dir = vim.fn.tempname()
vim.fn.mkdir(dir, "p")
local file = dir .. "/song.strudel"
vim.fn.writefile({ 's("bd").lpf(' }, file) -- starts broken on purpose

local function set(lines)
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
end
local function wait(ms, cond)
  return vim.wait(ms, cond, 50)
end
local function rustel_diags()
  return vim.diagnostic.get(0, { namespace = p.ns })
end

section("checkhealth")
vim.cmd("checkhealth rustel")
-- Neovim nightly (0.13) fills the report asynchronously; wait for its last section
local health_buf, report = vim.api.nvim_get_current_buf(), ""
wait(15000, function()
  report = table.concat(vim.api.nvim_buf_get_lines(health_buf, 0, -1, false), "\n")
  return report:find("Editor integration", 1, true) ~= nil
end)
check("reports the rustel binary", report:find("OK binary:", 1, true) ~= nil)
check("reports the rustel version", report:find("OK version", 1, true) ~= nil)
check("checks the audio output", report:find("Audio", 1, true) ~= nil)
vim.cmd("bwipeout!")

section("filetype and LSP")
vim.cmd("edit " .. file)
local buf = vim.api.nvim_get_current_buf()
check("filetype is strudel", vim.bo.filetype == "strudel", vim.bo.filetype)
check("keymaps attached", vim.fn.maparg("<C-CR>", "n") ~= "")
wait(5000, function()
  return #vim.lsp.get_clients({ bufnr = buf, name = "rustel" }) > 0
end)
check("rustel LSP attached", #vim.lsp.get_clients({ bufnr = buf, name = "rustel" }) > 0)

section("broken code at startup")
p.eval(buf)
wait(20000, function()
  return p.state().last_error ~= nil
end)
check("reports the error", p.state().last_error ~= nil)
check("status is error", p.status_kind() == "error", p.status_kind())
check("buffer diagnostic", #rustel_diags() == 1)

section("fixing it starts playback, with lanes")
set({ '$: s("bd*4")', "", 'hats: s("hh*8")' })
p.eval(buf)
wait(8000, function()
  return p.state().playing and #p.lanes() == 2
end)
wait(1500)
check("playing", p.status_kind() == "playing", p.status_kind())
check("diagnostic cleared", #rustel_diags() == 0)
check("two lanes", #p.lanes() == 2)
check("statusline shows bpm", p.status_text():find("120bpm", 1, true) ~= nil, p.status_text())

section("live highlighting")
local h = require("rustel.highlight")
local function lit(ms)
  local seen = {}
  local t0 = vim.uv.hrtime()
  while (vim.uv.hrtime() - t0) / 1e6 < ms do
    vim.wait(20)
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, h.ns_hl, 0, -1, { details = true })) do
      local ok, t = pcall(vim.api.nvim_buf_get_text, buf, m[2], m[3], m[4].end_row, m[4].end_col, {})
      if ok then
        seen[t[1]] = true
      end
    end
  end
  return seen
end
local seen = lit(2500)
check("tokens flash while playing", seen.bd and seen.hh, vim.inspect(vim.tbl_keys(seen)))
vim.api.nvim_buf_set_text(buf, 0, 0, 0, 0, { "/* edited */ " })
seen = lit(2000)
check("highlights follow edits made without re-evaluating", seen.bd and seen.hh)
vim.api.nvim_buf_set_text(buf, 0, 0, 0, 13, { "" })

section("mute / solo / tempo")
vim.api.nvim_win_set_cursor(0, { 3, 2 })
p.mute()
check("mute lane under cursor", p.state().muted[1] == true)
check("mute mark on line 3", #vim.api.nvim_buf_get_extmarks(buf, p.ns_lanes, { 2, 0 }, { 2, -1 }, {}) == 1)
p.solo("0")
check("solo lane 0", p.state().solo == 0)
p.tempo("+10")
wait(3000, function()
  return p.current_bpm() == 130
end)
check("tempo +10", p.current_bpm() == 130, p.current_bpm())

section("runtime error keeps the previous score")
set({ "// ñandú", '$: s("bd*4").nope()', "", 'hats: s("hh*8")' })
p.eval(buf)
wait(6000, function()
  return p.state().last_error ~= nil
end)
wait(3000, function()
  local d = rustel_diags()[1]
  return d and d.lnum == 1 and d.col == 13
end)
local d = rustel_diags()[1]
check("status is warn", p.status_kind() == "warn", p.status_kind())
check(
  "diagnostic points at `nope` (byte offsets past UTF-8)",
  d and d.lnum == 1 and d.col == 13 and d.end_col == 17,
  d and (d.lnum .. ":" .. d.col .. "-" .. tostring(d.end_col))
)
p.mute("hats")
wait(800)
check("a control command does not clear the error", #rustel_diags() == 1)

section("reload clears the error")
set({ '$: s("bd*2")', "", 'hats: s("hh*8")' })
p.eval(buf)
wait(6000, function()
  return p.state().last_error == nil
end)
check("error cleared", p.state().last_error == nil and #rustel_diags() == 0)
p.unmute_all()
check("unmute all", vim.tbl_isempty(p.state().muted) and p.state().solo == nil)

section("stop")
p.stop()
wait(5000, function()
  return not p.running()
end)
check("stopped", not p.running())
check("status empty", p.status_text() == "")

section("export")
local sm = require("rustel.samples")
sm.export({ dir .. "/take.wav", "2" })
sm.export({ dir .. "/take.mid", "2" })
wait(30000, function()
  return vim.uv.fs_stat(dir .. "/take.wav") and vim.uv.fs_stat(dir .. "/take.mid")
end)
check("wav exported", vim.uv.fs_stat(dir .. "/take.wav") ~= nil)
check("midi exported", vim.uv.fs_stat(dir .. "/take.mid") ~= nil)

section("samples")
local n
sm.list(function(l)
  n = #l
end)
wait(10000, function()
  return n
end)
check("sample list loads", (n or 0) > 100, n)

io.write(string.format("\n%d passed, %d failed\n", passed, failures))
vim.fn.delete(dir, "rf")
vim.cmd(failures == 0 and "qa!" or "cq!")
