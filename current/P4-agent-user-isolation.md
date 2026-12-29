# 🗺️ Plan P-4: Agent User Isolation
* **Created:** 2026-12-29
* **Last Refined:** 2026-12-29
* **Target Issue:** none
* **Plan ID:** P-4
* **Changelog:** Added: Isolate agent CLI turns under a dedicated OS user with a narrow local signing helper
* **Commit Mode:** microcommits
* **Changelog Mode:** plan
* **Status:** ⚡ In Development
* **Base:** `ff5122a` (develop)
* **Worktree:** .workspace/P4 (plan/P4-agent-user-isolation)
* **Commits:** `db6bc92`
<!-- AAPP-PROTOCOL:START v0.9.0 -->
<!-- AAPP-INVARIANTS v0.9.0 -->
> ### ⚡ Critical Execution Invariants (Read Before Writing Code)
> 1. **Blast Radius Lock**: You are strictly confined to the files listed under `### 📂 Target Files`. If write-guard refuses an edit, **do NOT bypass it** with shell scripts or sed — ask the user to add the file to Target Files first.
> 2. **Changelog Requirement**: Every commit touching source code **must** update `CHANGELOG.md` (or `.plans/CHANGELOG.md`). Run syntax checks and automated tests *before* updating the changelog.
> 3. **Attribution Trailer**: Respect configured repo attribution (`git config aapp.aiAttribution`: `none | lax | strict | notes`). When operating in `lax` or `strict` mode, AI commits must carry standard emailless semantic trailers (`AI-Agent:`, `AI-Vendor:`, `AI-Model:`). Synthetic emails are forbidden.
> 4. **Plan-Bound Commits**: Commit implementation with `aapp commit [ note "<text>" ] [ agent <Agent> vendor <Vendor> model <Model> ] "<msg>"` (or set `AAPP_AGENT_*`) so the plan records its commits. Never stage or commit the plan file yourself — the helper commits it alone. `aapp done` archives only recorded work.
> 5. **Mid-Execution Bugs**:
>    - *Non-blocking* (a bug, gap or stale text, including outside your Target Files): do not fix it; log it as an issue (`aapp issue log <sev> <type> file <path> [ file <path> ]... "<symptom>"`) and continue your plan.
>    - *Blocking and unrelated to this plan's change* (even in one of your own Target Files): run `aapp issue hotfix file <path> [ file <path> ]... "<symptom>"` (`plan` after `hotfix` when it clearly needs its own plan) and stop; it logs the issue, queues it and blocks this plan (in a single checkout it also stashes your uncommitted work in those files). The fix runs in the main checkout (`aapp issue fix next-blocker`).
>    - *Caused by this plan's change, or in code it must rewrite anyway*: that is plan work; fix it here.
> 6. **User Documentation Sync**: If your implementation introduces or alters user-facing behavior, CLI commands/options, configuration flags, or operational workflows, you **must** update documentation in accordance with the locations and conventions defined in `.agents/PROJECT.MD` (e.g. `MANUAL.md`, `README.md`, or `docs/`). End users and adopters must never be left guessing about new or changed system behavior. Documentation files and `.agents/PROJECT.MD` are always-allowed workspace invariants.
> 7. **Architecture & Codemap Sync**: If your implementation introduces new files, functions, CLI verbs, or alters architectural boundaries, you **must** update `ARCHITECTURE.md` and `.agents/CODEMAP.md` (or repo-root `CODEMAP.md`). Both files are always-allowed workspace invariants. A group member (`* **Group:**`) leaves both to its group plan's `## Architecture & Codemap` section, which the group's `done` applies.
> 8. **Fail-Closed Invariant**: Silent fallbacks (`|| true`, `|| pwd`, unchecked defaults, empty catch blocks) are strictly prohibited. Every operation must fail closed with a clear diagnostic unless a fallback is explicitly justified in code comments and registered under §2's Fallback Inventory.
> 9. **Execution Scratchpad (Optional Helper)**: Use `.plans/pickup/scratch/<plan-id>.md` as a shared working board when a task benefits from it—jotting notes, edge cases, or breaking a large §3 task into micro-tasks to resume across sessions or delegate to subagents (tick the §3 task only once its micro-tasks are verified). Check it when resuming if non-empty, and update its `Handoff State` before yielding. Out-of-scope findings still follow Invariant 5 at once, and anything that must last goes into the plan or a commit before done/abort removes the file; never cite the scratch file in a plan, a commit or the changelog.
> 10. **Project Rules**: Apply every rule in `.agents/PROJECT.MD` while implementing: its conventions, checks and documentation targets bind this plan as much as the invariants above.
<!-- AAPP-PROTOCOL:END -->

---

## 1. Context & Architectural Goal
Currently `aapp-loop` and the spawned vendor CLIs (`agy`, `claude`) run as the same OS user. Even though **P-3** moved configs to `<sys_conf_dir>` and runtime logs/state to `<log-root>/<repo-id>/`, an agent process running as the same user can still read the loop's signing key, invoke `passphrase_cmd`, or edit its own resume cursor (`state/<item-id>.json`).

This plan isolates three boundaries using **pure Unix users and core Perl 5.26+** (zero containers, bubblewrap, or extra dependencies):
1. **Human user:** untouched; installs/edits `/etc/aapp/loop.conf` via `sudo` and reviews landed work.
2. **`aapp-loop` (controller):** owns the signing key (`0600`), `passphrase_cmd`, and `<log-root>/<repo-id>/` (`0700`).
3. **`aapp-agent` (worker):** separate unprivileged OS user with its own minimal `$HOME` holding only `agy`/`claude` login tokens — no access to the human user's `$HOME`, the signing key, `passphrase_cmd`, or `state/<item-id>.json`.

Signing stays strictly inside `aapp-loop`: during each turn, `aapp-loop` exposes a narrow local Unix domain socket (`IO::Socket::UNIX`, core Perl) that signs git payloads on behalf of `aapp-agent`, so the private key never leaves `aapp-loop`.

---

## 2. Technical Blueprint

### A. Optional `[isolation]` Config Section (`AAPP::Loop::Config`)
- `agent_user = <username>` — required when `[isolation]` is present (fail closed if `[isolation]` omits or empties `agent_user`). When `[isolation]` is omitted, existing single-user behavior remains for local dev/trials.
- `agent_group = <group>` — optional group shared between `aapp-loop` and `agent_user` for the socket, per-turn settings dir, and shared repo/worktree access.
- `max_signs_per_turn = <n>` — optional explicit positive integer cap on signing requests accepted per turn. When unset, defaults to `max(20, open_tasks * 3 + 4)` for plans (covering code + plan commit per task plus wiggle room) and `20` for issues. Max payload size: `64 KiB`. (Note: these two bounds are internal signing-proxy safety caps rather than workflow limits under `.agents/PROJECT.MD §3`.)
- Reject `agent_user = root` or any user whose `getpwnam` resolves to UID `0` (fail closed). Validate username syntax in `Config::load` and verify `getpwnam($agent_user)` / `getgrnam($agent_group)` existence at preflight in `Loop.pm` so unit tests in `t/loop_config.t` remain portable without requiring OS accounts.
- Preserve `[isolation]` in `Config::propose()` and document commented `[isolation]` keys in `templates/loop/loop.conf.example`.

### B. Narrow Local Signing Socket (`AAPP::Loop::SignProxy` + `libexec/sign-client`)
- Uses core Perl `IO::Socket::UNIX` (no extra CPAN or OS packages).
- **Concurrency model:** `SignProxy::start()` creates a short-lived socket directory (`chmod 0750`, owned by loop user / `agent_group`) and socket (`chmod 0660`), then forks a dedicated listener child process (owned by `aapp-loop`, inheriting the loop's `$sign_env`) so signing requests are served concurrently while `Runner::wait()` is blocked on child pipes. `SignProxy::stop()` terminates/reaps the listener child and unlinks the socket and directory on turn exit or `INT`/`TERM`.
- **Wire protocol & caps:** simple length-prefixed framing carrying `(format, payload)` with max payload size `64 KiB` and per-turn request count capped at `max_signs_per_turn`. Only `ssh` or `openpgp` detach-sign of a git commit/tag object is accepted — never arbitrary commands or key export. Inside `aapp-loop`, `SignProxy` delegates signing to `ssh-keygen -Y sign` or `libexec/gpg-sign` using the loop's `$sign_env` (real key + `passphrase_cmd`).
- **Git CLI contracts (`libexec/sign-client`, mode `0755`):**
  - **SSH (`gpg.format = ssh`):** `git` requires `user.signingkey` to be set before invoking `gpg.ssh.program`. `Signing.pm` sets `user.signingkey` to a non-secret placeholder (`aapp-loop-sign-proxy`) and `gpg.ssh.program` to `libexec/sign-client`. When `git` invokes `sign-client -Y sign -n git -f <key> <buffer_file>`, `sign-client` reads `<buffer_file>`, sends `(ssh, payload)` to `AAPP_LOOP_SIGN_SOCK`, and writes the returned signature to `<buffer_file>.sig`.
  - **OpenPGP (`gpg.format = openpgp`):** `Signing.pm` sets `user.signingkey` to a non-secret placeholder (`aapp-loop-sign-proxy`) and `gpg.program` to `libexec/sign-client`. When `git` invokes `sign-client --status-fd=<n> -bsau <key>`, `sign-client` reads the payload from `STDIN`, sends `(openpgp, payload)` to `AAPP_LOOP_SIGN_SOCK`, writes the armored signature to `STDOUT`, and writes `[GNUPG:] SIG_CREATED ...` to `<status-fd>` so `git` accepts the signature.
- **Implementer turns only:** receive **no** private key path, **no** `AAPP_LOOP_PASSPHRASE_CMD`, **no** `AAPP_LOOP_PASSPHRASE_BIN`, **no** `SSH_AUTH_SOCK`, and **no** `SSH_ASKPASS`. Instead, their `GIT_CONFIG_COUNT` points `gpg.ssh.program` (SSH) or `gpg.program` (OpenPGP) to `libexec/sign-client` with `AAPP_LOOP_SIGN_SOCK=<sock-path>` (since implementers run `aapp commit` and `aapp plan commit`).
- **Reviewer & request turns:** run as `agent_user` with **no signing socket** and **no** signing env at all; `aapp-loop` itself runs and signs `aapp review flag` and `aapp amend approve|refuse` commits in `.plans` under its own `$sign_env` after parsing the JSON output. Specifically, `_run_request_turn()` must split its env into `$agent_env` (stripped, no signing) for `Runner::start()` and `$loop_sign_env` (with `%$sign_env` + reviewer identity) for `aapp_cmd('amend', 'approve'|'refuse')`.

### C. Running Vendor CLIs as `agent_user` (`AAPP::Loop::Runner` & `AAPP::Loop`)
- **Invocation & env propagation (no shell):** spawn vendor CLIs via `sudo -n -H -u <agent_user> -- /usr/bin/env KEY=VAL ... <cmd>` (direct `exec`, never through a shell), passing only an explicit allowlist of non-secret env vars (`GIT_CONFIG_COUNT`, `GIT_CONFIG_KEY_*`, `GIT_CONFIG_VALUE_*`, `AAPP_LOOP_SIGN_SOCK`, `AAPP_AGENT_*`, `REPO_ROOT`, `AAPP_REPO_ROOT`, `PATH`, `LANG`, `LC_*`, `TERM`, plus `agent_user`'s `HOME`/`XDG_*`). Never use `sudo -E`. Fail closed if `sudo -n` exits non-zero or prompts for a password.
- **Process cleanup (`Runner::stop()`):** because an unprivileged `aapp-loop` user gets `EPERM` when calling `kill()` on setuid-root `sudo` or `agent_user` children, `Runner::stop()` closes child pipes and, when `agent_user` is set (or `kill` returns `EPERM`), signals the process group via `sudo -n -u <agent_user> -- kill -TERM -$pid` (escalating to `-KILL -$pid` after grace). Document `Defaults:aapp-loop !use_pty` and the narrow `/usr/bin/env` + `/bin/kill` sudoers rules in `README.md` / `ARCHITECTURE.md` (user/sudoers creation belongs to the installer pickup item).
- **Signal handling (`Loop.pm`):** install `$SIG{TERM}` alongside `$SIG{INT}` in `main()` so active `SignProxy` sockets and `Runner` handles are cleaned up on both signals.
- **Preflight, quota, and `models` calls:** when `[isolation]` is enabled, route vendor CLI checks (`auth_status`, `_check_models_available`, `_check_quota`, `cmd_models`, and vendor binary availability) through `agent_user` (with no signing socket), since `agy`/`claude` login tokens live only in `agent_user`'s `$HOME`.
- **Temp settings file permissions (`_build_vendor_cmd`):** when isolation is enabled, create `antigravity`'s temporary `--settings` JSON file inside a `0750` `aapp-loop:<agent_group>` per-turn directory (or `chgrp` + `chmod 0640`) instead of `0600`, so `agent_user` can read it without `EACCES`.
- **Git `safe.directory` & shared worktree permissions:** include `safe.directory = *` in `GIT_CONFIG_COUNT` for isolated turns (both implementer and reviewer/request) so Git 2.35.2+ does not fail with `dubious ownership` across UIDs. Document the shared-group repo setup (`core.sharedRepository = group`, setgid directories, group-writable umask `0002`/`0007`) in `README.md` and `ARCHITECTURE.md`.
- Strip sensitive environment variables (`AAPP_LOOP_PASSPHRASE_CMD`, `AAPP_LOOP_PASSPHRASE_BIN`, `SSH_AUTH_SOCK`, `SSH_ASKPASS`, `GPG_AGENT_INFO`) from all agent turn environments.

### D. Tests & Docs (Test Inventory)
- **New:** `t/loop_sign_proxy.t` — round-trip SSH and OpenPGP (`--status-fd` + `SIG_CREATED`) signing via Unix socket + `libexec/sign-client` without exposing the private key path; payload size cap (`64 KiB`) and `max_signs_per_turn` enforcement; listener child reap and socket/dir cleanup on stop.
- **Altered:** `t/loop_config.t` — `[isolation]` parsing, fail-closed on missing `agent_user` / `root` / UID 0, `max_signs_per_turn` validation, and `propose()` preservation.
- **Altered:** `t/loop_signing.t` — proxy `GIT_CONFIG_COUNT` env builder (`user.signingkey` placeholder, `gpg.ssh.program` / `gpg.program`, `safe.directory`, secret env var stripping).
- **Altered:** `t/loop_runner.t` — isolated `sudo -n -H -u` command construction, allowlisted env propagation, and `stop()` fallback signaling (mocked without requiring real `sudo`).
- **Altered:** `t/loop.t` — `SignProxy` lifecycle around implementer turns only, reviewer/request turns receiving no signing socket, `_run_request_turn()` env split, preflight/quota routing under isolation, and readable temp settings file mode.
- **Unchanged (verified via `prove -lr t/`):** `t/loop_vendor.t`, `t/live_trial.t`.
- Document the two-user setup (`useradd`, shared group, `core.sharedRepository = group`, `/etc/sudoers.d/aapp-loop` with `!use_pty`, `/etc/aapp/loop.conf` `[isolation]`, and signing-proxy threat model) in `README.md`, `ARCHITECTURE.md`, `.agents/CODEMAP.md`, and `templates/loop/loop.conf.example`.

### 🔄 Migration & Compatibility Strategy
- **Compatibility Mode**: `Clean Break`
- **Fallback Inventory**: `None (Clean Break)`

---

## 🔨 3. Implementation Steps & Execution Checklist

### Phase 1: Config & Sign Proxy
- [x] Task 1.1: Add `[isolation]` config keys (`agent_user`, `agent_group`, `max_signs_per_turn`), fail-closed validation (require `agent_user`, reject `root`/UID 0), and `propose()` preservation in `lib/AAPP/Loop/Config.pm`; add commented `[isolation]` section to `templates/loop/loop.conf.example`.
- [x] Task 1.2: Add `lib/AAPP/Loop/SignProxy.pm` (forked core `IO::Socket::UNIX` listener child with `64 KiB` payload cap, `max_signs_per_turn` cap, SSH/OpenPGP delegation via loop `$sign_env`, and clean stop/unlink) and `libexec/sign-client` (mode `0755`, supporting both `ssh-keygen -Y sign` `<file>.sig` and `gpg --status-fd=<n>` + `SIG_CREATED`).

### Phase 2: Turn Isolation & Wiring
- [x] Task 2.1: Update `lib/AAPP/Loop/Signing.pm` to build proxy `GIT_CONFIG_COUNT` env for isolated implementer turns (non-secret `user.signingkey`, `gpg.ssh.program`/`gpg.program`, `safe.directory`, stripping key/passphrase/SSH_AUTH_SOCK vars) and non-signing `safe.directory` env for reviewer/request turns.
- [x] Task 2.2: Update `lib/AAPP/Loop/Runner.pm` (`sudo -n -H -u <agent_user> -- /usr/bin/env ...` with explicit env allowlist and `sudo` `kill` fallback in `stop()`) and `lib/AAPP/Loop.pm` (`getpwnam`/`getgrnam` preflight check, `SignProxy` lifecycle around implementer turns only, `_run_request_turn()` env split, preflight/quota/`models` as `agent_user`, group-readable `antigravity` settings file, and `$SIG{TERM}` cleanup).

### Phase 3: Verification & Documentation
- [x] Task 3.1: Add `t/loop_sign_proxy.t` and update `t/loop_config.t`, `t/loop_signing.t`, `t/loop_runner.t`, and `t/loop.t` per the §2.D Test Inventory; run `prove -lr t/`.
- [x] Task 3.2: Document two-user isolation, `[isolation]` config keys, sudoers/shared-repo requirements, and the signing proxy in `README.md`, `ARCHITECTURE.md`, and `.agents/CODEMAP.md`.

---

## 💥 4. Blast Radius & System Boundaries

### 📂 Target Files (Modifications & Additions)
- [ ] `lib/AAPP/Loop/Config.pm` -> Optional `[isolation]` section validation and preservation in `propose()`.
- [ ] `templates/loop/loop.conf.example` -> Commented `[isolation]` example section.
- [ ] `NEW FILE` -> `lib/AAPP/Loop/SignProxy.pm` -> Forked core Perl `IO::Socket::UNIX` per-turn signing server.
- [ ] `NEW FILE` -> `libexec/sign-client` -> Executable (`0755`) thin `git` signing helper (SSH + OpenPGP `--status-fd`) talking to `AAPP_LOOP_SIGN_SOCK`.
- [ ] `lib/AAPP/Loop/Signing.pm` -> Proxy env builder for isolated implementer turns and `safe.directory` env for isolated turns (zero private key / passphrase exposure).
- [ ] `lib/AAPP/Loop/Runner.pm` -> Run isolated command via `sudo -n -H -u <agent_user> -- /usr/bin/env ...` with explicit env allowlist and `stop()` signaling fallback.
- [ ] `lib/AAPP/Loop.pm` -> Preflight user/group check, `SignProxy` lifecycle around implementer turns, `_run_request_turn()` env split, preflight/quota/`models` routing as `agent_user`, readable `antigravity` settings dir, and `$SIG{TERM}` cleanup.
- [ ] `NEW FILE` -> `t/loop_sign_proxy.t` -> Unit tests for signing proxy (SSH + OpenPGP), caps, listener reap, and socket cleanup.
- [ ] `t/loop_config.t` -> Validation and `propose()` tests for `[isolation]`.
- [ ] `t/loop_signing.t` -> Proxy env builder and secret-stripping tests.
- [ ] `t/loop_runner.t` -> Isolated `sudo`/`env` invocation and `stop()` signaling tests.
- [ ] `t/loop.t` -> Isolated turn wiring, request-turn env split, preflight routing, and settings file permissions tests.
- [ ] `README.md` -> Document `[isolation]`, sudoers (`!use_pty`), shared-group repo setup, and dedicated two-user setup.
- [ ] `ARCHITECTURE.md` -> Document the signing-proxy boundary, wire protocol, and threat model.
- [ ] `.agents/CODEMAP.md` -> Register `SignProxy.pm` and `libexec/sign-client`.

### 🛑 Out of Bounds (Do Not Touch)
- [ ] `lib/AAPP/Loop/State.pm` -> External log/state layout from P-3 unchanged.
- [ ] `lib/AAPP/Loop/Vendor/` -> Vendor adapters unchanged.
- [ ] `scripts/live-trial` -> Trial helper unchanged.

### Amendments
- **DEV-1** 2026-12-29 · F5: Add read-only commands (aapp review check, aapp status, aapp group spec) to templates/loop/loop.conf.example (synced to README.md) and document agent_user readability requirements for aapp-kit/lib and vendor binaries.

---

## ❓ 5. Open Questions (Optional / Gate)
* [x] **Question 1:** How should `Runner.pm` switch to `agent_user`? — **Decision:** Option A — `sudo -n -H -u <agent_user> -- /usr/bin/env ...` with `aapp-loop` running unprivileged as its own user (smallest blast radius) and `sudo -n -u <agent_user> -- kill` fallback in `stop()` (`!use_pty`). The installer pickup item creates `aapp-loop`, `aapp-agent`, the shared group, and the tight `/etc/sudoers.d/aapp-loop` rule.
* [x] **Question 2:** What default cap fits `max_signs_per_turn`? (e.g. `20` signing calls per turn, max payload `64 KiB`.) — **Decision:** Keep `64 KiB` max payload; default `max_signs_per_turn` to `max(20, open_tasks * 3 + 4)` for plans (`20` for issues) unless explicitly overridden in `[isolation]` (internal signing-proxy safety cap).
* [x] **Question 3:** Should **reviewer / request turns** also run through `SignProxy`, or only **implementer turns** (since reviewers only read/report JSON and never commit)? — **Decision:** Only **implementer turns** get `SignProxy`. Reviewer and request turns run with no signing socket; `aapp-loop` itself commits and signs `aapp review flag` and `aapp amend approve|refuse` in `.plans`.

---

## 📦 6. Change Log & Refinement History
* **2026-12-29:** Commit Mode switched to microcommits (config) for 9c43c44.
* **2026-12-29:** Plan frozen and activated into ⚡ In Development via freeze-start.
* **2026-12-29:** Digested from `pickup.md` ("Dedicated OS user and agent isolation") using pure Unix two-user split and a narrow local `IO::Socket::UNIX` signing helper.
* **2026-12-29:** Resolved Question 3: `SignProxy` is exposed only to implementer turns; reviewer and request turns run with no signing socket, while `aapp-loop` signs `.plans` commits (`review flag`, `amend approve|refuse`) directly.
* **2026-12-29:** Resolved Question 2: keep `64 KiB` max payload; when `max_signs_per_turn` is unset, scale with plan task count (`max(20, open_tasks * 3 + 4)` for plans, `20` for issues).
* **2026-12-29:** Resolved Question 1: use `sudo -n -u <agent_user>` with unprivileged `aapp-loop` user (user/group/sudoers creation handled by the installer pickup item).
* **2026-12-29:** Incorporated design review findings: `sudo -n -H -u ... -- /usr/bin/env` env allowlist and `Runner::stop()` `sudo kill` fallback (`!use_pty`); preflight/quota/`models` routing as `agent_user`; SSH (`<file>.sig` + placeholder `user.signingkey`) and OpenPGP (`--status-fd` + `SIG_CREATED`) CLI contracts; forked `SignProxy` listener child and `$SIG{TERM}` cleanup; group-readable `antigravity` settings dir; `safe.directory` and shared-group repo permissions; `_run_request_turn()` env split; expanded `§4` Target Files and Test Inventory.

## 🔍 7. Implementation Review
- **F1** 2026-12-29 · Lorand Veres · `lib/AAPP/Loop/Runner.pm` · build_isolated_cmd omits AAPP_LIB from the env allowlist (breaking .githooks/blast-radius-guard and aapp-pre-commit under agent_user); stop() clobbers $! between its two kill() calls before checking EPERM, invokes bare 'kill' instead of '/bin/kill' (mismatching sudoers), and omits '--' before negative PGID -$pid so /bin/kill silently does not signal the process group — done
- **F2** 2026-12-29 · Lorand Veres · `lib/AAPP/Loop.pm` · isolated turns do not pass AAPP_LIB ($kit_base/lib), REPO_ROOT, or AAPP_REPO_ROOT in $env so hooks (.githooks/blast-radius-guard, aapp-pre-commit, aapp-commit-msg) fail under agent_user's minimal HOME; also _build_vendor_cmd silently ignores chown() failure when agent_group is set instead of failing closed — done
- **F3** 2026-12-29 · Lorand Veres · `lib/AAPP/Loop/SignProxy.pm` · start() silently ignores chown() failures on sock_dir and sock_path when agent_group is configured instead of failing closed; stop() sends only TERM + blocking waitpid with no grace/KILL escalation — done
- **F4** 2026-12-29 · Lorand Veres · `t/loop_sign_proxy.t` · OpenPGP signing round-trip (--status-fd and [GNUPG:] SIG_CREATED) required by §2.D and Task 3.1 is untested; only SSH mode is covered — done
- **F5** 2026-12-29 · Lorand Veres · `templates/loop/loop.conf.example` · starter [commands] omits safe read-only skill commands an implementer may invoke (aapp review check, aapp status, aapp group spec); keep README.md ini block verbatim-synced and note that aapp-kit/lib and vendor binaries must be readable/executable by agent_user — planned

## 🧩 8. Review Fixes
- [x] F1: Added AAPP_LIB to Runner::build_isolated_cmd allowlist; captured $! immediately after each kill() before checking EPERM; switched sudo fallback to /bin/kill with -- before negative PGID; added AAPP_LIB test in t/loop_runner.t.
- [x] F2: Added _iso_hook_env passing AAPP_LIB, REPO_ROOT, and AAPP_REPO_ROOT to isolated implementer, reviewer, and request turns; made chown() failures fail closed in _build_vendor_cmd.
- [x] F3: Made getgrnam/chown failures fail closed (with cleanup) in SignProxy::start; added TERM-grace-KILL escalation in SignProxy::stop.
- [x] F4: Added OpenPGP round-trip test in t/loop_sign_proxy.t verifying --status-fd output and [GNUPG:] SIG_CREATED via fake gpg-sign wrapper.
- [ ] F5: Added aapp review check, aapp status, and aapp group spec to templates/loop/loop.conf.example (verbatim-synced to README.md), noted agent_user readability in README.md, and logged deviation DEV-1 on P-4.

