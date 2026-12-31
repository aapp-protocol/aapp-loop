# 🏛️ System Architecture Overview

> **Rule for All Agents:** Read this document at the start of every session to align with the core design patterns, structural choices, and technology rules of this project. Do NOT introduce frameworks, libraries, or global state patterns that violate this blueprint.

---

## 🚀 1. Executive Summary & Philosophy
* **Primary Purpose:** `aapp-loop` works through frozen AAPP plans and queued issues unattended. An implementer agent does the work, a second agent reviews the implementation, in a bounded number of rounds.
* **Core Pillars:**
  * **Implementation Review Only:** A design is reviewed before the freeze, in the plan's RFC, never here.
  * **Results, Not Reports:** The loop's own test run, the commit and a valid verdict decide, never an agent's word.
  * **Bounded and Safe to Stop:** Rounds, tries and items are limited; an interrupted item keeps its worktree and can be taken up again.
  * **Core Perl First:** Perl core modules, and the kit's code loaded, never copied.

---

## ⚙️ 2. Technology Stack & Runtime
* **Core Language Runtime:** Perl 5.26 or later (core modules only).
* **The kit:** loaded at run time, from the `aapp` on `PATH` or from `kit <path>`; its verbs run as `aapp` subprocesses, and its document parsers (`AAPP::Doc::Plan`, `AAPP::Doc::Head`) are reused directly.
* **Agents:** the vendor CLIs `agy` and `claude`, installed and signed in by a person.
* **Dependencies:** Perl core modules, and Git. The rule for others is in `.agents/PROJECT.MD` §3.

---

## 📂 3. Global Structural Mapping
```text
├── aapp-loop                      # Executable entry point
├── lib/AAPP/
│   ├── Loop.pm                    # CLI parsing, pre-flight, queue loop, rounds and tries
│   └── Loop/
│       ├── OS.pm                  # Single OS detection, paths, sudo/doas builders, account helpers
│       ├── Kit.pm                 # Locates and loads the AAPP kit
│       ├── Config.pm              # Reads, validates and proposes loop.conf
│       ├── Runner.pm              # Starts, monitors and stops CLI subprocesses
│       ├── Signing.pm             # GIT_CONFIG_COUNT signing env and test signature
│       ├── State.pm               # Local events.jsonl, item state, turn logs, summary
│       ├── Item.pm                # Prompts, gate A/B, verdict/request checks, AAPP::Doc::Plan bridge
│       ├── Vendor.pm              # Vendor lookup and account-error matching
│       └── Vendor/
│           ├── Antigravity.pm     # agy CLI adapter (stdin text mode, stream-json)
│           └── Claude.pm          # claude CLI adapter (stream-json, unifiedWindows quota)
├── libexec/
│   ├── gpg-sign                   # Non-interactive gpg signing wrapper
│   └── passphrase                 # Prints first line of passphrase_cmd (also SSH_ASKPASS)
├── scripts/
│   ├── install                    # Idempotent local host installer and safe uninstaller
│   └── live-trial                 # Throwaway SSH-signed repo helper for live verification
├── templates/loop/
│   ├── implementer.md             # Fixed implementer prompt instructions
│   └── reviewer.md                # Fixed implementation reviewer prompt instructions
├── t/
│   ├── installer.t                # Installer, symlink invocation, system-kit & log-root tests
│   ├── loop.t                     # CLI, State, Item, gates, queue, templates and handoff tests
│   ├── loop_config.t              # Kit discovery and loop.conf validation tests
│   ├── loop_runner.t              # Subprocess, quoting, large stdin, UTF-8 split and stop tests
│   ├── loop_signing.t             # SSH signing and passphrase_cmd tests
│   ├── loop_vendor.t              # Vendor command-building and output parsing tests
│   └── os.t                       # Cross-OS detection, paths, sudo/doas & account helper tests
├── README.md                      # Concise landing page and quick start
├── docs/
│   ├── guides/
│   │   └── manual.md              # Full operator manual
│   └── reference/
│       ├── configuration.md       # loop.conf layers, sections, and template example
│       └── logging.md             # Per-turn logs, events.jsonl schema, and monitoring
├── CHANGELOG.md                   # Public release notes & keep-a-changelog ledger
├── ARCHITECTURE.md                # High-level architecture and invariants
├── .plans/                        # Isolated planning worktree (mounted on orphan branch)
├── .agents/                       # Agent behavioral contracts & codemap worktree
├── .claude/                       # Gitignored Claude Code bridge (symlinked to .agents/)
└── .githooks/                     # Blast radius enforcement worktree
```

---

## 🔄 4. How It Works Under the Hood

### Execution Lifecycle
```text
CLI args -> Pre-flight -> Collect queue (issues before plans for `all`)
                              │
                              ▼
                    For each item (up to max_items / limit):
                      1. Quota check (fresh agy usage per model group; claude cache)
                      2. Pre-start check (skip dirty .agents targets; skip unnamed active plans)
                      3. Start/resume worktree (`aapp plan start` / `aapp issue fix`)
                      4. Resolve base_commit (`AAPP::Doc::Plan->base()` or merge-base)
                      5. Round loop (1 .. max_rounds):
                           ├─ Implementer turn (1 .. max_tries, test_signature before each)
                           │    ├─ `NEEDS PERSON:` -> stop item as `blocked`
                           │    ├─ Plan `BLOCKED` by hotfix -> stop item as `blocked`
                           │    ├─ Pending amendment requests -> Request turn (no round used,
                           │    │    capped by max_request_turns; heading -> `blocked`)
                           │    └─ `AGENTS READY:` -> commit .agents target files, tick §3 tasks
                           ├─ Gate A (loop-owned checks):
                           │    ├─ Commit recorded (and beyond base for issues)
                           │    ├─ Clean worktree, no dirty .agents target files
                           │    ├─ Plan is Implemented; no pending/unused approved requests
                           │    ├─ Non-empty diff from base_commit..HEAD
                           │    └─ `aapp.testCommand` passes
                           ├─ Reviewer turn (1 .. max_tries, read-only, JSON schema)
                           ├─ Gate B (loop-owned checks):
                           │    ├─ Valid JSON verdict matching current commit
                           │    ├─ No open findings; all declined findings accepted
                           │    └─ `aapp review check` clear (plans)
                           └─ On failure: flag findings (`aapp review flag` / `fix-<num>.md`)
                                and continue to round 2 (else `capped`)
                      6. Handoff: `can_land()` -> `aapp done` / `aapp issue close`, else leave
                         as `implemented` / `ready-to-close`. State removed only on landing.
```

### Subprocess & Stream Safety (`Runner.pm`)
- **No shell:** Every process is started via `fork` + `exec { $cmd->[0] } @$cmd` in its own session (`POSIX::setsid`) and process group (`POSIX::setpgid`).
- **No pipe deadlocks:** `start()` sets `stdin` non-blocking, and `wait()` multiplexes `stdin` writes with `stdout`/`stderr` reads using `IO::Select`.
- **UTF-8 safety:** `stdout` and `stderr` are buffered as raw bytes (`out_raw`, `err_raw`) and decoded as a whole once complete, preventing corruption when multi-byte characters cross an 8 KB read boundary.
- **Safe Ctrl-C:** `stop()` sets `$h->{stopped} = 1`, sends `TERM` to the process group, waits up to `grace` seconds, then sends `KILL` without closing the fds that `wait()` is selecting on.

### Signing Isolation (`Signing.pm`, `libexec/*`)
- When `commit.gpgsign = true`, `prepare()` validates `[signing]` (requiring mode `0600` and outside-repo location for SSH keys) and exports `GIT_CONFIG_COUNT`/`KEY`/`VALUE` to every subprocess so no repository git config is ever modified.
- `libexec/passphrase` runs `passphrase_cmd` as an argv list (no shell) and prints only its first line; the passphrase never enters arguments, logs, or events.
- `libexec/gpg-sign` clears `FD_CLOEXEC` on the passphrase pipe fd and preserves `STDIN` so `gpg` receives git's commit data directly.
- `test_signature()` runs `git commit-tree -S HEAD^{tree}` at pre-flight and before every turn without creating commits or moving refs.
- When `[isolation]` is configured, vendor CLIs run via `AAPP::Loop::OS::build_user_swap_cmd` (`sudo -n -H -u <agent_user> -- /usr/bin/env ...` or `doas -n -u <agent_user> -- /usr/bin/env ...`, never `sudo -E`) with an explicit env allowlist, and `Runner::stop()` delegates signal escalation to `AAPP::Loop::OS::build_user_kill_cmd`. Implementer turns receive only a short-lived Unix domain socket (`AAPP_LOOP_SIGN_SOCK`) served by a forked `AAPP::Loop::SignProxy` child using length-prefixed `(format, payload)` frames (`64 KiB` max payload, `max_signs_per_turn` cap) and `libexec/sign-client` (SSH `<file>.sig` and OpenPGP `--status-fd` + `SIG_CREATED`). Reviewer turns, request turns, and Gate A `aapp.testCommand` runs execute as `<agent_user>` with `isolated_env()` (no signing socket or secrets). Private keys, `passphrase_cmd`, and `state/<item-id>.json` never leave `aapp-loop`.
- **`.git/config` SHA-256 verification:** before and after every isolated `<agent_user>` turn, `AAPP::Loop::hash_git_config()` hashes raw `.git/config` bytes (plus `[include]`/`[includeIf]` and `config.worktree` when enabled) directly in Perl via `Digest::SHA` without invoking `git`, refusing symlinks. On mismatch, the loop logs `config_tamper` and halts immediately (exit `1`) before running `git` or `aapp` as `<loop_user>`. Residual limits: `.githooks/` must remain non-writable by `<agent_user>`, and a detached background process left by `<agent_user>` could theoretically race the check (TOCTOU).

### Kit Reuse & Local Records (`Item.pm`, `State.pm`)
- Plan headers (`Base`), §3 task counts/open tasks, and §2/§4 section text are read through the kit's `AAPP::Doc::Plan` / `AAPP::Doc::Head` rather than custom regexes.
- `json` output from `aapp` is decoded with `JSON::PP->new->decode` (not `decode_json`) because `Runner.pm` already decodes stdout into Perl characters.
- All loop records live outside the repository under `<log-root>/<repo-id>/` (`events.jsonl`, `state/<item-id>.json`, `turns/<id>-r<round>-<role>-t<try>.log`). Default `<log-root>` is `/var/log/aapp/loop` for UID 0, else `$XDG_STATE_HOME/aapp/loop` (falling back to `$HOME/.local/state/aapp/loop`), overridable via `[logs].dir`. Issue notes and passphrases are never written to `events.jsonl`.
- Kit settings used by the loop (`aapp.testCommand`, `planWorktrees`, `governance`, `governanceHandler`, `integrate`, `issueAutoClose`, commit/changelog/fix limits) are snapshotted once at startup via `AAPP::Loop::_load_kit_settings()` and held for the entire run; active read-only settings are surfaced in `implementer_prompt()`.
- Configuration merges up to three layers key-by-key in order: `<sys_conf_dir>/loop.conf` → `<sys_conf_dir>/loop/<repo-id>/loop.conf` → explicit CLI `config <path>`. `[commands].allow` replaces lower layers; `[commands].allow_extra` appends.

### Limits & Stop Rules
- `max_rounds` (1–2), `max_tries` (1–5), `max_request_turns` (≥ 1, per item, batched per turn, does not consume a round), `max_items` (≥ 1), `min_quota_plan` / `min_quota_issue` (0–100%).
- Run stops immediately on account error (signed out, quota exhausted, signing failure), Ctrl-C, or two consecutive `failed` items.
- Low quota or a pause starts no further items and exits `75` (`EX_TEMPFAIL`), with the reason in `run_end`; a pause found at startup also exits `75`. `_run_exit_code()` sets the precedence: signal or tampering, then `1` for a bad item, then `75`, then `0`. Reaching `max_items` stays `0`.
- With `aapp.planWorktrees = off`, plans stop after one unarchived item; issues stop after one item left open.

---

## 🚦 5. Invariant Architectural Rules
1. **Zero Reinvention:** Always check `CODEMAP.md` and the kit's `AAPP::Doc::*` modules before writing helpers or parsers.
2. **The Kit Decides:** The loop uses the kit's own verbs and gates. It never changes the target repository's `aapp.*` settings or its `.agents/`.
3. **No Agent Judges Its Own Work:** An implementer never reviews its own work and never approves its own amendment request.
4. **Fail Closed:** What is missing, unclear or unfinished is never counted as passed.
5. **Nothing Left Running:** Stopping the loop ends the agent it started and the commands of that agent.
6. **Documentation Synchronization:** Every implementation introducing new files, interfaces, or architectural contracts must update `ARCHITECTURE.md` and `.agents/CODEMAP.md`.
