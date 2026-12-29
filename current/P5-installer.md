# 🗺️ Plan P-5: Installer
* **Created:** 2026-12-29
* **Last Refined:** 2026-12-29
* **Target Issue:** none
* **Plan ID:** P-5
* **Changelog:** Added: Add idempotent installer script for users, sudoers, loop.conf, binary, and log dir
* **Commit Mode:** atomic
* **Changelog Mode:** plan
* **Status:** 🟣 Under Review
* **Base:** none
* **Commits:** none
<!-- AAPP-PROTOCOL:START v0.9.0 -->
<!-- AAPP-PROTOCOL:END -->

---

## 1. Context & Architectural Goal
With **P-3** (external log dir + 3-tier `loop.conf` under `<sys_conf_dir>`) and **P-4** (`sudo -n -H -u <agent_user>` two-user isolation + `SignProxy`) landed, setting up a host manually requires multiple error-prone root commands: creating `aapp-loop` and `aapp-agent` users, creating the shared group, installing `aapp-loop` + `lib/` + `libexec/` + `templates/`, installing `/etc/aapp/loop.conf` root-owned `0644`, writing `/etc/sudoers.d/aapp-loop` (`!use_pty`), and creating `/var/log/aapp-loop/`.

This plan adds a single, idempotent, zero-dependency installer (`scripts/install`) with a `dry-run` mode and a `uninstall` subcommand (or minimal `install` + `dry-run` — see Question 2).

---

## 2. Technical Blueprint
- **Single self-contained script:** `scripts/install` (core Perl 5.26+ or POSIX sh — see Question 1), mode `0755`.
- **Subcommands (bare tokens):**
  - `install [prefix <dir>] [sysconf <dir>] [logroot <dir>] [loop_user <name>] [agent_user <name>] [agent_group <name>] [dry-run]`
  - `dry-run` prints every action it would take without requiring root or modifying the host.
- **Idempotent steps performed by `install`:**
  1. Require UID 0 (unless `dry-run` is passed).
  2. Create system group (`agent_group`, default `aapp-loop`) and system users (`loop_user`, default `aapp-loop`; `agent_user`, default `aapp-agent`) with minimal home dirs if missing (never overwriting existing accounts).
  3. Install `aapp-loop` (`0755`), `lib/`, `libexec/` (`0755` executables), and `templates/` under `<prefix>` (default `/usr/local/lib/aapp-loop`), symlinking or placing launcher at `<bin_dir>/aapp-loop` (default `/usr/local/bin/aapp-loop`).
  4. Install starter `templates/loop/loop.conf.example` to `<sysconf>/loop.conf` (root-owned, `0644`) **only if absent** (never overwrites an existing operator config).
  5. Create `<sysconf>/loop/` (`0755`, root-owned) for per-repo configs.
  6. Write `/etc/sudoers.d/aapp-loop` (`0440`, root-owned) with `Defaults:<loop_user> !use_pty` and narrow rules allowing `/usr/bin/env` and `/bin/kill` as `<agent_user>`; validate with `visudo -cf` before finalizing (failing closed if invalid).
  7. Create `<logroot>` (default `/var/log/aapp-loop`, owned by `<loop_user>:<agent_group>`, mode `0750`).
- **Tests:** `t/installer.t` runs `scripts/install dry-run` (no root required) and verifies the exact plan of users, permissions, sudoers rule (`!use_pty`, `/usr/bin/env`, `/bin/kill`, no `sudo -E`), and that existing `loop.conf` is never clobbered.
- **Docs:** Add an **Installation** section to `README.md` showing `sudo scripts/install dry-run` and `sudo scripts/install`.

### 🔄 Migration & Compatibility Strategy
- **Compatibility Mode**: `Clean Break`
- **Fallback Inventory**: `None (Clean Break)`

---

## 🔨 3. Implementation Steps & Execution Checklist

### Phase 1: Installer Script
- [ ] Task 1.1: Create `scripts/install` (executable `0755`) implementing idempotent `install` and `dry-run` with bare-token options, user/group creation, file installation, non-clobbering `loop.conf`, `visudo -cf` validated sudoers rule (`!use_pty`), and log dir setup.

### Phase 2: Verification & Documentation
- [ ] Task 2.1: Add `t/installer.t` testing argument parsing, `dry-run` output (users, permissions, `!use_pty`, `/usr/bin/env`, `/bin/kill`), and non-root refusal without `dry-run`; run `prove -lr t/`.
- [ ] Task 2.2: Add the **Installation** section to `README.md` and update `.agents/CODEMAP.md`.

---

## 💥 4. Blast Radius & System Boundaries

### 📂 Target Files (Modifications & Additions)
- [ ] `NEW FILE` -> `scripts/install` -> Idempotent host installer with `dry-run` mode (users, group, binary/lib/libexec/templates, `loop.conf`, sudoers, log dir).
- [ ] `NEW FILE` -> `t/installer.t` -> Unit tests for installer arg parsing, `dry-run` plan, and non-root refusal.
- [ ] `README.md` -> Document `scripts/install` and `dry-run`.
- [ ] `.agents/CODEMAP.md` -> Register `scripts/install`.

### 🛑 Out of Bounds (Do Not Touch)
- [ ] `lib/AAPP/` -> No changes to runtime modules.
- [ ] `aapp-loop` -> No changes to the main CLI executable.
- [ ] `scripts/live-trial` -> Trial helper unchanged.

---

## ❓ 5. Open Questions (Optional / Gate)
* [ ] **Question 1:** Write `scripts/install` in **Perl 5.26+** (matching `aapp-loop` and `scripts/live-trial`) or **POSIX `sh`**?
* [ ] **Question 2:** Default install prefix **`/usr/local/lib/aapp-loop`** with launcher at **`/usr/local/bin/aapp-loop`** — sound right?
* [ ] **Question 3:** Should `scripts/install` also include an `uninstall` subcommand (removing installed files and sudoers, leaving users, configs, and logs intact for safety), or stay `install` + `dry-run` only?

---

## 📦 6. Change Log & Refinement History
* **2026-12-29:** Drafted from `pickup.md` ("Installer and packaging script") after P-4 landed.
