# Logging & Headless Monitoring Reference

**Docs:** [README](../../README.md) · [Operator Manual](../guides/manual.md) · [Configuration](configuration.md) · **Logging & Monitoring** · [Architecture](../../ARCHITECTURE.md)

**On this page:** [Files and Layout](#files-and-layout) · [Per-Turn Logs](#per-turn-logs) · [Resume State](#resume-state) · [Headless Monitoring](#headless-monitoring) · [Terminal Output Sample](#terminal-output-sample) · [Events Schema](#events-schema)

The loop keeps its records outside the target repository, under `<log-root>/<repo-id>/`, so they are never committed:

- **`<log-root>`** is `[logs].dir` if set; the installer sets it to `/var/log/aapp/loop`. Otherwise it is `/var/log/aapp/loop` for root, and `$XDG_STATE_HOME/aapp/loop` or `$HOME/.local/state/aapp/loop` for other users.
- **`<repo-id>`** is the repository's directory name plus a short hash. `aapp-loop models` prints it.

## Files and Layout

| Path in `<log-root>/<repo-id>/` | Contents |
| :--- | :--- |
| `turns/<id>-r<round>-<role>-t<try>.log` | The raw output (`stdout` and `stderr`) of one vendor CLI call. |
| `events.jsonl` | Everything that happened in this repository's runs, one JSON object per line. It never contains issue notes or passphrases. |
| `state/<item-id>.json` | The progress of an unfinished item. |

### Per-Turn Logs

Each time the loop calls a vendor CLI, it writes the output to its own file. The name says which call it was:

- **`<id>`:** the plan or issue, such as `P-1`.
- **`r<round>`:** the review round (`r1`, `r2`).
- **`<role>`:** `implementer`, `reviewer`, or `request`.
- **`t<try>`:** the attempt within that turn (`t1`, `t2`, up to `max_tries`).

Existing logs are never overwritten. If a name is already taken, for example after a resume or an amendment request, the new file gets a number: `P-1-r1-implementer-t1-2.log`.

To find the log of a failed attempt, look at `log_path` in its `turn_end` event.

### Resume State

`state/<item-id>.json` stores an item's round, tries, and other counters, so that an interrupted run can continue where it stopped. The loop deletes the file when it lands or closes the item itself. If you run `aapp done` or `aapp issue close` by hand, the file stays, and you can delete it.

Old counters can also cause trouble after a trial run, for example by reaching `max_request_turns` at once. Deleting the file resets them.

## Headless Monitoring

To watch an unattended run, follow `events.jsonl`. The kit's own log (`aapp.logFile`) receives the same events, but wraps each one in another object, which makes them harder to filter.

| Event | What it tells you |
| :--- | :--- |
| `turn_end` with `"ok":false` | One CLI call failed. Check `exit_code`, and open `log_path` for the error or denied command. |
| `turn_retry` | An attempt failed or gave an invalid answer, and the loop is trying again. |
| `gate_check` with `"ok":false` | The loop's own checks failed (gate `A`), or the review was not clean (gate `B`). |
| `config_tamper` | `.git/config` or a file it includes changed during an isolated agent turn, or could not be checked. The run stops with exit code `1`. |
| `signal` | The run was told to stop, by Ctrl-C or `SIGTERM`. |
| `item_skip` | An item was not run; `reason` says why. |
| `item_end` | An item finished. `capped`, `blocked`, `failed`, and `interrupted` need attention; see [Outcomes](../guides/manual.md#outcomes). |
| `run_end` | The run finished. See [Exit Codes](../guides/manual.md#exit-codes). If low quota or a pause stopped the run early, `reason` says which; the exit code is then `75`, unless an item ended badly or the run was stopped. A repository that is already paused at the start also exits with `75`, but writes no events. |

A long turn can go without new events. Meanwhile, the loop prints a `still running` line to `stderr` about every 10 seconds, for every role. If those lines stop too, check the process. A turn's log file is written only when the turn ends.

### Examples

Run these in `<log-root>/<repo-id>/`. They need `jq`.

Follow problems as they happen:

```sh
tail -F events.jsonl | jq --unbuffered -c 'select(.ok == false or .event == "config_tamper" or .event == "signal")'
```

List failed calls and their logs:

```sh
jq -r 'select(.event == "turn_end" and .ok == false) | [.ts, .id, .role, .log_path] | @tsv' events.jsonl
```

List items that need attention:

```sh
jq -c 'select(.event == "item_end" and (.outcome | IN("capped", "blocked", "failed", "interrupted"))) | {ts, id, outcome, reason}' events.jsonl
```

## Terminal Output Sample

Progress lines go to `stderr`, and the final summary goes to `stdout`. This run used `max_tries = 2`:

```text
[aapp-loop] preflight ok (config=/etc/aapp/loop.conf)
[aapp-loop] item P-1: start (plan, worktree=.workspace/P1)
[aapp-loop] item P-1 r1 implementer try 1/2 (claude:sonnet)
[aapp-loop] item P-1 r1 progress: 1/2 tasks done (last=user)
[aapp-loop] item P-1 r1 implementer try 1: ok (28s, tokens=3437)
[aapp-loop] item P-1 r1 request try 1/2 (antigravity:gemini-4-neon-medium)
[aapp-loop] item P-1 r1 request try 1: ok (9s)
[aapp-loop] item P-1 r1 request R1: approved (<reason>)
[aapp-loop] item P-1 r1 implementer try 1/2 (claude:sonnet)
[aapp-loop] item P-1 r1 progress: 2/2 tasks done (last=assistant)
[aapp-loop] item P-1 r1 implementer try 1: ok (20s, tokens=2443)
[aapp-loop] item P-1 r1 gate A: ok
[aapp-loop] item P-1 r1 reviewer try 1/2 (antigravity:gemini-4-neon-medium)
[aapp-loop] item P-1 r1 reviewer try 1: still running (10s, last=read_file)
[aapp-loop] item P-1 r1 reviewer try 1: ok (22s, verdict=clean)
[aapp-loop] item P-1 r1 gate B: ok
=== aapp-loop summary ===
config: /etc/aapp/loop.conf
items: 1
  P-1           implemented     rounds=1  tries=3
    next: aapp done P-1
```

## Events Schema

Each line in `events.jsonl` is one JSON object. These keys come first, in this order, when the event has them. Any other keys follow in alphabetical order:

```text
ts, event, id, type, role, round, try, vendor, model, ok, outcome, exit_code, duration_s, tokens
```

Common event types: `run_start`, `preflight`, `item_start`, `item_skip`, `turn_start`, `task_done`, `turn_end`, `turn_retry`, `request_decision`, `agents_commit`, `gate_check`, `config_tamper`, `handoff`, `signal`, `item_end`, `run_end`.

### `events.jsonl` Sample

This sample is shortened: the second implementer turn and the reviewer turn are left out.

```json
{"ts":"2026-12-29T00:37:20Z","event":"run_start","config":"/etc/aapp/loop.conf","explicit":false,"mode":"plans"}
{"ts":"2026-12-29T00:37:23Z","event":"preflight","ok":true}
{"ts":"2026-12-29T00:37:25Z","event":"item_start","id":"P-1","type":"plan"}
{"ts":"2026-12-29T00:37:26Z","event":"turn_start","id":"P-1","role":"implementer","round":1,"try":1,"vendor":"claude","model":"sonnet"}
{"ts":"2026-12-29T00:37:49Z","event":"task_done","id":"P-1","done":1,"elapsed_s":23,"task":1,"total":2}
{"ts":"2026-12-29T00:37:54Z","event":"turn_end","id":"P-1","role":"implementer","round":1,"try":1,"vendor":"claude","model":"claude-sonnet-5-6","ok":true,"exit_code":0,"duration_s":28,"tokens":3437,"log_path":"<log-root>/<repo-id>/turns/P-1-r1-implementer-t1.log"}
{"ts":"2026-12-29T00:37:55Z","event":"turn_start","id":"P-1","role":"request","round":1,"try":1,"vendor":"antigravity","model":"gemini-4-neon-medium"}
{"ts":"2026-12-29T00:38:04Z","event":"turn_end","id":"P-1","role":"request","round":1,"try":1,"vendor":"antigravity","model":"gemini-4-neon-medium","ok":true,"exit_code":0,"duration_s":9,"log_path":"<log-root>/<repo-id>/turns/P-1-r1-request-t1.log"}
{"ts":"2026-12-29T00:38:05Z","event":"request_decision","id":"P-1","exit_code":0,"approve":true,"request":1}
{"ts":"2026-12-29T00:38:26Z","event":"gate_check","id":"P-1","round":1,"ok":true,"gate":"A"}
{"ts":"2026-12-29T00:38:48Z","event":"gate_check","id":"P-1","round":1,"ok":true,"gate":"B"}
{"ts":"2026-12-29T00:38:48Z","event":"item_end","id":"P-1","outcome":"implemented","rounds":1,"tries":3}
{"ts":"2026-12-29T00:38:48Z","event":"run_end","exit_code":0}
```
