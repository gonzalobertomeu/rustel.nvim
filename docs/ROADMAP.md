# Roadmap

## Goal

Bring the strudel.cc live coding experience into Neovim **without a browser and without a terminal pane**,
using [rustel](https://github.com/tzfm/rustel) (native Rust Strudel engine) as the audio backend.

## Design

rustel has no daemon or network API for playback, but `rustel play <file> --watch --ui-events` exposes
everything an editor needs:

| Need | rustel feature |
|---|---|
| Evaluate code | `--watch` hot-reloads the file on save; a failed reload keeps the last good score playing |
| Control from another process | `--ui-events` reads `ui_control` NDJSON on stdin: transport, tempo, lane mute/solo, sliders, audition |
| Feedback | stdout carries `ui_events` (cycle, cps, events with source ranges) and `ui_layout` (lanes); stderr carries status |
| Language support | `rustel lsp --stdio`: completion, hover, signature help, diagnostics |
| Rendering | `rustel export` to WAV / MIDI / MP3 |

So the plugin runs one `rustel play` per playing buffer as a Neovim job, writes the file to evaluate, talks
NDJSON over stdin, and parses stdout/stderr into notifications, diagnostics, statusline and highlights.
See [PROTOCOL.md](PROTOCOL.md) for the protocol details verified against rustel 0.1.12.

## Phases

### ✅ Phase 0: install and verify rustel

- Install rustel, check audio (`rustel doctor`, `rustel devices`).
- Capture the real `--ui-events` protocol and verify the LSP.
- Learnings (startup delay, offsets, exit codes…) recorded in [PROTOCOL.md](PROTOCOL.md).

### ✅ Phase 1: minimum playable

- `strudel` filetype for `*.strudel`, JavaScript tree-sitter highlighting, `//` comments.
- LSP: `rustel lsp --stdio` via `vim.lsp.config` / `vim.lsp.enable`.
- `:RustelPlay`, `:RustelStop`, `:RustelToggle`, `:RustelEval`, `:RustelLog`; buffer-local keymaps.
- Unnamed buffers play from a scratch file in `stdpath("cache")`.
- Evaluations made while rustel is still warming up are re-sent once its watcher is armed.

### ✅ Phase 2: errors and status

- Rejected code becomes a buffer diagnostic (source `rustel`), positioned with `rustel check --json`
  (the runtime message's line points at the end of the statement).
- Handles code that is already broken at startup (`live_error`, generation 0).
- Statusline text + lualine component: cycle, bpm, playing / previous-score / error states.

### ✅ Phase 3: live control

- `:RustelTempo` (absolute / relative), `:RustelRestart`.
- `:RustelMute`, `:RustelSolo`, `:RustelUnmuteAll` per lane (cursor, id or label), with inline markers.
- `:RustelSamples`: snacks picker over `rustel samples list`, live preview via `rustel samples audition --stdio`.
- `:RustelExport` to WAV / MIDI / MP3.
- Reload success detected via `reload` status `installed` (control commands also bump `generation`).

### 🔜 Phase 4: highlight what's playing

Like strudel.cc: flash each mini-notation token in the buffer when its event sounds.

- Each `ui_events` event carries `context` (absolute byte ranges into the file) and `target_time`;
  `device_time` gives the clock to compare against.
- Schedule an extmark highlight at `target_time - device_time` (+ configurable latency offset) and clear it
  after `duration_seconds`.
- Map ranges to the *buffer*, not the file: ignore events whose `source_revision` / generation doesn't match
  the text in the buffer (the user may have edited since).
- Keep it cheap: batch per frame, cap concurrent marks, make it toggleable.
- Optional: per-lane activity indicator in the sign column using `ui_layout.lanes`.

## Ideas / later

- Sliders: `ui_layout.sliders` + `ui_control` `slider` → adjust numbers under the cursor live.
- Evaluate only the visual selection or the block under the cursor.
- `:checkhealth rustel` (binary, version, audio device, tree-sitter parser).
- Visuals: rustel supports hydra / scopes in its studio; explore what's reachable from the CLI.
- Help docs generated from `rustel doc --all --json` (function reference inside Neovim).
- Packaging: rockspec / luarocks, a vimdoc generator, CI on macOS.
