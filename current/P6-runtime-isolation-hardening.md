# 🗺️ Plan P-6: Runtime Isolation Hardening
* **Created:** 2026-12-30
* **Last Refined:** 2026-12-30
* **Target Issue:** none
* **Plan ID:** P-6
* **Changelog:** Changed: Harden two-user isolation for repo git config, Gate A test execution, run-start kit settings snapshot, and implementer prompt limits
* **Commit Mode:** microcommits
* **Changelog Mode:** plan
* **Status:** 🟣 Under Review
* **Base:** none
* **Commits:** none
<!-- AAPP-PROTOCOL:START v0.9.0 -->
<!-- AAPP-PROTOCOL:END -->

---

## 1. Context & Architectural Goal
With `agent-planning-kit` **P-263** (system install + `/var/log/aapp/kit.log`), **P-264** (shared-repo commit record), and **P-268** (guarded `aapp.*` settings in system `main.conf`), the kit prevents an isolated `<agent_user>` from loosening guarded `aapp.*` settings (`testCommand`, `integrate`, `allowPath`, `logFile`, approvals) in `.git/config`.

However, the P-268 review identified four remaining runtime gaps in `aapp-loop` itself:
1. **Shared `.git/config` execution (HIGH — settle first):** Because `<loop_user>` and `<agent_user>` share a group-writable repository (P-4), `<agent_user>` can write `.git/config`. Git itself executes programs named in `.git/config` (confirmed with `core.fsmonitor` on a plain `git status`; `core.hooksPath`, `diff.external`, etc. behave similarly). Whenever `aapp-loop` runs `git` as `<loop_user>` inside that repository, `<agent_user>` can execute arbitrary code as `<loop_user>` (which holds the signing key and `0700` state/logs). Guarded `aapp.*` settings do not close this.
2. **Tests run as `<loop_user>` (HIGH):** `AAPP::Loop::Item::check_gate_a` runs `aapp.testCommand` via `Runner::run` without `agent_user`, so test code written by the implementer runs as `<loop_user>` with access to the signing key.
3. **Kit settings read at different times (MEDIUM):** `Loop.pm` reads `aapp.testCommand` and `aapp.planWorktrees` at startup, while `governance`, `governanceHandler`, `aapp.integrate`, and `aapp.issueAutoClose` are read later in `_run_item` right before `can_land()`.
4. **Prompt visibility of active kit limits (SMALL):** On a system install, the agent's `aapp` commands read system `main.conf` directly, so passed env vars are informational only; surfacing useful limits (such as `aapp.fixMaxFiles`, `aapp.fixMaxLines`) in the implementer prompt avoids guesswork.

*(Installer-only items from the same review — adding `<loop_user>` and `<agent_user>` to group `aapp` for `/var/log/aapp/kit.log`, and the `allow-dev-kit` trials-only warning — are carried in **P-5**.)*

---

## 2. Technical Blueprint
*(Draft blueprint pending Open Questions Q1–Q4; Q1 must be settled first because it determines the repository topology between `<loop_user>` and `<agent_user>`.)*

### 2.1 Repository & `.git/config` Isolation Boundary (Pending Q1)
- **Problem:** `aapp-loop` currently runs `git status`, `git diff`, `git rev-parse`, and `aapp` commands as `<loop_user>` in a worktree/repository whose `.git/config` is writable by `<agent_user>`.
- **Candidate Option A (Agent Clone + Fetch):**
  - Give `<agent_user>` its own clone of the repository (owned by `<agent_user>`, never directly operated on by `<loop_user>`'s `git` against agent-writable config).
  - `<loop_user>` transfers commits/refs between its own repository and the agent's clone by fetching with `upload-pack` executed as `<agent_user>` (e.g. via `sudo -n -H -u <agent_user> -- /usr/bin/env git-upload-pack`), or an equivalent boundary that never reads `<agent_user>`'s `.git/config` as `<loop_user>`.
  - Covers syncing code branches, `.plans`, and `.agents` refs cleanly, and updates Gate A / Gate B / handoff (`aapp done`, `aapp issue close`) to inspect and land from `<loop_user>`'s own repository.
- **Candidate Option B (Shared Repo with Restricted `.git/config`):**
  - Keep a single shared repository and lock `.git/config` (and hooks/info) to `<loop_user>` read-only. Known risk: Git and `aapp` create lock/state files directly inside `.git/`, making a read-only `.git/` fragile.

### 2.2 Gate A Test Execution as `<agent_user>` (Pending Q2)
- In `lib/AAPP/Loop/Item.pm` (`check_gate_a`) and `lib/AAPP/Loop.pm`: when `[isolation].agent_user` is configured, run `aapp.testCommand` via `AAPP::Loop::Runner::run` with `agent_user => $agent_user` and `env => AAPP::Loop::Signing::isolated_env()` (no signing socket, no signing secrets).
- Because `Runner::build_isolated_cmd` wraps commands in `sudo -n -H -u <agent_user> -- /usr/bin/env ...`, P-5's existing `/usr/bin/env` sudoers rule already permits running `[ 'sh', '-c', $test_cmd ]` as `<agent_user>`.

### 2.3 Run-Start Kit Settings Snapshot (Pending Q3)
- In `lib/AAPP/Loop.pm` (`main`): read all kit settings used by the loop once at startup (`testCommand`, `planWorktrees`, `governance`, `governanceHandler`, `integrate`, `issueAutoClose`, `fixMaxFiles`, `fixMaxLines`) via `AAPP::Config` / `AAPP::Governance` into a single `$kit_cfg` snapshot hashref.
- Pass `$kit_cfg` into `_run_item` so `can_land()` and `implementer_prompt()` use the startup snapshot consistently for the entire run instead of re-reading mid-run.

### 2.4 Implementer Prompt Limits Context (Pending Q4)
- Pass relevant read-only kit settings from `$kit_cfg` (e.g. `fixMaxFiles`, `fixMaxLines` for issues) into `AAPP::Loop::Item::implementer_prompt` so the implementer sees active constraints upfront.
- Do not rely on environment variables for enforcement (the agent can modify its own env; `aapp` enforces system `main.conf` directly).

### 🔄 Migration & Compatibility Strategy
- **Compatibility Mode**: `Clean Break`
- **Fallback Inventory**: `None (Clean Break)`

---

## 🔨 3. Implementation Steps & Execution Checklist

### Phase 1: Repository Isolation (Finalize after Q1)
- [ ] Task 1.1: Implement the Q1-selected repository boundary between `<loop_user>` and `<agent_user>` so `<loop_user>` never executes `git` against an agent-writable `.git/config`.

### Phase 2: Test Isolation, Settings Snapshot & Prompt Context
- [ ] Task 2.1: Run `aapp.testCommand` in `AAPP::Loop::Item::check_gate_a` as `<agent_user>` with `isolated_env()` when `[isolation].agent_user` is configured.
- [ ] Task 2.2: Read all kit settings used by `aapp-loop` once at run start in `lib/AAPP/Loop.pm` and pass the snapshot to `_run_item` / `can_land` / `implementer_prompt`.
- [ ] Task 2.3: Include the Q4-selected kit settings (such as fix limits) in `AAPP::Loop::Item::implementer_prompt`.

### Phase 3: Verification & Documentation
- [ ] Task 3.1: Add regression tests in `t/loop.t` (and isolation tests) covering Gate A `agent_user` test execution, run-start config snapshotting, prompt limit rendering, and the Q1 repository boundary; run `prove -lr t/`.
- [ ] Task 3.2: Update `README.md`, `ARCHITECTURE.md`, and `.agents/CODEMAP.md` to document the hardened isolation boundary and config snapshot behavior.

---

## 💥 4. Blast Radius & System Boundaries
*(Preliminary Target Files — refine after Q1 is settled; if Q1 changes sudoers or group layout, `scripts/install` and `t/installer.t` may also join.)*

### 📂 Target Files (Modifications & Additions)
- [ ] `lib/AAPP/Loop.pm` -> Snapshot kit settings once at startup; wire `agent_user` into Gate A test run; implement Q1 repository boundary.
- [ ] `lib/AAPP/Loop/Item.pm` -> Accept `agent_user` / `test_env` in `check_gate_a()`; render active kit limits in `implementer_prompt()`.
- [ ] `lib/AAPP/Loop/Runner.pm` -> Support any isolated fetch/helper invocation required by Q1 (if needed).
- [ ] `templates/loop/implementer.md` -> Document/reference the surfaced kit limits section if needed.
- [ ] `t/loop.t` -> Tests for Gate A `agent_user` test execution, run-start kit config snapshot, prompt limits, and Q1 isolation.
- [ ] `README.md` -> Document the hardened two-user repository and test isolation model.
- [ ] `ARCHITECTURE.md` -> Update execution lifecycle and isolation boundary documentation.
- [ ] `.agents/CODEMAP.md` -> Update module contracts for changed signatures.

### 🛑 Out of Bounds (Do Not Touch)
- [ ] `lib/AAPP/Loop/Vendor.pm`, `lib/AAPP/Loop/Vendor/Antigravity.pm`, `lib/AAPP/Loop/Vendor/Claude.pm` -> Vendor adapters unchanged.
- [ ] `libexec/gpg-sign`, `libexec/passphrase`, `libexec/sign-client` -> Signing helpers unchanged.

---

## ❓ 5. Open Questions (Optional / Gate)
* [ ] **Question 1 (HIGH — settle first):** How should `<loop_user>` and `<agent_user>` share the repository so `<loop_user>` never runs `git` against an agent-writable `.git/config` (`core.fsmonitor`, `core.hooksPath`, etc.)?
  - **Option A (Recommended):** Give `<agent_user>` its own clone of the repository, and let `<loop_user>` fetch commits/refs from it (running `git-upload-pack` as `<agent_user>` so `<loop_user>` never reads the agent's `.git/config`).
  - **Option B:** Keep a shared repository and attempt to restrict `.git/config` ownership/permissions (fragile because `git` and `aapp` write lock/state files in `.git/`).
* [ ] **Question 2 (HIGH):** Confirm running `aapp.testCommand` in Gate A as `<agent_user>` with `isolated_env()` (no signing socket or secrets) whenever `[isolation].agent_user` is configured.
* [ ] **Question 3 (MEDIUM):** Confirm reading all kit settings (`testCommand`, `planWorktrees`, `governance`, `governanceHandler`, `integrate`, `issueAutoClose`, plus prompt limits) once at run start and holding that snapshot for the whole run.
* [ ] **Question 4 (SMALL):** Which kit settings should `implementer_prompt()` surface as informational context — e.g. `aapp.fixMaxFiles` and `aapp.fixMaxLines` for issues only, or also plan settings like `aapp.commitMode` / `aapp.changelogMode`?

---

## 📦 6. Change Log & Refinement History
* **2026-12-30:** Drafted from `agent-planning-kit` P-268 / P-263 review findings for `aapp-loop` runtime isolation hardening.
