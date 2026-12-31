# 🗺️ Plan P-7: Docs Layered Manual
* **Created:** 2026-12-31
* **Last Refined:** 2026-12-31
* **Target Issue:** None
* **Plan ID:** P-7
* **Changelog:** Changed: Split README.md into a concise landing page and layered docs under docs/guides/ and docs/reference/
* **Commit Mode:** microcommits
* **Changelog Mode:** plan
* **Status:** ✅ Done
* **Base:** `8ffc15a` (develop)
* **Worktree:** .workspace/P7 (plan/P7-docs-layered-manual)
* **Commits:** `e9c41c5`
<!-- AAPP-PROTOCOL:START v0.9.0 -->
<!-- AAPP-PROTOCOL:END -->

---

## 1. Context & Architectural Goal
`README.md` has grown into a full operator manual covering installation, multi-user isolation, configuration, amendment-request mechanics, signing, live trials, terminal transcripts, and `events.jsonl` schemas. Separating the landing page from the manual keeps `README.md` scannable for newcomers without shrinking any human-facing detail.

This plan mirrors `agent-planning-kit`'s layered `docs/` layout (creating only directories that have content now: `docs/guides/` and `docs/reference/`) and fixes the gaps found in `README.md`:
- Separate `loop.conf` configuration into its own reference chapter, moving the `templates/loop/loop.conf.example` sync check in `t/loop_config.t` to point at it.
- Expand logging documentation to explain per-turn logs, resume state files, `events.jsonl`, and headless failure monitoring.
- Fix misplaced `models` and exit-code notes (move under Commands), replace draft phrasing (`Default proposed value: 3`), add `config_tamper` to the event list, and add a short quick-start flow to `README.md`.

---

## 2. Technical Blueprint
1. **`README.md`** (concise landing page):
   - What `aapp-loop` is, core rule (`Implementation Review Only`), prerequisites (`aapp` kit, Perl 5.26+).
   - Minimal installation pointer and 3-command quick start (`aapp-loop models`, `aapp-loop issues`, `aapp-loop plans`).
   - Brief command overview (`plans`, `issues`, `all`, `models`, exit codes) and test command (`prove -lr t/`).
   - Navigation links to `docs/guides/manual.md`, `docs/reference/configuration.md`, `docs/reference/logging.md`, and `ARCHITECTURE.md`.
2. **`docs/guides/manual.md`** (full human/operator manual — no shrinking of existing detail):
   - Host installation, bare-token installer options, layout, accounts, `sudo`/`doas` rules, system-kit check, safe uninstall.
   - Commands reference (`plans`, `issues`, `all`, `models`, `rereview`, exit codes — fixing the misplaced bullets from `README.md`).
   - Live trial helper (`scripts/live-trial` setup, run, clean, `amend` scenario).
   - How amendment requests work (state that default `max_request_turns` is `3`, removing "proposed" draft phrasing).
   - Signing keys (`ssh`, `openpgp`, `passphrase_cmd`).
   - Two-user isolation (`[isolation]`, signing proxy, Gate A isolation, `.git/config` SHA-256 verification, residual limits, kit settings snapshot, readability requirements).
   - Outcomes and troubleshooting (denied `agy` command, stale `max_request_turns` state, Ctrl-C handling).
   - Cross-links to `docs/reference/configuration.md` and `docs/reference/logging.md`.
3. **`docs/reference/configuration.md`** (dedicated configuration chapter):
   - Three-layer config merge order (central, per-repo `<repo-id>`, explicit CLI `config <path>`), ownership rules, fail-closed behavior.
   - Section-by-section reference for `[roles]`, `[limits]`, `[commands]` (`allow` vs `allow_extra`, forbidden prefixes), `[issues]`, `[logs]`, `[signing]`, `[isolation]`, `[vendor.antigravity]`, `[vendor.claude]`.
   - Full `loop.conf` `ini` example synced verbatim with `templates/loop/loop.conf.example`.
   - Per-repo partial override example showing `[commands].allow_extra`.
4. **`docs/reference/logging.md`** (expanded logging and headless monitoring reference):
   - Directory layout under `<log-root>/<repo-id>/` and why records live outside the repository.
   - Clear explanation of **per-turn logs** (`turns/<id>-r<round>-<role>-t<try>.log`): what each file captures (`stdout` + `stderr` `stream-json` for a single CLI invocation), how `<id>`, `<round>`, `<role>`, and `<try>` map to retries/resumes, and how to inspect a failed or denied turn.
   - `state/<item-id>.json` lifecycle (resume state, removed only after landing/closing succeeds) and `events.jsonl` schema, exact leading key order, and complete common event types including `config_tamper`.
   - Practical **headless monitoring** guidance: tailing `events.jsonl` directly (not `aapp.logFile`), detecting stalls/failures/tampering (`turn_end` with `ok:false`, `config_tamper`, `signal`, `item_end` outcomes, `run_end` exit code), and how to trace a bad event straight to its `log_path` turn log.
   - Terminal output sample and `events.jsonl` sample preserved from current `README.md`.
5. **`t/loop_config.t`**:
   - Update the template-sync assertion (currently reading `README.md`) to read `docs/reference/configuration.md` and verify its first `ini` block matches `templates/loop/loop.conf.example` verbatim.
6. **`ARCHITECTURE.md`**:
   - Update `§3 Global Structural Mapping` to list `README.md` (concise landing page), `docs/guides/manual.md`, `docs/reference/configuration.md`, and `docs/reference/logging.md`.

### 🔄 Migration & Compatibility Strategy
- **Compatibility Mode**: `Clean Break` (Default)
- **Fallback Inventory**: `None (Clean Break)`

---

## 🔨 3. Implementation Steps & Execution Checklist

### Phase 1: Create Layered Docs
- [x] Task 1.1: Create `docs/guides/manual.md` preserving all detailed operator instructions and fixing the misplaced `models`/exit-code bullets and `Default proposed value: 3` phrasing.
- [x] Task 1.2: Create `docs/reference/configuration.md` with the 3-layer merge explanation, section reference, verbatim `templates/loop/loop.conf.example` `ini` block, and per-repo `allow_extra` example.
- [x] Task 1.3: Create `docs/reference/logging.md` covering per-turn logs, resume state, `events.jsonl` schema/sample, `config_tamper`, terminal sample, and headless monitoring guidance.

### Phase 2: Slim README & Update References
- [x] Task 2.1: Rewrite `README.md` as a concise landing page with overview, quick start, command summary, and links to `docs/` and `ARCHITECTURE.md`.
- [x] Task 2.2: Update `t/loop_config.t` so the `templates/loop/loop.conf.example` sync check reads `docs/reference/configuration.md`.
- [x] Task 2.3: Update `ARCHITECTURE.md` `§3 Global Structural Mapping` with the new `docs/` structure.

### Phase 3: Verification
- [x] Task 3.1: Run `prove -lr t/` and confirm all tests pass, including the `configuration.md` template sync check.
- [x] Task 3.2: Check internal relative links across `README.md`, `docs/guides/manual.md`, `docs/reference/configuration.md`, `docs/reference/logging.md`, and `ARCHITECTURE.md`.
- [x] Task 3.3: Verify `CHANGELOG.md` entry covers the change via `aapp commit` and log any out-of-scope findings with `aapp issue log`.

---

## 💥 4. Blast Radius & System Boundaries

### 📂 Target Files (Modifications & Additions)
- [ ] `README.md` -> Slim to concise landing page with quick start and links to `docs/`.
- [ ] `NEW FILE` -> `docs/guides/manual.md` -> Full human/operator manual preserving all existing detail.
- [ ] `NEW FILE` -> `docs/reference/configuration.md` -> Dedicated `loop.conf` reference with template-synced `ini` example and per-repo example.
- [ ] `NEW FILE` -> `docs/reference/logging.md` -> Expanded logging, per-turn logs, and headless monitoring reference.
- [ ] `t/loop_config.t` -> Point template-sync assertion from `README.md` to `docs/reference/configuration.md`.
- [ ] `ARCHITECTURE.md` -> Update §3 structural map for the new `docs/` layout.

### 🛑 Out of Bounds (Do Not Touch)
- [ ] `templates/loop/loop.conf.example` -> Source of truth for `loop.conf`; docs match it, not vice versa.
- [ ] `lib/` -> No code changes; documentation restructure only.
- [ ] `scripts/` -> No changes to `install` or `live-trial`.

---

## ❓ 5. Open Questions (Optional / Gate)
* [x] **Question 1:** What should replace the placeholder release download URL (`https://example.invalid/aapp-loop-<version>.tar.gz`) in the installation instructions — a real release URL, or keep it clearly marked as a placeholder until the first release is published? — **Decision:** Keep it clearly marked as a placeholder until the first release is published.

---

## 📦 6. Change Log & Refinement History
* **2026-12-31:** Plan implementation completed and archived to done/.
* **2026-12-31:** Plan frozen and activated into ⚡ In Development via freeze-start.
* **2026-12-31:** Drafted P-7 to separate `README.md` from the full human manual using `docs/guides/` and `docs/reference/`.
* **2026-12-31:** Answered Q1: keep the release download URL clearly marked as a placeholder until the first release is published.
* **2026-12-31:** Implemented all tasks in commit `861f14b`; `prove -lr t/` passed (9 files, 75 tests) and all relative markdown links verified.
* **2026-12-31:** Clarified wording and corrected exit codes, turn-log names, heartbeats and resume-state behaviour in the docs; `prove -lr t/` passed and all relative links re-verified.
