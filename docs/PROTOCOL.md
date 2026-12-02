# rustel protocol notes

What rustel.nvim relies on, verified against **rustel 0.1.12** (Linux, PipeWire). rustel's own docs:
`docs/cli.md` and `docs/integrations.md` in the [rustel repo](https://github.com/tzfm/rustel).
If you find rustel behaving differently in a newer version, please open an issue.

## Process

```sh
rustel play song.strudel --watch --ui-events --no-update-check [--output silent] [--no-save-session]
```

- Startup takes a few seconds (sample warm-up, device settle). The file watcher is only armed after
  `{"live":{"status":"started",...}}`; **writes before that are not picked up**, so the plugin rewrites the
  file once started if an evaluation happened in the meantime.
- If the file is broken at startup, rustel still starts (`"generation":0`), emits `live_error`, and then
  repeats `live_recovered` every ~0.5 s until a valid score arrives.
- Stopping with `transport stop` exits with **code 1** (`"outcome_kind":"cancelled"`), which is normal.
  130 / 143 are SIGINT / SIGTERM.
- `--output silent` runs without an audio device (used by the tests).
- Sessions are recorded to `~/.rustel/sessions` unless `--no-save-session`.

## stdin: `ui_control` (NDJSON, one object per line)

```json
{"ui_control":{"version":1,"kind":"transport","action":"stop","request":"r1"}}
{"ui_control":{"version":1,"kind":"transport","action":"restart","request":"r2"}}
{"ui_control":{"version":1,"kind":"tempo","bpm":128,"request":"r3"}}
{"ui_control":{"version":1,"kind":"lane_mute","lane":1,"muted":true,"request":"r4"}}
{"ui_control":{"version":1,"kind":"lane_solo","lane":0,"request":"r5"}}
{"ui_control":{"version":1,"kind":"lane_solo","lane":null,"request":"r6"}}
```

- `tempo.bpm` maps to `cps = bpm / 240`.
- `lane_solo` with `"lane": null` clears the solo.
- Mute state and command-set tempo **persist across reloads**; a `setcps()` in the code wins over the command.
- Every command is acknowledged on stdout:
  `{"ui_control_ack":{"version":1,"request":"r4","accepted":true,"generation":2}}`
  (`accepted:false` comes with a `message`).
- Control commands **bump `generation`** and trigger a new `ui_layout`, so a generation change does *not*
  mean the code was reloaded.

## stdout

- `ui_layout` (v2): `generation`, `source_revision` (**sha256 of the file bytes** rustel loaded), `mini_locations` (`[[from,to],...]`), `sliders`, `visuals`,
  and `lanes`: `[{"id":0,"label":"$","line":1},{"id":1,"label":"hats","line":3}]`.
  Lanes come from `$:` / `name:` blocks; `id` is 0-based, `line` is 1-based.
- `ui_events` (v2), several per second:
  ```json
  {"ui_events":{"version":2,"device_time":4.67,"cycle":-0.08,"cps":0.5,"generation":1,"source_revision":"…",
    "dropped":0,"events":[{"onset_id":0,"generation":1,"whole_begin":"0/1","whole_end":"1/4",
    "part_begin":"0/1","part_end":"41/250","target_time":4.85,"duration_seconds":0.5,
    "value":"s:bd gain:0.8","gain":0.8,"lane":0,"sound":"bd","context":[[3,5]]}]}}
  ```
  `context` / `mini_locations` are **absolute byte offsets into the file, 0-based, end-exclusive** (verified
  with non-ASCII text before the tokens). An event's `context` ranges are always among the layout's
  `mini_locations`. The batch's `source_revision` tells which score the events belong to.
  Events are scheduled ahead (about 0.2–0.5 s): compare `target_time` with `device_time`.
- `ui_control_ack`, see above.

## stderr (NDJSON status)

- `live`: `{"status":"started","generation":1,...}` / `{"status":"stopped",...}`
- `reload`: `{"status":"installed","generation_before":1,"generation_after":2,...}`: the only reliable
  "reload succeeded" signal.
- `reload`: `{"status":"rejected","error_kind":"evaluation","message":"javascript: TypeError: not a function - line 3"}`
- `live_error`: `{"kind":"evaluation","message":"...","recoverable":true}`: evaluation failed while nothing valid
  was playing (e.g. at startup).
- Also: `audio`, `sample_warmup`, `device_settle`, `score_active` (base64 source), `live_load`,
  `live_recovered`, `session_recording`.

The `line N` in runtime error messages points at the **end of the statement**, not the failing call. For a
precise range, run:

```sh
rustel check song.strudel --json
{"check":{"level":"value","line":3,"from":28,"to":32,"message":"unknown function `nope` - did you mean `note`?"}}
{"check":{"level":"error","line":4,"message":"javascript: TypeError: not a function - line 4"}}
```

`from` / `to` are **byte** offsets into the file.

## LSP

`rustel lsp --stdio` advertises `completionProvider`, `hoverProvider`, `signatureHelpProvider`,
`documentFormattingProvider`, `documentRangeFormattingProvider` and publishes diagnostics for syntax errors,
mini-notation parse errors and unknown functions (as warnings). It does not run code, so runtime errors only
come from `rustel play`.

## Samples

- `rustel samples list --json`: `{ "packs": [...], "sounds": [{ "pack", "sound", "variants", "category",
  "cache_state", ... }] }`. About 1700 sounds, about 0.1 s.
- `rustel samples audition --stdio`: keeps one audio output open; accepts
  `{"ui_control":{"version":1,"kind":"audition","sound":"bd","n":2,"gain":0.8,"request":"a1"}}` and
  `audition_stop`. Acks on stdout (`"message":"loading"` while fetching). Closing stdin exits the worker.

## Export

```sh
rustel export song.strudel -o take.wav --cycles 16 [--format midi|mp3|wav|...] [--stems]
```
