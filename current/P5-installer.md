# 🗺️ Plan P-5: Installer
* **Created:** 2026-12-29
* **Last Refined:** 2026-12-30
* **Target Issue:** none
* **Plan ID:** P-5
* **Changelog:** Added: Add idempotent installer script for users, sudoers, loop.conf, binary, and log dir
* **Commit Mode:** microcommits
* **Changelog Mode:** plan
* **Status:** ⚡ In Development
* **Base:** `7b44401` (develop)
* **Worktree:** .workspace/P5 (plan/P5-installer)
* **Commits:** `0852a8d`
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
With **P-3** (external log dir + 3-tier `loop.conf` under `<sys_conf_dir>`) and **P-4** (`sudo -n -H -u <agent_user>` two-user isolation + `SignProxy`) landed, setting up a host manually requires multiple error-prone root commands: creating `aapp-loop` and `aapp-agent` users, creating the shared group, installing `aapp-loop` + `lib/` + `libexec/` + `templates/`, installing `/etc/aapp/loop.conf` root-owned `0644`, writing `/etc/sudoers.d/aapp-loop` (`!use_pty`), and creating `/var/log/aapp/loop/`.

This plan adds a centralized OS abstraction module (`lib/AAPP/Loop/OS.pm` — single `$OS` detection, OS path resolution, unified `sudo`/`doas` user-swap and kill command builders, and OS account helpers), wires `Runner.pm` to it, adds a single, idempotent, zero-dependency local installer (`scripts/install`) with a `dry-run` mode and a safe `uninstall` subcommand, and fixes the symlink and kit/log-root resolution paths required for a system install.

---

## 2. Technical Blueprint
- **Centralized OS & Platform Layer (`lib/AAPP/Loop/OS.pm`):**
  - **Kit-independent (core Perl only):** Zero dependency on `AAPP::*` kit modules, so `scripts/install` and early startup can detect `$OS`, resolve filesystem paths, and select the privilege-switch tool before locating or loading `aapp`.
  - **Single OS detection:** Sets package-global `our $OS` via `detect($uname_s)` (testable with explicit uname strings) normalizing to `'linux'`, `'freebsd'`, `'openbsd'`, `'darwin'`, or `'unknown'`. Every caller reads `AAPP::Loop::OS` instead of branching on `$^O` or hardcoding Linux paths.
  - **Single OS path resolution:**
    - `find_tool($name, $os)` searches `PATH` plus OS-ordered standard directories (`/usr/local/bin`, `/usr/local/sbin`, `/usr/bin`, `/usr/sbin`, `/bin`, `/sbin` — with `/usr/local/*` first on `freebsd`) so `sudo`, `doas`, `visudo`, `pw`, `useradd`, `groupadd`, `usermod` are found even under minimal `PATH`.
    - `sudoers_path($os)` → `/etc/sudoers.d/aapp-loop` (`linux`, `darwin`), `/usr/local/etc/sudoers.d/aapp-loop` (`freebsd`).
    - `doas_conf_path($os)` → `/usr/local/etc/doas.conf` (`freebsd`), `/etc/doas.conf` (`openbsd`, `linux`).
    - `env_bin($os)` (`/usr/bin/env`) and `kill_bin($os)` (`/bin/kill`).
  - **Single user-swap implementation (`Runner.pm` + `scripts/install`):**
    - `resolve_escalator($os)` locates the active privilege-switch tool (`doas` or `sudo`: prefers `sudo` on `linux`/`darwin` with `doas` fallback; checks `doas` and `sudo` on `freebsd`/`openbsd`), failing closed if neither is installed.
    - `build_user_swap_cmd($cmd, $env, $user, %opt)` produces the identical allowlisted-env execution result across OSes (`[ $sudo, '-n', '-H', '-u', $user, '--', $env_bin, @kv, @$cmd ]` for `sudo`; `[ $doas, '-n', '-u', $user, '--', $env_bin, @kv, @$cmd ]` for `doas`).
    - `build_user_kill_cmd($sig, $target_pid, $user, %opt)` produces the signal-escalation command (`sudo` or `doas` running `/bin/kill`).
    - **`lib/AAPP/Loop/Runner.pm`:** `build_isolated_cmd()` and `stop()`'s kill fallback delegate directly to `AAPP::Loop::OS` (removing hardcoded `'sudo'` / `'/usr/bin/env'` / `'/bin/kill'`).
  - **Single OS account helpers (used by `scripts/install`):**
    - `group_add_cmd($group, $os)`, `user_add_cmd($user, $group, $os)`, `group_add_member_cmd($group, $user, $os)` dispatch per OS (`groupadd`/`useradd`/`usermod` on `linux`; `/usr/sbin/pw` on `freebsd`; fail closed with manual instructions on `darwin`/`unknown`).
- **Single self-contained script:** `scripts/install` (core Perl 5.26+, using `lib/AAPP/Loop/OS.pm`), mode `0755`. Runs from an extracted release tarball or local checkout (no network fetching or tarball extraction under root; `README.md` documents the unprivileged fetch + `sha256` verify + extract snippet before running `sudo scripts/install`).
- **Synced with `agent-planning-kit` P-263 system install layout:**
  - Respects `AAPP_SYSTEM_PREFIX` (default `/usr/local`) so tests can run against a throwaway prefix.
  - Installs into `<system_prefix>/share/aapp-loop` (default `/usr/local/share/aapp-loop`), owned by **`root:root`** (`0755` directories and executables, `0644` regular files — never writable by `<loop_user>` or `<agent_user>`) with a symlink at `<system_prefix>/bin/aapp-loop` (default `/usr/local/bin/aapp-loop`), matching P-263's `/usr/local/share/aapp-kit` + `/usr/local/bin/aapp`.
  - Checks that `aapp` is installed before proceeding: prefers system kit at `<system_prefix>/share/aapp-kit` (using `AAPP::Loop::Kit::is_kit` criteria: `templates/pre-commit`, `templates/seeds/AGENTS.md`, `lib/AAPP/Runner.pm`); **refuses by default** if only a `develop` checkout or home install is found, unless explicit `allow-dev-kit` is passed (which prints a warning naming the kit path and stating that without a system kit install guarded kit settings still come from `.git/config`, so `allow-dev-kit` is **for trials only**). `dry-run` always reports the detected kit.
  - Atomic replace matching P-263: stage into a sibling directory, verify no symlinks and strip setuid/setgid/foreign write bits, rename old aside, rename new in, roll back on failure.
- **Runtime path fixes for system install:**
  - **`aapp-loop` & `lib/AAPP/Loop.pm`:** Fix `$BASE_DIR` resolution from `Cwd::realpath( File::Basename::dirname($0) )` to `File::Basename::dirname( Cwd::realpath($0) )` so running via `/usr/local/bin/aapp-loop -> /usr/local/share/aapp-loop/aapp-loop` resolves `lib/`, `libexec/`, and `templates/` under `/usr/local/share/aapp-loop`.
  - **`lib/AAPP/Loop/Kit.pm`:** Update `find_kit()` so a P-263 system kit (`<AAPP_SYSTEM_PREFIX>/share/aapp-kit` or `dirname(realpath($aapp))`) takes precedence over a stale home kit (`$XDG_DATA_HOME/aapp-kit` / `~/.local/share/aapp-kit`).
  - **`lib/AAPP/Loop/State.pm`:** Align UID-0 default log root from `/var/log/aapp-loop` to `/var/log/aapp/loop`, matching `/etc/aapp/loop` and `~/.local/state/aapp/loop`.
- **Subcommands (bare tokens; `install` is the default when omitted):**
  - `[install] [prefix <dir>] [sysconf <dir>] [logroot <dir>] [sudoers <path>] [loop_user <name>] [agent_user <name>] [agent_group <name>] [allow-dev-kit] [dry-run]`
  - `uninstall [prefix <dir>] [sudoers <path>] [dry-run]` — removes `<prefix>/share/aapp-loop`, `<prefix>/bin/aapp-loop` (only if it symlinks into `<prefix>/share/aapp-loop`), and `<sudoers>` (default `/etc/sudoers.d/aapp-loop`), while **leaving users, `<sysconf>/loop.conf`, `<sysconf>/loop/`, and `<logroot>` intact** for safety.
  - Defaults: `prefix` = `$ENV{AAPP_SYSTEM_PREFIX} || '/usr/local'`; `sysconf` = `$ENV{AAPP_SYS_CONF_DIR} || '/etc/aapp'`; `logroot` = `/var/log/aapp/loop`; `sudoers` = `AAPP::Loop::OS::sudoers_path()` (`/etc/sudoers.d/aapp-loop` on Linux, `/usr/local/etc/sudoers.d/aapp-loop` on FreeBSD); `loop_user` = `aapp-loop`; `agent_user` = `aapp-agent`; `agent_group` = `aapp-loop`.
  - `dry-run` prints every action it would take without requiring root or modifying the host.
- **Idempotent steps performed by `install`:**
  1. Require UID 0 (unless `dry-run` is passed).
  2. Check that `aapp` is installed (require `<prefix>/share/aapp-kit` by default; `allow-dev-kit` allows home/`develop` kit with a warning stating it is **for trials only** because guarded kit settings still come from `.git/config` without a system kit install).
  3. Create system group (`agent_group`, default `aapp-loop`) and system users (`loop_user`, default `aapp-loop`; `agent_user`, default `aapp-agent`) with minimal home dirs if missing (never overwriting existing accounts) via `AAPP::Loop::OS` account helpers (`groupadd`/`useradd`/`usermod` on Linux, `/usr/sbin/pw` on FreeBSD), ensuring **both** `<loop_user>` and `<agent_user>` are members of `<agent_group>` (required for `SignProxy` socket and shared worktree group permissions). When the system group `aapp` exists (created by P-263's system install), also add **both** `<loop_user>` and `<agent_user>` to group `aapp` so their kit log entries can append to `/var/log/aapp/kit.log`. Fail closed with a clear message if the OS user/group tools are unavailable and accounts do not already exist.
  4. Stage and atomically install `aapp-loop` (`0755`), `lib/` (`0644`), `libexec/` (`0755` executables), and `templates/` (`0644`) under `<prefix>/share/aapp-loop` owned by `root:root`, symlinking `<prefix>/bin/aapp-loop` → `<prefix>/share/aapp-loop/aapp-loop`.
  5. Install starter `templates/loop/loop.conf.example` to `<sysconf>/loop.conf` (root-owned, `0644`) **only if absent** (never overwrites an existing operator config), writing `[logs]\ndir = <logroot>` into the freshly seeded config so unprivileged `<loop_user>` writes logs under `<logroot>`.
  6. Create `<sysconf>/loop/` (`0755`, `root:root`) for per-repo configs.
  7. Configure user-swap rules via `AAPP::Loop::OS::resolve_escalator()`:
     - When `sudo` is selected: write `<sudoers>` (`0440`, `root:root`) with `Defaults:<loop_user> !use_pty` and narrow `NOPASSWD:` rules allowing `/usr/bin/env` and `/bin/kill` as `<agent_user>` (no `sudo -E`); validate with `visudo -cf` (located via `AAPP::Loop::OS::find_tool('visudo')`, including `/usr/local/sbin/visudo` on FreeBSD) before finalizing (failing closed if invalid or missing).
     - When `doas` is selected (no `sudo`, e.g. FreeBSD/OpenBSD): print the exact `permit nopass <loop_user> as <agent_user> cmd /usr/bin/env` and `cmd /bin/kill` rules for `AAPP::Loop::OS::doas_conf_path()` without clobbering an existing `doas.conf`.
  8. Create parent `/var/log/aapp` (`0755`, `root:root`, when `<logroot>` is under `/var/log/aapp`) and `<logroot>` (default `/var/log/aapp/loop`, owned by `<loop_user>:<loop_user>`, mode `0700` so `<agent_user>` has zero access to `state/` or logs).
- **Tests:**
  - `t/os.t` tests `AAPP::Loop::OS` across `linux`, `freebsd`, `openbsd`, `darwin`, and `unknown`: `$OS` detection, OS path resolution (`sudoers_path`, `doas_conf_path`, `find_tool`), `sudo` vs `doas` user-swap and kill command builders (verifying identical env allowlist and refusal when missing), and per-OS account helpers (`useradd`/`groupadd`/`usermod` vs `/usr/sbin/pw`).
  - `t/installer.t` tests argument parsing (including default `install` subcommand and `sudoers` / `AAPP_SYS_CONF_DIR` / `AAPP_SYSTEM_PREFIX`), `dry-run` output (users, `<agent_group>` and `aapp` group membership for `/var/log/aapp/kit.log`, `root:root` install ownership, `0700` logroot, `NOPASSWD:` + `!use_pty` + `/usr/bin/env` + `/bin/kill`, `uninstall` plan), kit check (`allow-dev-kit` warning naming the kit path and stating it is for trials only because `.git/config` still counts), non-root refusal without `dry-run`, `aapp-loop` symlink invocation, `Kit::find_kit` system-kit-first precedence, and `State::default_log_root` (`/var/log/aapp/loop`).
- **Docs:** Add an **Installation** section to `README.md` showing the unprivileged release fetch + `sha256` verification + tarball extract snippet, followed by `sudo scripts/install dry-run` and `sudo scripts/install`, documenting `aapp` group membership for `/var/log/aapp/kit.log`, noting that `allow-dev-kit` is for trials only, and updating the `[logs]` default path reference (`/var/log/aapp/loop`).

### 🔄 Migration & Compatibility Strategy
- **Compatibility Mode**: `Clean Break`
- **Fallback Inventory**: `None (Clean Break)`

---

## 🔨 3. Implementation Steps & Execution Checklist

### Phase 1: OS Layer, Runtime Path Fixes & Installer Script
- [x] Task 1.1: Create `lib/AAPP/Loop/OS.pm` (global `$OS`, `detect()`, `find_tool()`, `sudoers_path()`, `doas_conf_path()`, `env_bin()`, `kill_bin()`, `resolve_escalator()`, `build_user_swap_cmd()`, `build_user_kill_cmd()`, and OS account helpers `group_add_cmd()`, `user_add_cmd()`, `group_add_member_cmd()`) and wire `lib/AAPP/Loop/Runner.pm` (`build_isolated_cmd`, `stop`) to delegate user-swap and kill commands to `AAPP::Loop::OS`.
- [x] Task 1.2: Fix symlink base-dir resolution in `aapp-loop` and `lib/AAPP/Loop.pm` (`dirname(realpath($0))`), update `lib/AAPP/Loop/Kit.pm` (`find_kit` system-kit-first order), and update `lib/AAPP/Loop/State.pm` (`default_log_root` to `/var/log/aapp/loop`).
- [x] Task 1.3: Create `scripts/install` (Perl 5.26+, executable `0755`, using `AAPP::Loop::OS`) implementing idempotent local `[install]` and safe `uninstall` (keeping users/configs/logs) with `dry-run`, bare-token options (`prefix`, `sysconf`, `logroot`, `sudoers`, `loop_user`, `agent_user`, `agent_group`, `allow-dev-kit`, `dry-run`), `AAPP_SYSTEM_PREFIX` / `AAPP_SYS_CONF_DIR` defaults, P-263 kit check (`allow-dev-kit` warning that `.git/config` still counts and it is for trials only), OS-aware user/group creation (`useradd`/`groupadd`/`usermod` on Linux, `/usr/sbin/pw` on FreeBSD) with shared `<agent_group>` membership plus `aapp` group membership (when present, for `/var/log/aapp/kit.log`), atomic staged `root:root` install to `<prefix>/share/aapp-loop` + `<prefix>/bin/aapp-loop` symlink, non-clobbering `loop.conf` seeded with `[logs].dir`, `sudo`/`doas` privilege configuration (`visudo -cf` validated `NOPASSWD:` + `!use_pty` for `sudo`, or `doas.conf` rule output for `doas`), and `0700 <loop_user>:<loop_user>` log dir under `/var/log/aapp/loop`.

### Phase 2: Verification & Documentation
- [x] Task 2.1: Add `t/os.t` (covering `linux`, `freebsd`, `openbsd`, `darwin`, `unknown` detection, paths, `sudo`/`doas` user-swap & kill builders, and account helpers) and `t/installer.t` (testing argument parsing, `dry-run` output, kit check + `allow-dev-kit` trials-only warning, non-root refusal, symlink invocation, `Kit::find_kit`, and `State::default_log_root`); run `prove -lr t/`.
- [ ] Task 2.2: Add the **Installation** section (including fetch + `sha256` verify + extract snippet, Linux/FreeBSD `sudo`/`doas` notes, and `sudo scripts/install [dry-run]`) and `/var/log/aapp/loop` update to `README.md`, and update `ARCHITECTURE.md` and `.agents/CODEMAP.md`.

---

## 💥 4. Blast Radius & System Boundaries

### 📂 Target Files (Modifications & Additions)
- [ ] `NEW FILE` -> `lib/AAPP/Loop/OS.pm` -> Single OS detection (`$OS`), OS path resolution, unified `sudo`/`doas` user-swap & kill builders, and OS account helpers.
- [ ] `NEW FILE` -> `t/os.t` -> Unit tests for `AAPP::Loop::OS` across Linux, FreeBSD, OpenBSD, macOS, and unknown OSes.
- [ ] `NEW FILE` -> `scripts/install` -> Idempotent local host installer and safe uninstaller with `dry-run` mode.
- [ ] `NEW FILE` -> `t/installer.t` -> Unit tests for installer, symlink invocation, system-kit precedence, and default log root.
- [ ] `aapp-loop` -> Resolve `$BASE_DIR` through symlink (`dirname(realpath($0))`).
- [ ] `lib/AAPP/Loop.pm` -> Resolve fallback `$base_dir` through symlink (`dirname(realpath($0))`).
- [ ] `lib/AAPP/Loop/Runner.pm` -> Delegate user-swap (`build_isolated_cmd`) and signal-escalation (`stop`) to `AAPP::Loop::OS`.
- [ ] `lib/AAPP/Loop/Kit.pm` -> Prefer P-263 system kit over stale home kit in `find_kit()`.
- [ ] `lib/AAPP/Loop/State.pm` -> Align UID-0 `default_log_root()` to `/var/log/aapp/loop`.
- [ ] `README.md` -> Document release fetch/verify/extract snippet, Linux/FreeBSD `sudo`/`doas` notes, `scripts/install`, `dry-run`, and `/var/log/aapp/loop`.
- [ ] `ARCHITECTURE.md` -> Register `lib/AAPP/Loop/OS.pm` in structural mapping and OS-agnostic user-swap section.
- [ ] `.agents/CODEMAP.md` -> Register `lib/AAPP/Loop/OS.pm`, `scripts/install`, and updated `Runner.pm` / log / kit defaults.

### 🛑 Out of Bounds (Do Not Touch)
- [ ] `lib/AAPP/Loop/Config.pm`, `lib/AAPP/Loop/Signing.pm`, `lib/AAPP/Loop/SignProxy.pm`, `lib/AAPP/Loop/Item.pm`, `lib/AAPP/Loop/Vendor.pm` -> No changes to other runtime modules.
- [ ] `scripts/live-trial` -> Trial helper unchanged.

---

## ❓ 5. Open Questions (Optional / Gate)
* [x] **Question 1:** Write `scripts/install` in **Perl 5.26+** (matching `aapp-loop` and `scripts/live-trial`) or **POSIX `sh`**? — **Decision:** Perl 5.26+.
* [x] **Question 2:** Default install prefix **`/usr/local/share/aapp-loop`** with symlink at **`/usr/local/bin/aapp-loop`** (matching P-263's `/usr/local/share/aapp-kit` + `/usr/local/bin/aapp` and honoring `AAPP_SYSTEM_PREFIX`) — sound right? — **Decision:** Yes — `/usr/local/share/aapp-loop` + `/usr/local/bin/aapp-loop` symlink, honoring `AAPP_SYSTEM_PREFIX`.
* [x] **Question 3:** Should `scripts/install` also include an `uninstall` subcommand (removing installed files and sudoers, leaving users, configs, and logs intact for safety), or stay `install` + `dry-run` only? — **Decision:** Include safe `uninstall` (removes installed files, symlink, and sudoers; leaves users, configs, and logs intact).
* [x] **Question 4:** If `aapp` is installed only via `aapp develop` (or a home install) rather than the P-263 system kit (`/usr/local/share/aapp-kit`), should `scripts/install` **refuse** (so `aapp-agent` never runs a mutable checkout), **warn and continue**, or require an explicit override token (e.g. `allow-dev-kit`)? — **Decision:** Refuse by default when the system kit is missing, with explicit `allow-dev-kit` override printing a warning naming the kit path (`dry-run` always reports the detected kit).

---

## 📦 6. Change Log & Refinement History
* **2026-12-30:** Commit Mode switched to microcommits (config) for 0852a8d.
* **2026-12-30:** Plan frozen and activated into ⚡ In Development via freeze-start.
* **2026-12-29:** Drafted from `pickup.md` ("Installer and packaging script") after P-4 landed.
* **2026-12-29:** Aligned with `agent-planning-kit` P-263 system install layout (`/usr/local/share/aapp-loop`, `/usr/local/bin/aapp-loop` symlink, `AAPP_SYSTEM_PREFIX`, atomic rename-in, `aapp` installed check) and added Question 4 regarding `aapp develop` / home installs.
* **2026-12-29:** Resolved Questions 1–4: Perl 5.26+, `/usr/local/share/aapp-loop` + `/usr/local/bin/aapp-loop` symlink, safe `uninstall` (keeps users/configs/logs), and refuse missing system kit by default with `allow-dev-kit` override.
* **2026-12-29:** Added optional `from <url-or-path>` and `sha256 <hex>` release-tarball support (`curl`/`wget`, core `Digest::SHA`, `tar -xzf`) feeding the same P-263 staged atomic install.
* **2026-12-29:** Applied design review decisions (D1–D6): dropped `from`/`sha256` from `scripts/install` in favor of a `README.md` fetch/verify/extract snippet; added `aapp-loop`, `lib/AAPP/Loop.pm` (symlink resolution), `lib/AAPP/Loop/Kit.pm` (system-kit-first), and `lib/AAPP/Loop/State.pm` (`/var/log/aapp/loop`) to Target Files; changed `<prefix>/share/aapp-loop` to `root:root` and `<logroot>` to `0700 <loop_user>:<loop_user>` under `/var/log/aapp/loop` with `[logs].dir` seeded on fresh `loop.conf`; tightened group membership, `NOPASSWD:` sudoers, `sudoers <path>`, `AAPP_SYS_CONF_DIR`, and default `install` subcommand.
* **2026-12-30:** Synced with `agent-planning-kit` P-263 and P-268: added `<loop_user>` and `<agent_user>` to system group `aapp` (when present) for `/var/log/aapp/kit.log`, and tightened `allow-dev-kit` warning to state it is for trials only because guarded kit settings still come from `.git/config` without a system kit install.
* **2026-12-30:** Added centralized `lib/AAPP/Loop/OS.pm` (`$OS`, OS path resolution, unified `sudo`/`doas` user-swap & kill builders, and `useradd`/`pw` account helpers), wired `Runner.pm` and `scripts/install` to it, and added `t/os.t` for cross-OS (Linux/FreeBSD/OpenBSD/macOS) parity.
