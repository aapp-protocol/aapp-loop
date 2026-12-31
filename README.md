# aapp-loop

Works through frozen AAPP plans and queued issues unattended: an implementer agent does the work, a second agent reviews the implementation, in a bounded cycle of at most two rounds.

Part of the AAPP tooling; it needs the kit (`aapp`) and core Perl 5.26+. For internals and flow diagrams, see `ARCHITECTURE.md`.

## Implementation Review Only

`aapp-loop` reviews code written for a plan already `🔷 Frozen` or a queued issue. It never reviews, writes, or changes a design; design review happens before freeze in the plan's RFC (`aapp review draft`).

## Installation

Install the system AAPP kit first (`sudo aapp install`), then fetch, verify, and extract the `aapp-loop` release tarball as an unprivileged user before running the local installer:

```sh
curl -fsSLO https://example.invalid/aapp-loop-<version>.tar.gz
curl -fsSLO https://example.invalid/aapp-loop-<version>.tar.gz.sha256
sha256sum -c aapp-loop-<version>.tar.gz.sha256
tar -xzf aapp-loop-<version>.tar.gz
cd aapp-loop-<version>
```

Preview every action without modifying the host, then install:

```text
scripts/install dry-run
sudo scripts/install
```

Bare-token options (default subcommand is `install`):

```text
scripts/install [install] [prefix <dir>] [sysconf <dir>] [logroot <dir>] [sudoers <path>] [loop_user <name>] [agent_user <name>] [agent_group <name>] [allow-dev-kit] [dry-run]
scripts/install uninstall [prefix <dir>] [sudoers <path>] [dry-run]
```

- **Layout:** Installs `root:root` (`0755`/`0644`) into `<prefix>/share/aapp-loop` (default `/usr/local/share/aapp-loop`, honoring `AAPP_SYSTEM_PREFIX`) with a symlink at `<prefix>/bin/aapp-loop`, seeds `<sysconf>/loop.conf` (default `/etc/aapp/loop.conf`, honoring `AAPP_SYS_CONF_DIR`) with `[logs].dir = <logroot>` only when absent, creates `<sysconf>/loop/`, and creates `<logroot>` (default `/var/log/aapp/loop`, mode `0700`, owned by `<loop_user>:<loop_user>`).
- **Accounts & kit log:** Creates `<agent_group>` (`aapp-loop`), `<loop_user>` (`aapp-loop`), and `<agent_user>` (`aapp-agent`) via `groupadd`/`useradd`/`usermod` on Linux or `/usr/sbin/pw` on FreeBSD, adding both users to `<agent_group>`. When system group `aapp` exists, both users are also added to `aapp` so their kit log entries can append to `/var/log/aapp/kit.log`.
- **Privilege switch (`sudo` / `doas`):** On hosts using `sudo` (Linux, macOS, or FreeBSD with `sudo`), writes `<sudoers>` (`0440`, `Defaults:<loop_user> !use_pty`, `NOPASSWD: /usr/bin/env, /bin/kill`) and validates it with `visudo -cf` before installing. On FreeBSD/OpenBSD using `doas`, prints the exact `permit nopass` rules for `/usr/local/etc/doas.conf` or `/etc/doas.conf` without modifying existing files.
- **System kit check:** Refuses if `<prefix>/share/aapp-kit` is missing. Passing `allow-dev-kit` permits a `develop` or home kit **for trials only** (without a system kit install, guarded kit settings still come from `.git/config`).
- **Safe uninstall:** `sudo scripts/install uninstall` removes `<prefix>/share/aapp-loop`, `<prefix>/bin/aapp-loop` (only if it symlinks into `<prefix>/share/aapp-loop`), and `<sudoers>`, leaving users, configs, and logs intact.

## Commands

```text
aapp-loop plans  [ <id> ]...  [ limit <n> ] [ rereview ] [ config <path> ] [ kit <path> ]
aapp-loop issues [ <num> ]... [ limit <n> ] [ rereview ] [ config <path> ] [ kit <path> ]
aapp-loop all                 [ limit <n> ] [ rereview ] [ config <path> ] [ kit <path> ]
aapp-loop models              [ config <path> ] [ kit <path> ]
```

- `plans`: runs named plans in order, else the plans queue. Unnamed queued plans that are already `In Development` or `Implemented` are skipped.
- `issues`: runs named issues, else the work queue (plan blockers first).
- `all`: runs issues, then plans.
- `rereview`: forces a fresh review even when `HEAD` already passed Gate B clean (by default, the reviewer is skipped on an already-clean commit; history in `§7`, `events.jsonl`, and `turns/*.log` is preserved).

## Live Trial Helper (`scripts/live-trial`)

Create, run, and safely clean a throwaway SSH-signed AAPP repository for live verification with real vendor CLIs:

```text
scripts/live-trial setup [ dir <path> ] [ scenario plan|issue|both|amend ] [ impl <vendor>:<model> ] [ rev <vendor>:<model> ]
scripts/live-trial run   [ dir <path> ] [ mode plans|issues|all ] [ rereview ]
scripts/live-trial clean [ dir <path> ]
```

- Default `dir` is `aapp-loop-trial` under the system temp directory; default `scenario` is `both` (1 queued issue + 1 frozen queued plan).
- `amend` seeds a plan that needs `fmt.pl` while omitting it from Target Files so you can test `aapp amend request`.
- `clean` refuses to remove any directory without the `.aapp-loop-trial` marker file.
- `models`: queries available models, prints configured role status (`ok` / `MISSING`), and writes a proposed `loop.conf` to `<log-root>/<repo-id>/loop.conf` with `sudo install` commands for both the central and per-repo system paths. It never writes system files itself.

Exit codes: `0` when all items end `done`, `implemented`, `ready-to-close`, or `skipped`; `1` on refusal or any other outcome; `130` on Ctrl-C.

## Configuration (`loop.conf`)

Persistent configs live outside the agents' reach under `AAPP::Paths::sys_conf_dir()` (e.g. `/etc/aapp/`), owned by root and not writable by group or others. Up to three layers merge key-by-key in order:

1. **Central system config:** `<sys_conf_dir>/loop.conf`
2. **Per-repo system config:** `<sys_conf_dir>/loop/<repo-id>/loop.conf` (`<repo-id>` is `<basename>-<sha8>` from `AAPP::Loop::Kit::repo_id`, keeping `[A-Za-z0-9._-]`)
3. **Explicit CLI config:** `config <path>` (skips the ownership check for tests or trials and notes the file in the summary)

Missing central or per-repo files are skipped; if no layer exists (or an explicit CLI path is missing), `aapp-loop` fails closed.

Sections:
- `[roles]`: `implementer` and `reviewer` as `<vendor>:low`, `<vendor>:high`, or `<vendor>:<model-id>`.
- `[limits]`: `max_rounds` (1–2), `max_tries` (1–5), `max_items` (≥ 1), `max_request_turns` (≥ 1, per item), `retry_wait` (seconds, `0` allowed), `min_quota_plan`, `min_quota_issue` (0–100%).
- `[commands]`: repeatable `allow = <prefix>` (replaces lower layers so per-repo configs can restrict defaults) and `allow_extra = <prefix>` (appends to lower layers). Anything covering `aapp amend approve`, `refuse`, or `decision` is refused at every layer.
- `[issues]`: `send_notes = false` (by default issue notes stay out of prompts and logs).
- `[logs]`: optional `dir = <path>` overriding the default log root (default: `/var/log/aapp/loop` for UID 0, else `$XDG_STATE_HOME/aapp/loop`, else `$HOME/.local/state/aapp/loop`). Runtime files live under `<log-root>/<repo-id>/` (`events.jsonl`, `turns/*.log`, and `state/<item-id>.json`).
- `[signing]`: optional unless `commit.gpgsign` is enabled in the target repo.
- `[vendor.antigravity]` / `[vendor.claude]`: CLI command and model/effort per tier.

Example `/etc/aapp/loop.conf` (matches `templates/loop/loop.conf.example`; run `aapp-loop models` to fill in the `antigravity` model ids):

```ini
[roles]
implementer = antigravity:low
reviewer    = claude:high

[limits]
# Max implementer->reviewer rounds per item (1-2). Exceeding leaves findings open (`capped`).
max_rounds        = 2
# Max plans/issues to attempt in a single `aapp-loop` run (>= 1). `limit <n>` overrides this.
max_items         = 5
# Max attempts per individual turn (implementer, reviewer, or request) on CLI/JSON errors (1-5).
max_tries         = 3
# Max batched amendment request turns per item across all rounds (>= 1; uses no round).
max_request_turns = 3
# Seconds to wait before retrying a failed turn (>= 0; 0 disables waiting).
retry_wait        = 60
# Minimum remaining 5-hour quota (%) required to start a plan (0-100).
min_quota_plan    = 30
# Minimum remaining 5-hour quota (%) required to start an issue (0-100).
min_quota_issue   = 15

[commands]
allow = aapp commit
allow = aapp plan commit
allow = aapp plan status
allow = aapp status
allow = aapp help
allow = aapp review fix
allow = aapp review check
allow = aapp amend request
allow = aapp amend status
allow = aapp amend deviation
allow = aapp amend withdraw
allow = aapp group spec
allow = aapp issue log
allow = aapp issue hotfix
allow = git add
allow = git status
allow = git diff
allow = git show
allow = git log
allow = prove

[issues]
send_notes = false

# Optional two-user isolation (requires sudoers rule for `agent_user`).
# [isolation]
# agent_user         = aapp-agent
# agent_group        = aapp-loop
# max_signs_per_turn = 20

[vendor.antigravity]
cmd        = agy
model_low  = <id from: aapp-loop models>
model_high = <id from: aapp-loop models>

[vendor.claude]
cmd         = claude
model_low   = sonnet
effort_low  = medium
model_high  = opus
effort_high = medium
```

Example per-repo `/etc/aapp/loop/<repo-id>/loop.conf` (run `aapp-loop models` in the repo to print its exact `<repo-id>` and `sudo install` path; only overridden keys are needed):

```ini
[limits]
max_items = 2

[commands]
# Appends to central [commands].allow without repeating the baseline commands
# (use `allow =` instead to replace the central allow list).
allow_extra = make test
allow_extra = perl -c
```

## How Amendment Requests Work

When an implementer needs a file outside the plan's `Target Files`:
1. It files `aapp amend request <id> file <path> "<reason>"` and ends the turn.
2. The loop runs a **request turn** (reviewer role) using the plan context, diff, and pending requests. Pending requests from the same turn are batched into one request turn, which consumes **no round**.
3. The loop executes `aapp amend approve <id> R<n>` or `aapp amend refuse <id> R<n> "<reason>"` under the reviewer's identity and resumes the implementer.
4. Once `max_request_turns` is exceeded for that item, it stops as `failed`. A `heading` request against a group plan always stops as `blocked` for a person.

**Limits on request turns:**
- **Default proposed value:** `3` (counted **per item** across all rounds, not per round or per request).
- **Batching:** all pending requests filed in the same implementer turn are decided together in one request turn.
- **Rounds:** request turns do **not** consume a round (`max_rounds`).
- **Retries:** each request turn gets up to `max_tries` attempts on invalid JSON or CLI errors.
- **When exceeded:** stops as `failed` with `max_request_turns (<n>) reached`.
- **Exception:** a `heading` request (group plan text) is never auto-approved; stops immediately as `blocked`.
- **Allowed range:** `max_request_turns >= 1` (no upper ceiling in `Config.pm`, unlike `max_rounds <= 2` and `max_tries <= 5`).

## Signing Key

When `commit.gpgsign` is enabled in the target repository, `[signing]` is required:

- `format = ssh` with a private key outside the repository (mode `0600`), or `format = openpgp` with a key id.
- Optional `passphrase_cmd`: any command printing the passphrase on its first line, invoked without a shell. Without it, signing runs non-interactively and fails at once if a passphrase is needed.
- Agents run as the same OS user unless `[isolation]` is configured.

## Two-User Isolation (`[isolation]`)

To keep signing keys, `passphrase_cmd`, and `state/<item-id>.json` out of the agents' reach without containers or extra packages:

1. Run `aapp-loop` as its own unprivileged user (`aapp-loop`), and vendor CLIs as a separate unprivileged user (`aapp-agent`) with its own minimal `$HOME` holding only `agy`/`claude` login tokens.
2. Share a group (`agent_group`, e.g. `aapp-loop`) on the repository and worktrees with `core.sharedRepository = group`, setgid directories, and group-writable umask (`0002` or `0007`).
3. Configure a narrow `/etc/sudoers.d/aapp-loop` rule with `Defaults:aapp-loop !use_pty` allowing `aapp-loop` to run `/usr/bin/env` and `/bin/kill` as `aapp-agent` (no `sudo -E`).
4. Add `[isolation]` to `/etc/aapp/loop.conf`:
   - `agent_user` (required when `[isolation]` is present; `root`/UID 0 refused).
   - `agent_group` (optional shared group for socket and settings dirs).
   - `max_signs_per_turn` (optional override; defaults to `max(20, open_tasks * 3 + 4)` for plans, `20` for issues; max payload `64 KiB`).
5. **Signing proxy:** only implementer turns receive `AAPP_LOOP_SIGN_SOCK` and `libexec/sign-client` (`user.signingkey = aapp-loop-sign-proxy`, `safe.directory = *`). Reviewer and request turns run with no signing socket; `aapp-loop` itself signs `.plans` commits (`review flag`, `amend approve|refuse`).
6. **Gate A test isolation:** when `[isolation].agent_user` is configured, `aapp.testCommand` runs as `<agent_user>` with `isolated_env()` (no signing socket or signing secrets), so agent-authored tests never execute with `<loop_user>`'s privileges.
7. **`.git/config` SHA-256 verification & residual limits:** before every `<agent_user>` turn (implementer, reviewer, request), `aapp-loop` hashes raw `.git/config` bytes directly in Perl (`Digest::SHA`, refusing symlinks, covering `[include]`/`[includeIf]` and `config.worktree` when enabled) and re-verifies immediately after the turn exits. On mismatch it logs `config_tamper` to `events.jsonl` and stops immediately (exit `1`) before running `git` or `aapp` as `<loop_user>`. Residual limits: keep `.githooks/` owned by `<loop_user>` or `root` (`0755`/`0644`, never writable by `<agent_user>`), and note that a detached background process left by `<agent_user>` could theoretically race the check (TOCTOU).
8. **Run-start kit settings snapshot:** `aapp-loop` reads all kit settings (`aapp.testCommand`, `planWorktrees`, `governance`, `integrate`, `issueAutoClose`, commit/changelog/fix limits) once at startup and holds that snapshot for the entire run, surfacing active read-only settings in the implementer prompt.
9. **Readability requirement:** `aapp-kit/lib` and the vendor binaries (`agy`, `claude`) must be readable/executable by `agent_user`.

## Logs & Tracing

All loop records live outside the repository under `<log-root>/<repo-id>/` (never committed):

- `turns/<id>-r<round>-<role>-t<try>.log`: raw `stdout` + `stderr` (`stream-json`) from each single CLI call.
- `events.jsonl`: append-only JSONL timeline. Never contains issue notes or passphrases.
- `state/<item-id>.json`: resume state for an open/interrupted item; removed only after landing/closing succeeds.

### Terminal Output Sample

Live progress lines (`[aapp-loop] ...`) go to `stderr` (including 10s heartbeats during reviewer and request turns); the final summary table goes to `stdout`:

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

### `events.jsonl` Schema & Key Order

Every line is a flat JSON object whose leading keys always appear in this exact order (for fast human and text-level scanning), followed by any remaining event-specific keys sorted alphabetically:

```text
ts, event, id, type, role, round, try, vendor, model, ok, outcome, exit_code, duration_s, tokens
```

Common event types: `run_start`, `preflight`, `item_start`, `item_skip`, `turn_start`, `task_done`, `turn_end`, `turn_retry`, `request_decision`, `agents_commit`, `gate_check`, `handoff`, `signal`, `item_end`, `run_end`.

### `events.jsonl` Sample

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

For headless monitoring/alerting, tail `events.jsonl` directly rather than `aapp.logFile` (the kit's `AAPP::Logger::log_event` wraps forwarded records inside `{ timestamp, seq, pid, command, event, data: { ... } }`).

## Outcomes

`done`, `implemented`, `ready-to-close`, `capped`, `blocked`, `failed`, `interrupted`, `skipped`, `not started`. Worktrees are never removed by the loop.

## Troubleshooting

- **Denied command in `agy`:** In headless mode, any command not in `commands.allow` aborts the turn. Check the denied command printed on stderr (or the turn log) and add the exact prefix if safe.
- **`max_request_turns` reached on resume:** Remove `<log-root>/<repo-id>/state/<item-id>.json` if stale counters carried over from interrupted trial runs.
- **Ctrl-C:** Sends `TERM` (then `KILL`) to the child process group, saves resume state, and exits `130`.

## Tests

```text
prove -lr t/
```
