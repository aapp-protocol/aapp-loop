# 🗺️ Plan P-6: Runtime Isolation Hardening
* **Created:** 2026-12-30
* **Last Refined:** 2026-12-30
* **Target Issue:** none
* **Plan ID:** P-6
* **Changelog:** Changed: Verify .git/config SHA-256 across agent turns, run Gate A tests as agent_user, snapshot kit settings at run start, and surface active settings in the implementer prompt
* **Commit Mode:** microcommits
* **Changelog Mode:** plan
* **Status:** ⚡ In Development
* **Base:** `ed6d64d` (develop)
* **Worktree:** .workspace/P6 (plan/P6-runtime-isolation-hardening)
* **Commits:** `ba3b2cb`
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
With `agent-planning-kit` **P-263** (system install + `/var/log/aapp/kit.log`), **P-264** (shared-repo commit record), **P-265** (external hook registry), and **P-268** (guarded `aapp.*` settings in system `main.conf`), the kit prevents an isolated `<agent_user>` from loosening guarded `aapp.*` settings or registering kit hooks via `.git/config`.

Four runtime gaps remain in `aapp-loop` itself:
1. **Shared `.git/config` tampering (HIGH):** Because `<loop_user>` and `<agent_user>` share the repository via `<agent_group>` (P-4), `<agent_user>` can write `.git/config`. Git itself executes programs named in `.git/config` (`core.fsmonitor`, `core.hooksPath`, `diff.external`, etc.) whenever `<loop_user>` runs `git status`, `git diff`, or `aapp`.
2. **Tests run as `<loop_user>` (HIGH):** `AAPP::Loop::Item::check_gate_a` runs `aapp.testCommand` via `Runner::run` without `agent_user`, so test code written by the implementer executes with `<loop_user>`'s privileges and signing key access.
3. **Kit settings read at different times (MEDIUM):** `Loop.pm` reads `aapp.testCommand` and `aapp.planWorktrees` at startup, while `governance`, `governanceHandler`, `aapp.integrate`, and `aapp.issueAutoClose` are read later in `_run_item` right before `can_land()`.
4. **Prompt visibility of active kit settings (SMALL):** On a system install, the agent's `aapp` commands read system `main.conf` directly, so environment variables are informational only; surfacing the active kit settings in the implementer prompt lets the agent follow repository constraints (test command, commit/changelog modes, fix limits, etc.) without guessing or tripping pre-commit refusals.

*(Installer-only items from the same review — adding `<loop_user>` and `<agent_user>` to group `aapp` for `/var/log/aapp/kit.log`, and the `allow-dev-kit` trials-only warning — are carried in **P-5**.)*

---

## 2. Technical Blueprint

### 2.1 `.git/config` SHA-256 Integrity Check (`AAPP::Loop`)
- Keep the existing shared-repository topology (no separate agent clone).
- Add a core-Perl (`Digest::SHA`, `lstat`) helper `AAPP::Loop::hash_git_config($repo, $worktree)` that reads raw file bytes **directly in Perl without invoking `git`**:
  - Locates the common git config file (`<repo>/.git/config`, resolving a `.git` gitdir file if needed without executing `git`).
  - Refuses immediately if `.git/config` is missing, unreadable, or a symlink (`-l`).
  - Computes SHA-256 of `.git/config` raw bytes.
  - Also inspects raw `[include]` / `[includeIf]` `path = ...` lines (if any) and any per-worktree `config.worktree` file (when `extensions.worktreeConfig` is enabled), refusing symlinks and including each file's canonical path + SHA-256 in the combined digest.
- **Snapshot & verify lifecycle (when `[isolation].agent_user` is configured):**
  - Snapshot the digest right before starting any `<agent_user>` turn (implementer, reviewer, or request turn) — after `<loop_user>`'s own `aapp` steps (`plan start`, `issue fix`, `done`, `issue close`, etc.).
  - Re-verify the digest immediately after the `<agent_user>` turn exits (and before Gate A runs `aapp.testCommand` or any `<loop_user>` `git` / `aapp` command).
  - On mismatch or symlink/read failure: log a `config_tamper` event in `events.jsonl`, print `aapp-loop: .git/config changed during agent turn; stopping run` to stderr, stop the run immediately (exit 1, never running `git` or `aapp` as `<loop_user>`), and leave the item `failed`/`interrupted`.
- **Documented residual limits (`README.md`, `ARCHITECTURE.md`):**
  - `.githooks/` (where `core.hooksPath` points) must remain non-writable by `<agent_user>` (owned by `<loop_user>` or `root`, `0755`/`0644`), since editing a hook script does not change `.git/config`.
  - A detached background process left behind by `<agent_user>` could theoretically race the check (TOCTOU) between hash verification and `git` execution.

### 2.2 Gate A Test Execution as `<agent_user>` (`AAPP::Loop::Item`, `AAPP::Loop`)
- Extend `AAPP::Loop::Item::check_gate_a(%opt)` to accept optional `agent_user` and `test_env` parameters.
- When `agent_user` is defined and non-empty, the default `$run_tests` closure executes:
  ```perl
  AAPP::Loop::Runner::run(
      cmd        => [ 'sh', '-c', $cmd ],
      cwd        => $worktree,
      agent_user => $agent_user,
      env        => $test_env,
  );
  ```
- In `lib/AAPP/Loop.pm`, pass `agent_user => $agent_user` and `test_env => { %{ _iso_hook_env( $repo, $opt{kit_base} ) }, %{ AAPP::Loop::Signing::isolated_env() } }` (no signing socket, no signing secrets) whenever `[isolation].agent_user` is configured.
- Because `Runner::build_isolated_cmd` wraps commands in `sudo -n -H -u <agent_user> -- /usr/bin/env ...`, P-5's existing `/usr/bin/env` sudoers rule already permits running `[ 'sh', '-c', $test_cmd ]` as `<agent_user>`.
- When `[isolation].agent_user` is unset (local / single-user mode), behavior is unchanged.

### 2.3 Run-Start Kit Settings Snapshot (`AAPP::Loop`)
- Add `AAPP::Loop::_load_kit_settings()` called **once** during preflight in `main()` (via `AAPP::Config` and `AAPP::Governance`, which read system `main.conf` on a system install per P-268).
- Snapshot all kit settings used by the loop and by the implementer prompt into a single `$kit_cfg` hashref held for the entire run:
  - **Loop decisions:** `test_cmd` (`aapp.testCommand`), `plan_worktrees` (`aapp.planWorktrees`), `governance` (`AAPP::Governance::governance_mode()`), `governance_handler` (`AAPP::Governance::governance_handler()`), `integrate` (`aapp.integrate`), `issue_auto_close` (`AAPP::Config::issue_auto_close()`).
  - **Implementer prompt context:** `commit_mode` (`aapp.commitMode`), `changelog_mode` (`aapp.changelogMode`), `ai_attribution` (`aapp.aiAttribution`), `subject_max_len` (`aapp.subjectMaxLen`), `changelog_max_len` (`aapp.changelogMaxLen`), `fix_max_files` (`aapp.fixMaxFiles`), `fix_max_lines` (`aapp.fixMaxLines`), `max_emergency_hotfixes` (`aapp.maxEmergencyHotfixes`), `dev_branch` (`aapp.devBranch`), `require_gpg_signing` (`aapp.requireGpgSigning`).
- Pass `$kit_cfg` into `_run_item()` so `can_land()` and `implementer_prompt()` read exclusively from the run-start snapshot rather than re-reading `AAPP::Config` mid-run.

### 2.4 Implementer Prompt Active Settings Context (`AAPP::Loop::Item`, `templates/loop/implementer.md`)
- Extend `AAPP::Loop::Item::implementer_prompt(%opt)` to accept `kit_settings => \%kit_cfg` and render a concise `### Active Repository Settings (read-only)` block containing the settings relevant to the item:
  - **Always (when defined):** `testCommand`, `commitMode`, `changelogMode`, `aiAttribution`, `subjectMaxLen`, `changelogMaxLen`, `devBranch`, `requireGpgSigning`.
  - **Issues:** `fixMaxFiles`, `fixMaxLines` (noting `0` means disabled).
  - **Plans:** `maxEmergencyHotfixes`.
- Note in `templates/loop/implementer.md` that these values are informational (enforced by `aapp` from system `main.conf` / repo config).

### 🔄 Migration & Compatibility Strategy
- **Compatibility Mode**: `Clean Break`
- **Fallback Inventory**: `None (Clean Break)`

---

## 🔨 3. Implementation Steps & Execution Checklist

### Phase 1: `.git/config` SHA-256 Integrity Check
- [x] Task 1.1: Implement `AAPP::Loop::hash_git_config($repo, $worktree)` using core `Digest::SHA` + `lstat` (raw bytes, no `git` invocation, symlink refusal, `config.worktree` / `[include]` support) and wire pre-turn snapshot + post-turn verification into `_run_item` and `_run_request_turn` when `[isolation].agent_user` is configured.

### Phase 2: Gate A Test Isolation, Settings Snapshot & Prompt Context
- [x] Task 2.1: Update `AAPP::Loop::Item::check_gate_a()` and `lib/AAPP/Loop.pm` to execute `aapp.testCommand` as `<agent_user>` with `isolated_env()` (no signing socket or secrets) when `[isolation].agent_user` is configured.
- [x] Task 2.2: Add `AAPP::Loop::_load_kit_settings()` to snapshot all loop and prompt kit settings once at startup in `main()`, and pass `$kit_cfg` to `_run_item()`, `can_land()`, and `implementer_prompt()`.
- [x] Task 2.3: Render `### Active Repository Settings (read-only)` in `AAPP::Loop::Item::implementer_prompt()` (covering `testCommand`, `commitMode`, `changelogMode`, `aiAttribution`, `subjectMaxLen`, `changelogMaxLen`, `devBranch`, `requireGpgSigning`, plus `fixMaxFiles`/`fixMaxLines` for issues and `maxEmergencyHotfixes` for plans) and update `templates/loop/implementer.md`.

### Phase 3: Verification & Documentation
- [x] Task 3.1: Add unit tests in `t/loop.t` covering: `.git/config` SHA-256 mismatch refusal, symlink refusal, `config.worktree`/`[include]` hashing, Gate A `agent_user` test execution without signing secrets, run-start kit settings snapshot immunity to mid-run changes, and `implementer_prompt()` active settings rendering for plans and issues; run `prove -lr t/`.
- [ ] Task 3.2: Update `README.md`, `ARCHITECTURE.md`, and `.agents/CODEMAP.md` to document `.git/config` SHA-256 verification (and `.githooks/` / TOCTOU limits), Gate A `agent_user` test execution, run-start config snapshotting, and the implementer prompt settings section.

---

## 💥 4. Blast Radius & System Boundaries

### 📂 Target Files (Modifications & Additions)
- [ ] `lib/AAPP/Loop.pm` -> Add `hash_git_config()` SHA-256 check around agent turns; add `_load_kit_settings()` startup snapshot; pass `agent_user` + `isolated_env()` to Gate A test run and `$kit_cfg` to `_run_item()`.
- [ ] `lib/AAPP/Loop/Item.pm` -> Accept `agent_user` and `test_env` in `check_gate_a()`; accept `kit_settings` and render active repository settings in `implementer_prompt()`.
- [ ] `templates/loop/implementer.md` -> Reference the `Active Repository Settings` block in implementer instructions.
- [ ] `t/loop.t` -> Unit tests for `.git/config` SHA-256 check, Gate A `agent_user` test run, run-start config snapshot, and implementer prompt settings.
- [ ] `README.md` -> Document `.git/config` SHA-256 check, `.githooks/` ownership requirement, Gate A test isolation, and startup config snapshot.
- [ ] `ARCHITECTURE.md` -> Update execution lifecycle, signing/test isolation, and `.git/config` verification + residual limits.
- [ ] `.agents/CODEMAP.md` -> Update `AAPP::Loop` and `AAPP::Loop::Item` callable contracts.

### 🛑 Out of Bounds (Do Not Touch)
- [ ] `lib/AAPP/Loop/Runner.pm` -> Existing `build_isolated_cmd` / `run` already supports `agent_user` + `env`.
- [ ] `lib/AAPP/Loop/Vendor.pm`, `lib/AAPP/Loop/Vendor/Antigravity.pm`, `lib/AAPP/Loop/Vendor/Claude.pm` -> Vendor adapters unchanged.
- [ ] `libexec/gpg-sign`, `libexec/passphrase`, `libexec/sign-client` -> Signing helpers unchanged.
- [ ] `scripts/install` -> Installer changes stay in P-5.

---

## ❓ 5. Open Questions (Optional / Gate)
* [x] **Question 1 (HIGH — settle first):** How should `<loop_user>` and `<agent_user>` share the repository so `<loop_user>` never runs `git` against a tampered `.git/config`? — **Decision:** Keep the shared repository; hash the raw `.git/config` file bytes directly in Perl (`Digest::SHA`, refusing symlinks, covering `config.worktree` / `[include]` if present) before each `<agent_user>` turn and verify before `<loop_user>` runs any `git`/`aapp` command, failing closed and stopping the run on mismatch (documenting `.githooks/` ownership and TOCTOU as residual limits).
* [x] **Question 2 (HIGH):** Run `aapp.testCommand` in Gate A as `<agent_user>` with `isolated_env()` (no signing socket or secrets) whenever `[isolation].agent_user` is configured? — **Decision:** Yes — switch Gate A test execution from `<loop_user>` to `<agent_user>` when isolation is configured.
* [x] **Question 3 (MEDIUM):** Snapshot all kit settings used by the loop once at run start and hold that snapshot for the whole run? — **Decision:** Yes — read all kit settings once at startup and hold them for the run.
* [x] **Question 4 (SMALL):** Which kit settings should `implementer_prompt()` surface as informational context? — **Decision:** Surface all active repository settings the implementer needs to run properly (`testCommand`, `commitMode`, `changelogMode`, `aiAttribution`, `subjectMaxLen`, `changelogMaxLen`, `devBranch`, `requireGpgSigning`, plus `fixMaxFiles`/`fixMaxLines` for issues and `maxEmergencyHotfixes` for plans).

---

## 📦 6. Change Log & Refinement History
* **2026-12-30:** Plan frozen and activated into ⚡ In Development via freeze-start.
* **2026-12-30:** Drafted from `agent-planning-kit` P-268 / P-263 review findings for `aapp-loop` runtime isolation hardening.
* **2026-12-30:** Resolved Q1–Q4: raw `.git/config` SHA-256 verification in Perl (`Digest::SHA`), Gate A test execution as `<agent_user>`, run-start kit settings snapshot, and full active settings block in `implementer_prompt()`; tightened Blast Radius (removed `Runner.pm`).
