# 🗺️ Plan P-2: Live Trial Script
* **Created:** 2026-12-29
* **Last Refined:** 2026-12-29
* **Target Issue:** none
* **Plan ID:** P-2
* **Changelog:** Added: Add reusable live-trial setup and cleanup helper script
* **Commit Mode:** microcommits
* **Changelog Mode:** plan
* **Status:** ✅ Done
* **Base:** `247d9bf` (develop)
* **Worktree:** .workspace/P2 (plan/P2-live-trial-script)
* **Commits:** `b8e024c`
<!-- AAPP-PROTOCOL:START v0.9.0 -->
<!-- AAPP-PROTOCOL:END -->

---

## 1. Context & Architectural Goal
P-1 (`Agent Execution And Review Loop`) was verified using a manually created throwaway signed repository, SSH key, and `loop.conf`. Whenever `aapp-loop`, the kit APIs, or vendor CLIs change in the future, re-creating that sandbox by hand is slow and error-prone.

This plan adds a small, standalone helper script (`scripts/live-trial.pl` or `scripts/live-trial.sh` — see Question 1) that creates, resets, optionally runs, and cleans up a self-contained throwaway AAPP repository with:
- A throwaway SSH signing key (`chmod 600`, outside the repo) with `commit.gpgsign = yes`.
- `aapp init`, `aapp.testCommand`, `aapp.planWorktrees = on`, `aapp.governance = autonomous`, `aapp.issueAutoClose = yes`, `aapp.aiAttribution = lax`.
- One small fixture codebase (`greet.pl`, `t/greet.t`, `CHANGELOG.md`).
- Configurable scenario seed (plan only, issue only, both, or amendment-request scenario where an extra file is intentionally omitted from Target Files).
- A generated `loop.conf` using placeholders / current user-supplied models (no hardcoded model IDs).
- A `clean` subcommand to remove the throwaway directory safely after testing.

---

## 2. Technical Blueprint
- **Single self-contained script** under `scripts/` using only core Perl 5.26+ (or POSIX `sh`), with zero external dependencies.
- **Subcommands (bare tokens):**
  - `setup [dir <path>] [scenario plan|issue|both|amend] [impl <vendor>:<model>] [rev <vendor>:<model>]` — creates/resets the throwaway signed repo, seeds the chosen scenario (default: `both`, 1 queued issue + 1 frozen queued plan; `amend` omits a required file from Target Files to exercise `aapp amend request`), writes `loop.conf` with comments, and prints the exact `aapp-loop` command to run.
  - `run [dir <path>] [mode plans|issues|all] [rereview]` — executes `aapp-loop` inside the trial repo using its generated `loop.conf`, then prints `events.jsonl` if present.
  - `clean [dir <path>]` — removes the throwaway directory (refusing to delete unless it contains the script's marker file, e.g. `.aapp-loop-trial`).
- **Safety invariants:**
  - Never touches the caller's real repository or `~/.ssh`.
  - Refuses `clean` on any directory missing the marker file.
  - Never hardcodes vendor model IDs; requires explicit values or prints a placeholder reminding the user to run `aapp-loop models`.
- **Tests:** A unit test in `t/live_trial.t` covering `setup` (in a `tempdir`, verifying repo init, signing key permissions, config syntax via `AAPP::Loop::Config::load`, and seeded scenario files) and `clean` (verifying marker refusal and safe removal), without invoking real agent CLIs.
- **Docs:** Brief mention in `README.md` showing how to run a live trial and clean it up afterwards.

### 🔄 Migration & Compatibility Strategy
- **Compatibility Mode**: `Clean Break`
- **Fallback Inventory**: `None (Clean Break)`

---

## 🔨 3. Implementation Steps & Execution Checklist

### Phase 1: Script Implementation
- [x] Task 1.1: Create `scripts/live-trial.pl` (Perl 5.26+, core modules only) with `setup` (throwaway SSH key, `aapp init`, fixture files, `plan|issue|both|amend` scenario seeding, generated `loop.conf`), `run` (executes `aapp-loop` and prints `events.jsonl`), and marker-guarded `clean`.

### Phase 2: Verification & Documentation
- [x] Task 2.1: Add `t/live_trial.t` verifying `setup` output, SSH key permissions, valid `loop.conf`, marker-guarded `clean`, and refusing non-trial directories.
- [x] Task 2.2: Document the live-trial helper usage in `README.md` and run `prove -lr t/`.

---

## 💥 4. Blast Radius & System Boundaries

### 📂 Target Files (Modifications & Additions)
- [ ] `NEW FILE` -> `scripts/live-trial.pl` -> Standalone helper script for setting up and cleaning a throwaway signed live-trial repository.
- [ ] `NEW FILE` -> `t/live_trial.t` -> Unit tests for setup, generated config validity, and marker-guarded cleanup.
- [ ] `README.md` -> Short section documenting the live-trial helper commands.
- [x] `scripts/live-trial` -> R1 (by P-2)

### 🛑 Out of Bounds (Do Not Touch)
- [ ] `lib/AAPP/` -> No changes to `aapp-loop` runtime modules.
- [ ] `aapp-loop` -> No changes to the main CLI executable.

### Amendments
- **R1** 2026-12-29 · P-2 · `scripts/live-trial` · Rename scripts/live-trial.pl to scripts/live-trial — closed · landed `b8e024c`

---

## ❓ 5. Open Questions (Optional / Gate)
* [x] **Question 1:** Keep the helper in **Perl 5.26+ (`scripts/live-trial.pl`)** to match the rest of the repository and reuse `AAPP::Loop::Config` / core `File::Temp`, or prefer a POSIX shell script (`scripts/live-trial.sh`)? — **Decision:** Perl 5.26+ (`scripts/live-trial.pl`).
* [x] **Question 2:** Should `setup` default to creating a **both** scenario (1 queued issue + 1 frozen queued plan), and include `amend` as an optional scenario for testing `aapp amend request`? — **Decision:** Yes — default to `both` and include `amend` as a scenario.
* [x] **Question 3:** Should the helper live **only** as a `setup` + `clean` tool (printing the `aapp-loop` command for you to run), or also offer a `run` subcommand that executes `aapp-loop` and prints `events.jsonl`? — **Decision:** Include a `run` subcommand that executes `aapp-loop` and prints `events.jsonl`.

---

## 📦 6. Change Log & Refinement History
* **2026-12-29:** Plan implementation completed and archived to done/.
* **2026-12-29:** Commit Mode switched to microcommits (config) for b88b5a3.
* **2026-12-29:** Plan frozen and activated into ⚡ In Development via freeze-start.
* **2026-12-29:** Drafted as a follow-up plan after P-1 landed.
* **2026-12-29:** Resolved Questions 1–3: Perl 5.26+ (`scripts/live-trial.pl`), default `both` scenario with `amend` option, and added `run` subcommand printing `events.jsonl`.
