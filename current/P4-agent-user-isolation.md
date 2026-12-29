# 🗺️ Plan P-4: Agent User Isolation
* **Created:** 2026-12-29
* **Last Refined:** 2026-12-29
* **Target Issue:** none
* **Plan ID:** P-4
* **Changelog:** Added: Isolate agent CLI turns under a dedicated OS user with a narrow local signing helper
* **Commit Mode:** atomic
* **Changelog Mode:** plan
* **Status:** 🟣 Under Review
* **Base:** none
* **Commits:** none
<!-- AAPP-PROTOCOL:START v0.9.0 -->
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
- `agent_user = <username>` — optional OS user to run vendor CLI turns under. When unset, existing single-user behavior remains for local dev/trials.
- `agent_group = <group>` — optional group shared between `aapp-loop` and `agent_user` for the socket and worktree.
- `max_signs_per_turn = <n>` — optional explicit cap on signing requests accepted per turn. When unset, defaults to `max(20, open_tasks * 3 + 4)` for plans (covering code + plan commit per task plus wiggle room) and `20` for issues. Max payload size: `64 KiB`.
- Reject `agent_user = root` or UID `0` (fail closed).

### B. Narrow Local Signing Socket (`AAPP::Loop::SignProxy` + `libexec/sign-client`)
- Uses core Perl `IO::Socket::UNIX` (no extra CPAN or OS packages).
- Before spawning a vendor CLI turn with `agent_user` set:
  - Create a short-lived socket directory (`chmod 0750`, owned by loop user / shared group) and socket (`chmod 0660`).
  - Listen for simple length-prefixed sign requests (max payload size e.g. 64 KiB, only `ssh` or `openpgp` detach-sign of a git commit/tag object, never arbitrary commands or key export).
  - Serve requests only for the duration of the turn (bounded by `max_signs_per_turn`), then close and unlink the socket and directory on turn exit or `INT`/`TERM`.
- **Implementer turns only:** receive **no** private key path, **no** `AAPP_LOOP_PASSPHRASE_CMD`, and **no** `SSH_AUTH_SOCK`. Instead, their `GIT_CONFIG_COUNT` points `gpg.ssh.program` (for SSH) or `gpg.program` (for OpenPGP) to `libexec/sign-client` with `AAPP_LOOP_SIGN_SOCK=<sock-path>` (since implementers run `aapp commit` and `aapp plan commit`).
- **Reviewer & request turns:** run as `agent_user` with **no signing socket** at all; `aapp-loop` itself runs and signs `aapp review flag` and `aapp amend approve|refuse` commits in `.plans` under its own key after parsing the JSON output.
- `libexec/sign-client` connects to `AAPP_LOOP_SIGN_SOCK`, sends the git payload to sign, and writes the returned signature to stdout/file exactly as `git` expects.

### C. Running Vendor CLIs as `agent_user` (`AAPP::Loop::Runner`)
- Spawn vendor CLIs via `sudo -n -u <agent_user>` (with `aapp-loop` running as its own unprivileged user and a narrow `/etc/sudoers.d/aapp-loop` rule; user creation and sudoers setup belong to the installer pickup item).
- Fail closed if `sudo -n` exits non-zero or prompts for a password.
- Strip sensitive environment variables (`AAPP_LOOP_PASSPHRASE_CMD`, `AAPP_LOOP_PASSPHRASE_BIN`, `SSH_AUTH_SOCK`, `SSH_ASKPASS`, `GPG_AGENT_INFO`) from the agent turn environment.
- Set `HOME` and `XDG_*` to `agent_user`'s own minimal home directory so vendor CLI tokens resolve cleanly without touching the caller's `$HOME`.

### D. Tests & Docs
- Unit tests in `t/loop_sign_proxy.t` verifying:
  - Round-trip SSH signature via Unix socket + `libexec/sign-client` without exposing the private key path to the client process.
  - Payload size cap rejection and `max_signs_per_turn` enforcement.
  - Socket cleanup on close.
  - Rejecting `agent_user = root` in `Config.pm` and verifying secret env vars are stripped.
- Document the two-user setup (`useradd`, permissions, `/etc/aapp/loop.conf` `[isolation]`, and signing-proxy model) in `README.md` and `ARCHITECTURE.md`.

### 🔄 Migration & Compatibility Strategy
- **Compatibility Mode**: `Clean Break`
- **Fallback Inventory**: `None (Clean Break)`

---

## 🔨 3. Implementation Steps & Execution Checklist

### Phase 1: Config & Sign Proxy
- [ ] Task 1.1: Add `[isolation]` config keys (`agent_user`, `agent_group`, `max_signs_per_turn`) and fail-closed validation (reject `root`/UID 0) in `lib/AAPP/Loop/Config.pm`.
- [ ] Task 1.2: Add `lib/AAPP/Loop/SignProxy.pm` (Unix domain socket signer using core `IO::Socket::UNIX` with payload-size and per-turn request caps) and `libexec/sign-client` (thin client invoked by `git`).

### Phase 2: Turn Isolation & Wiring
- [ ] Task 2.1: Update `lib/AAPP/Loop/Signing.pm` to build the proxy `GIT_CONFIG_COUNT` env (stripping key/passphrase vars) when isolation is enabled.
- [ ] Task 2.2: Update `lib/AAPP/Loop/Runner.pm` and `lib/AAPP/Loop.pm` to start/stop `SignProxy` per turn, strip secret env vars, and launch vendor CLIs as `agent_user`.

### Phase 3: Verification & Documentation
- [ ] Task 3.1: Add `t/loop_sign_proxy.t` covering round-trip signing via socket, size/count caps, socket cleanup, and env stripping; update `t/loop_config.t` for `[isolation]` validation; run `prove -lr t/`.
- [ ] Task 3.2: Document two-user isolation, `[isolation]` config keys, and the signing proxy in `README.md`, `ARCHITECTURE.md`, and `.agents/CODEMAP.md`.

---

## 💥 4. Blast Radius & System Boundaries

### 📂 Target Files (Modifications & Additions)
- [ ] `lib/AAPP/Loop/Config.pm` -> Optional `[isolation]` section validation and preservation in `propose()`.
- [ ] `NEW FILE` -> `lib/AAPP/Loop/SignProxy.pm` -> Core Perl `IO::Socket::UNIX` per-turn signing server.
- [ ] `NEW FILE` -> `libexec/sign-client` -> Thin `git` signing helper talking to `AAPP_LOOP_SIGN_SOCK`.
- [ ] `lib/AAPP/Loop/Signing.pm` -> Proxy env builder for isolated agent turns (zero private key / passphrase exposure).
- [ ] `lib/AAPP/Loop/Runner.pm` -> Run isolated command as `agent_user` with minimal env.
- [ ] `lib/AAPP/Loop.pm` -> Manage `SignProxy` lifecycle around each turn.
- [ ] `NEW FILE` -> `t/loop_sign_proxy.t` -> Unit tests for signing proxy, caps, cleanup, and env stripping.
- [ ] `t/loop_config.t` -> Validation tests for `[isolation]`.
- [ ] `README.md` -> Document `[isolation]` and dedicated two-user setup.
- [ ] `ARCHITECTURE.md` -> Document the signing-proxy boundary and threat model.
- [ ] `.agents/CODEMAP.md` -> Register `SignProxy.pm` and `libexec/sign-client`.

### 🛑 Out of Bounds (Do Not Touch)
- [ ] `lib/AAPP/Loop/State.pm` -> External log/state layout from P-3 unchanged.
- [ ] `lib/AAPP/Loop/Vendor/` -> Vendor adapters unchanged.
- [ ] `scripts/live-trial` -> Trial helper unchanged.

---

## ❓ 5. Open Questions (Optional / Gate)
* [x] **Question 1:** How should `Runner.pm` switch to `agent_user`? — **Decision:** Option A — `sudo -n -u <agent_user>` with `aapp-loop` running unprivileged as its own user (smallest blast radius). The installer pickup item creates `aapp-loop`, `aapp-agent`, the shared group, and the tight `/etc/sudoers.d/aapp-loop` rule.
* [x] **Question 2:** What default cap fits `max_signs_per_turn`? (e.g. `20` signing calls per turn, max payload `64 KiB`.) — **Decision:** Keep `64 KiB` max payload; default `max_signs_per_turn` to `max(20, open_tasks * 3 + 4)` for plans (`20` for issues) unless explicitly overridden in `[isolation]`.
* [x] **Question 3:** Should **reviewer / request turns** also run through `SignProxy`, or only **implementer turns** (since reviewers only read/report JSON and never commit)? — **Decision:** Only **implementer turns** get `SignProxy`. Reviewer and request turns run with no signing socket; `aapp-loop` itself commits and signs `aapp review flag` and `aapp amend approve|refuse` in `.plans`.

---

## 📦 6. Change Log & Refinement History
* **2026-12-29:** Digested from `pickup.md` ("Dedicated OS user and agent isolation") using pure Unix two-user split and a narrow local `IO::Socket::UNIX` signing helper.
* **2026-12-29:** Resolved Question 3: `SignProxy` is exposed only to implementer turns; reviewer and request turns run with no signing socket, while `aapp-loop` signs `.plans` commits (`review flag`, `amend approve|refuse`) directly.
* **2026-12-29:** Resolved Question 2: keep `64 KiB` max payload; when `max_signs_per_turn` is unset, scale with plan task count (`max(20, open_tasks * 3 + 4)` for plans, `20` for issues).
* **2026-12-29:** Resolved Question 1: use `sudo -n -u <agent_user>` with unprivileged `aapp-loop` user (user/group/sudoers creation handled by the installer pickup item).
