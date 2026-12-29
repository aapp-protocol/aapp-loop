# 🗺️ Plan P-3: Log Dir And Config Layers
* **Created:** 2026-12-29
* **Last Refined:** 2026-12-29
* **Target Issue:** none
* **Plan ID:** P-3
* **Changelog:** Changed: Move runtime logs outside the repo and support 3-tier loop.conf lookup
* **Commit Mode:** atomic
* **Changelog Mode:** plan
* **Status:** 🟣 Under Review
* **Base:** none
* **Commits:** none
<!-- AAPP-PROTOCOL:START v0.9.0 -->
<!-- AAPP-PROTOCOL:END -->

---

## 1. Context & Architectural Goal
After P-1 and P-2 landed, two operational gaps remain:
1. **Log storage:** `events.jsonl` and `turns/*.log` are written inside `.plans/pickup/scratch/loop/`, keeping growing runtime logs inside the repository tree instead of a proper state/log directory.
2. **Configuration lookup:** `loop.conf` currently supports only the central system file (`sys_conf_dir/loop.conf`) or an explicit CLI `config <path>`. Supporting three levels — **central system**, **per-repo general**, and **explicit CLI** — lets teams set safe defaults globally, tune limits/commands per repository, and override temporarily from the command line.

---

## 2. Technical Blueprint

### A. External Log Home (`AAPP::Loop::State`)
- Default log root (when `log_dir` is not set in `loop.conf`):
  - Effective UID 0 (or system/service context): `/var/log/aapp-loop/<repo-id>/`
  - Unprivileged user: `$XDG_STATE_HOME/aapp/loop/<repo-id>/` (falling back to `$HOME/.local/state/aapp/loop/<repo-id>/`).
- `<repo-id>` is a deterministic, filesystem-safe slug derived from the repository's real path (e.g. basename + short SHA-1/SHA-256 hash so two clones with the same folder name never collide).
- Optional `[logs]` section with `dir = <path>` overrides the default log root (or `log_dir` — confirm key name in Question 3).
- `events.jsonl` and `turns/*.log` live under `<log-root>/`. Resume state (`<item-id>.json`) stays either under `.plans/pickup/scratch/loop/` (tied to the repo) or moves under `<log-root>/` — see Question 4.

### B. 3-Tier Config Resolution (`AAPP::Loop::Config`)
- Order from lowest to highest precedence:
  1. **Central system config:** `AAPP::Paths::sys_conf_dir()/loop.conf` (root-owned, not group/other writable).
  2. **Per-repo general config:** path decided in Question 1 (e.g. `<repo>/.plans/pickup/loop.conf` or `<repo>/.aapp/loop.conf`).
  3. **CLI explicit config:** `config <path>`.
- Exact behavior (**merge key-by-key** vs **highest-present file wins**) is decided in Question 2.
- Security invariant: forbidden `commands.allow` prefixes (`aapp amend approve|refuse|decision`) remain rejected at every layer.

### C. Docs & Tests
- Update `t/loop_config.t` and `t/loop.t` to cover 3-tier resolution, default log dir derivation, `<repo-id>` collision safety, and `[logs].dir` override.
- Update `README.md` and `ARCHITECTURE.md` with the 3 config layers and the external log layout.

### 🔄 Migration & Compatibility Strategy
- **Compatibility Mode**: `Clean Break`
- **Fallback Inventory**: `None (Clean Break)`

---

## 🔨 3. Implementation Steps & Execution Checklist

### Phase 1: Config Layers
- [ ] Task 1.1: Add 3-tier config resolution (central system, per-repo general, CLI explicit) in `lib/AAPP/Loop/Config.pm` and wire it in `lib/AAPP/Loop.pm`.
- [ ] Task 1.2: Add `[logs]` config key (`dir`) validation in `lib/AAPP/Loop/Config.pm`.

### Phase 2: External Log Home
- [ ] Task 2.1: Update `lib/AAPP/Loop/State.pm` to write `events.jsonl` and `turns/*.log` under the resolved log dir (`<log-root>/<repo-id>/`), keeping unique filenames and atomic/safe directory creation.
- [ ] Task 2.2: Update `scripts/live-trial` to pass or print the resolved `events.jsonl` path instead of hardcoding `.plans/pickup/scratch/loop/events.jsonl`.

### Phase 3: Verification & Documentation
- [ ] Task 3.1: Update `t/loop_config.t` and `t/loop.t` for 3-tier config lookup, forbidden-allow enforcement across layers, and external log dir placement; run `prove -lr t/`.
- [ ] Task 3.2: Update `README.md` and `ARCHITECTURE.md` documenting the 3 config tiers and log directory layout.

---

## 💥 4. Blast Radius & System Boundaries

### 📂 Target Files (Modifications & Additions)
- [ ] `lib/AAPP/Loop/Config.pm` -> 3-tier config lookup and `[logs].dir` validation.
- [ ] `lib/AAPP/Loop/State.pm` -> External default log dir resolution (`<repo-id>`) and configurable `log_dir`.
- [ ] `lib/AAPP/Loop.pm` -> Pass resolved repo/config paths into `Config` and `State`, report config sources in summary.
- [ ] `scripts/live-trial` -> Print `events.jsonl` from the configured/resolved log dir.
- [ ] `t/loop_config.t` -> Tests for 3-tier config lookup and `[logs].dir`.
- [ ] `t/loop.t` -> Tests for external log dir placement and `<repo-id>` uniqueness.
- [ ] `README.md` -> Document 3-tier config files and log directory defaults.
- [ ] `ARCHITECTURE.md` -> Update log layout and config resolution notes.

### 🛑 Out of Bounds (Do Not Touch)
- [ ] `lib/AAPP/Loop/Runner.pm` -> Subprocess runner unchanged.
- [ ] `lib/AAPP/Loop/Signing.pm` -> Signing behavior unchanged.
- [ ] `lib/AAPP/Loop/Vendor/` -> Vendor adapters unchanged.

---

## ❓ 5. Open Questions (Optional / Gate)
* [ ] **Question 1:** Where should the **per-repo general config** live?
  - Option A: `<repo>/.plans/pickup/loop.conf` (local only, never committed — safe for per-machine models/paths).
  - Option B: `<repo>/.aapp/loop.conf` (tracked in repo, or gitignored).
* [ ] **Question 2:** Should the 3 config layers **override whole-file** (CLI > per-repo > central, whichever exists first) or **merge key-by-key** (central provides defaults, per-repo overrides specific keys, CLI overrides on top)?
* [ ] **Question 3:** Keep the security invariant that **central system config** must be root-owned (unless overridden by `config <path>`), and allow **per-repo config** to be owned by the running user?
* [ ] **Question 4:** Should the tiny resume cursor (`<item-id>.json`) stay in `.plans/pickup/scratch/loop/` (tied to the repo) while `events.jsonl` and `turns/*.log` move to the external log dir, or should all three move to `<log-root>/`?

---

## 📦 6. Change Log & Refinement History
* **2026-12-29:** Drafted after P-2 landed to give logs a proper home outside the repo and support 3-tier `loop.conf` lookup.
