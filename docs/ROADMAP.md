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

### ✅ Phase 4: highlight what's playing

Like strudel.cc: each mini-notation token flashes in the buffer when its event sounds.

- Every write is snapshotted with its sha256, which is rustel's `source_revision`. When a `ui_layout`
  arrives for a revision and the buffer still holds that exact text, each `mini_locations` range becomes a
  *tracking extmark*. Those marks follow the user's edits, so highlights stay correct while typing.
- Each `ui_events` event is matched to its tracking marks through `context` and scheduled at
  `target_time - device_time` (+ `latency_ms`) for `duration_seconds` (clamped).
- A token is only highlighted if the text under its tracking mark is unchanged (edited / deleted tokens stay dark).
- One ~60 fps timer adds and removes highlight extmarks; it stops when idle. Hidden buffers are skipped.
  `:RustelHighlight` toggles it.

## Since v1

- ✅ `:checkhealth rustel`: Neovim version, setup, rustel binary and version (via `rustel doctor --json`),
  audio output and realtime priority, tree-sitter parser, LSP, snacks / lualine integration.

## Ideas / later

- Per-lane activity indicator in the sign column (`ui_layout.lanes` + event `lane`).
- Calibrate `latency_ms` automatically from rustel's reported playback latency.
- Sliders: `ui_layout.sliders` + `ui_control` `slider` → adjust numbers under the cursor live.
- Evaluate only the visual selection or the block under the cursor.
- Visuals: rustel supports hydra / scopes in its studio; explore what's reachable from the CLI.
- Help docs generated from `rustel doc --all --json` (function reference inside Neovim).
- Packaging: rockspec / luarocks, a vimdoc generator, CI on macOS.
