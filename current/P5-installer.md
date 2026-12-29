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
- **Synced with `agent-planning-kit` P-263 system install layout:**
  - Respects `AAPP_SYSTEM_PREFIX` (default `/usr/local`) so tests can run against a throwaway prefix.
  - Installs into `<system_prefix>/share/aapp-loop` (default `/usr/local/share/aapp-loop`, owned by `<loop_user>`, world-readable, owner-writable only — never writable by `<agent_user>`) with a symlink at `<system_prefix>/bin/aapp-loop` (default `/usr/local/bin/aapp-loop`), matching P-263's `/usr/local/share/aapp-kit` + `/usr/local/bin/aapp`.
  - Checks that `aapp` is installed before proceeding: prefers system kit at `<system_prefix>/share/aapp-kit`; **refuses by default** if only a `develop` checkout or home install is found, unless explicit `allow-dev-kit` is passed (which prints a warning naming the kit path). `dry-run` always reports the detected kit.
  - Atomic replace matching P-263: stage into a sibling directory, verify no symlinks and strip setuid/setgid/foreign write bits, rename old aside, rename new in, roll back on failure.
  - **Source mode:** defaults to the local checkout (works offline and before the first release tag). Optional `from <url-or-path>` fetches a release tarball via `curl` (falling back to `wget`) or reads a local `.tar.gz`, verifies optional `sha256 <hex>` via core `Digest::SHA` (failing closed on mismatch), extracts with `tar -xzf` into the staging directory, and runs the same symlink/permission checks before atomic swap.
- **Subcommands (bare tokens):**
  - `install [from <url-or-path>] [sha256 <hex>] [prefix <dir>] [sysconf <dir>] [logroot <dir>] [loop_user <name>] [agent_user <name>] [agent_group <name>] [allow-dev-kit] [dry-run]`
  - `uninstall [prefix <dir>] [dry-run]` — removes `<prefix>/share/aapp-loop`, `<prefix>/bin/aapp-loop` (only if it symlinks into `<prefix>/share/aapp-loop`), and `/etc/sudoers.d/aapp-loop`, while **leaving users, `<sysconf>/loop.conf`, `<sysconf>/loop/`, and `<logroot>` intact** for safety.
  - `dry-run` prints every action it would take without requiring root or modifying the host.
- **Idempotent steps performed by `install`:**
  1. Require UID 0 (unless `dry-run` is passed).
  2. Check that `aapp` is installed (require `<prefix>/share/aapp-kit` by default; `allow-dev-kit` allows home/`develop` kit with a warning).
  3. Create system group (`agent_group`, default `aapp-loop`) and system users (`loop_user`, default `aapp-loop`; `agent_user`, default `aapp-agent`) with minimal home dirs if missing (never overwriting existing accounts).
  4. Stage and atomically install `aapp-loop` (`0755`), `lib/`, `libexec/` (`0755` executables), and `templates/` under `<prefix>/share/aapp-loop` (default `/usr/local/share/aapp-loop`), symlinking `<prefix>/bin/aapp-loop` → `<prefix>/share/aapp-loop/aapp-loop`.
  5. Install starter `templates/loop/loop.conf.example` to `<sysconf>/loop.conf` (root-owned, `0644`) **only if absent** (never overwrites an existing operator config).
  6. Create `<sysconf>/loop/` (`0755`, root-owned) for per-repo configs.
  7. Write `/etc/sudoers.d/aapp-loop` (`0440`, root-owned) with `Defaults:<loop_user> !use_pty` and narrow rules allowing `/usr/bin/env` and `/bin/kill` as `<agent_user>`; validate with `visudo -cf` before finalizing (failing closed if invalid).
  8. Create `<logroot>` (default `/var/log/aapp-loop`, owned by `<loop_user>:<agent_group>`, mode `0750`).
- **Tests:** `t/installer.t` runs `scripts/install dry-run` (no root required) and verifies the exact plan of users, permissions, sudoers rule (`!use_pty`, `/usr/bin/env`, `/bin/kill`, no `sudo -E`), and that existing `loop.conf` is never clobbered.
- **Docs:** Add an **Installation** section to `README.md` showing `sudo scripts/install dry-run` and `sudo scripts/install`.

### 🔄 Migration & Compatibility Strategy
- **Compatibility Mode**: `Clean Break`
- **Fallback Inventory**: `None (Clean Break)`

---

## 🔨 3. Implementation Steps & Execution Checklist

### Phase 1: Installer Script
- [ ] Task 1.1: Create `scripts/install` (Perl 5.26+, executable `0755`) implementing idempotent `install` (local checkout or optional `from <url-or-path>` tarball with `sha256` verification via core `Digest::SHA`, `curl`/`wget` fetch, `tar -xzf` extract), safe `uninstall` (keeping users/configs/logs), and `dry-run` with bare-token options, P-263 kit check (`allow-dev-kit`), user/group creation, atomic staged install to `<prefix>/share/aapp-loop` + `<prefix>/bin/aapp-loop` symlink, non-clobbering `loop.conf`, `visudo -cf` validated sudoers rule (`!use_pty`), and log dir setup.

### Phase 2: Verification & Documentation
- [ ] Task 2.1: Add `t/installer.t` testing argument parsing, `dry-run` output (users, permissions, `!use_pty`, `/usr/bin/env`, `/bin/kill`, `uninstall` plan), local `.tar.gz` `from`/`sha256` verification (valid + mismatch fail-closed), kit check (`allow-dev-kit`), and non-root refusal without `dry-run`; run `prove -lr t/`.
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
* [x] **Question 1:** Write `scripts/install` in **Perl 5.26+** (matching `aapp-loop` and `scripts/live-trial`) or **POSIX `sh`**? — **Decision:** Perl 5.26+.
* [x] **Question 2:** Default install prefix **`/usr/local/share/aapp-loop`** with symlink at **`/usr/local/bin/aapp-loop`** (matching P-263's `/usr/local/share/aapp-kit` + `/usr/local/bin/aapp` and honoring `AAPP_SYSTEM_PREFIX`) — sound right? — **Decision:** Yes — `/usr/local/share/aapp-loop` + `/usr/local/bin/aapp-loop` symlink, honoring `AAPP_SYSTEM_PREFIX`.
* [x] **Question 3:** Should `scripts/install` also include an `uninstall` subcommand (removing installed files and sudoers, leaving users, configs, and logs intact for safety), or stay `install` + `dry-run` only? — **Decision:** Include safe `uninstall` (removes installed files, symlink, and sudoers; leaves users, configs, and logs intact).
* [x] **Question 4:** If `aapp` is installed only via `aapp develop` (or a home install) rather than the P-263 system kit (`/usr/local/share/aapp-kit`), should `scripts/install` **refuse** (so `aapp-agent` never runs a mutable checkout), **warn and continue**, or require an explicit override token (e.g. `allow-dev-kit`)? — **Decision:** Refuse by default when the system kit is missing, with explicit `allow-dev-kit` override printing a warning naming the kit path (`dry-run` always reports the detected kit).

---

## 📦 6. Change Log & Refinement History
* **2026-12-29:** Drafted from `pickup.md` ("Installer and packaging script") after P-4 landed.
* **2026-12-29:** Aligned with `agent-planning-kit` P-263 system install layout (`/usr/local/share/aapp-loop`, `/usr/local/bin/aapp-loop` symlink, `AAPP_SYSTEM_PREFIX`, atomic rename-in, `aapp` installed check) and added Question 4 regarding `aapp develop` / home installs.
* **2026-12-29:** Resolved Questions 1–4: Perl 5.26+, `/usr/local/share/aapp-loop` + `/usr/local/bin/aapp-loop` symlink, safe `uninstall` (keeps users/configs/logs), and refuse missing system kit by default with `allow-dev-kit` override.
* **2026-12-29:** Added optional `from <url-or-path>` and `sha256 <hex>` release-tarball support (`curl`/`wget`, core `Digest::SHA`, `tar -xzf`) feeding the same P-263 staged atomic install.
