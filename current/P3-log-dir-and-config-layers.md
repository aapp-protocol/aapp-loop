# 🗺️ Plan P-3: Log Dir And Config Layers
* **Created:** 2026-12-29
* **Last Refined:** 2026-12-29
* **Target Issue:** none
* **Plan ID:** P-3
* **Changelog:** Changed: Move runtime logs outside the repo and support 3-tier loop.conf lookup
* **Commit Mode:** microcommits
* **Changelog Mode:** plan
* **Status:** ⚡ In Development
* **Base:** `b8e024c` (develop)
* **Worktree:** .workspace/P3 (plan/P3-log-dir-and-config-layers)
* **Commits:** `eee46dd`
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
After P-1 and P-2 landed, two operational gaps remain:
1. **Log storage:** `events.jsonl` and `turns/*.log` are written inside `.plans/pickup/scratch/loop/`, keeping growing runtime logs inside the repository tree instead of a proper state/log directory.
2. **Configuration lookup:** `loop.conf` currently supports only the central system file (`sys_conf_dir/loop.conf`) or an explicit CLI `config <path>`. Supporting three levels — **central system**, **per-repo general**, and **explicit CLI** — lets teams set safe defaults globally, tune limits/commands per repository, and override temporarily from the command line.

---

## 2. Technical Blueprint

### A. Deterministic Repo Identifier (`AAPP::Loop::Kit`)
- `AAPP::Loop::Kit::repo_id($repo_root)` is the single owner of `<repo-id>` used by both `Config` and `State`.
- Formula: `<sanitized-basename>-<first-8-hex-of-sha256(Cwd::realpath($repo_root))>` using Perl core `Digest::SHA::sha256_hex` (sanitized basename lowercased, non-`[A-Za-z0-9._-]` replaced with `-`, trimmed; fallback `repo` if empty). Two clones with the same folder name never collide, and symlinked paths resolve identically.

### B. External Log Home (`AAPP::Loop::State`)
- Default log root (when `[logs]` `dir` is not set in `loop.conf`):
  - Effective UID 0: `/var/log/aapp-loop`
  - Unprivileged user: `$XDG_STATE_HOME/aapp/loop`, falling back to `$HOME/.local/state/aapp/loop`. Fail closed (error) if neither `XDG_STATE_HOME` nor `HOME` is set.
- Optional `[logs]` section with `dir = <path>` overrides the base log root. `<repo-id>` is **always** appended, so the resolved repository log directory is always `<log-root>/<repo-id>/` (safe when set in central `loop.conf` for multiple repos, and uniform across all tiers).
- `events.jsonl`, `turns/*.log`, and `state/<item-id>.json` all live under `<log-root>/<repo-id>/` (zero loop runtime files inside the repo; agents cannot tamper with logs or their own resume cursor).
- Separating `state/` from `events.jsonl` and `turns/` allows safe external or future rotation/pruning without touching open resume cursors; built-in log rotation/pruning is deferred out of P-3.
- `State::format_summary` reports all loaded config sources (noting explicit CLI config when present).
- **Sibling paths:**
  - `aapp-loop models` moves its proposed `loop.conf` output from `.plans/pickup/scratch/loop/loop.conf` to `<log-root>/<repo-id>/loop.conf`, prints `<repo-id>` and the per-repo config path (`<sys_conf_dir>/loop/<repo-id>/loop.conf`), and uses the 3-tier merged config when available.
  - `AAPP::Loop::Item` issue review findings stay in `.plans/pickup/scratch/review/fix-<num>.md` (read by implementer/reviewer agents).

### C. 3-Tier Config Resolution (`AAPP::Loop::Config`)
- All persistent configs live outside the agents' reach under `AAPP::Loop::Kit::sys_conf_dir()` (e.g. `/etc/aapp/`), root-owned and not writable by group or others (`!(mode & 0022)`):
  1. **Central system config:** `<sys_conf_dir>/loop.conf`
  2. **Per-repo system config:** `<sys_conf_dir>/loop/<repo-id>/loop.conf`
  3. **CLI explicit config:** `config <path>` (skips ownership check for tests/trials and is noted in the summary).
- Merge & validation behavior:
  - Missing central or per-repo files are skipped; fail closed if no layer file exists (or if an explicit CLI path is missing/unreadable).
  - Every **present** file is validated for ownership/mode (central and per-repo), INI syntax, unknown sections/keys, and forbidden `commands.allow` prefixes (`aapp amend approve|refuse|decision`) before merging.
  - Per-repo and CLI files may be partial (overriding only specific sections/keys). Keys merge in order `central` → `per-repo` → `cli`, tracking each key's origin file and the ordered `sources` list (mirroring `AAPP::Config`'s precedence/origin pattern; `AAPP::Config::load()` itself cannot be reused because it enforces `main.conf`'s `aapp.*` allowlist).
  - For repeatable `[commands]` entries:
    - `allow =` in a higher layer **replaces** the lower layer's list so per-repo configs can restrict global defaults.
    - `allow_extra =` in a higher layer **appends** to the lower layer's list so per-repo configs can add repo-specific test/build commands without re-listing central's `aapp`/`git` baseline. Both `allow` and `allow_extra` are validated for non-empty values and forbidden prefixes at every layer.
  - Required sections/keys and cross-key invariants (`roles` vs `vendor.*`, reviewer/implementer tier ordering, `[signing]` completeness, `[logs].dir` non-empty) are validated on the merged config.
  - `Config::load` signature updated cleanly to `load($explicit_path, repo => $repo_root, explicit => 0|1)` (returning `sources` and `origin` on `$cfg`).
  - **Starter template:** Add `templates/loop/loop.conf.example` (valid INI matching the live-trial-proven starter config, with `# passphrase_cmd = ...` commented out so it parses cleanly). `Config::propose()` loads this template when no existing config is present (instead of hardcoding starter defaults in Perl) and preserves `[logs]` when updating an existing config.

### D. Test Isolation, Test Inventory & Docs
- Add `t/lib/AAPP/Loop/TestEnv.pm`: a small host-boundary isolation guard (`AAPP::Loop::TestEnv->new()`) pointing `AAPP_SYS_CONF_DIR`, `XDG_STATE_HOME`, `XDG_DATA_HOME`, and `HOME` into a throwaway `tempdir(CLEANUP => 1)` and restoring `%ENV` on scope exit.
- Update `scripts/live-trial` so `do_setup()` writes `[logs]\ndir = <trial-dir>/logs` into the trial `loop.conf` and `do_run()` reads `<trial-dir>/logs/<repo-id>/events.jsonl` (so `do_clean()` removes all trial logs cleanly).
- **Test inventory:**
  - `t/lib/AAPP/Loop/TestEnv.pm` (new, Task 3.1): host-boundary env isolation guard.
  - `t/loop_config.t` (altered, Task 3.1): add `Kit::repo_id` tests, 3-tier merge/origin tests, partial override tests, `[commands].allow` replacement and `allow_extra` appending, per-layer forbidden-allow rejection, `[logs].dir` validation, and a sync test asserting the `README.md` `ini` example matches `templates/loop/loop.conf.example` verbatim and passes `Config::load`; isolate host env with `TestEnv`.
  - `t/loop.t` (altered, Task 3.1): update `State->new` tests for `<log-root>/<repo-id>/`, `state/<item-id>.json`, `<repo-id>` uniqueness, fail-closed when neither `XDG_STATE_HOME` nor `HOME` is set, and multi-source summary formatting; isolate host env with `TestEnv`.
  - `t/live_trial.t` (altered, Task 3.1): verify `do_setup()` writes `[logs].dir` under `<trial-dir>/logs` and `do_clean()` leaves no logs behind; isolate host env with `TestEnv`.
  - `t/loop_runner.t`, `t/loop_signing.t`, `t/loop_vendor.t` (unchanged, verified by `prove -lr t/`).
- Update `README.md`, `ARCHITECTURE.md`, and `.agents/CODEMAP.md` with `<repo-id>`, the 3 config tiers, `models` output, and the external log layout.

### 🔄 Migration & Compatibility Strategy
- **Compatibility Mode**: `Clean Break`
- **Fallback Inventory**: `None (Clean Break)`

---

## 🔨 3. Implementation Steps & Execution Checklist

### Phase 1: Repo ID & Config Layers
- [x] Task 1.1: Add `repo_id($repo_root)` to `lib/AAPP/Loop/Kit.pm` using core `Digest::SHA`.
- [x] Task 1.2: Add `templates/loop/loop.conf.example` and implement 3-tier config resolution (`central` → `per-repo` → `cli`), `[commands]` `allow`/`allow_extra` merge semantics, per-layer security validation, origin/source tracking, `[logs].dir` validation, and template-backed `propose()` (preserving `[logs]`) in `lib/AAPP/Loop/Config.pm`.

### Phase 2: External Log Home & CLI Wiring
- [x] Task 2.1: Update `lib/AAPP/Loop/State.pm` to resolve `<log-root>/<repo-id>/` (root UID 0, XDG/HOME, or `[logs].dir`), store `events.jsonl`, `turns/*.log`, and `state/<item-id>.json`, fail closed when unprivileged without `XDG_STATE_HOME`/`HOME`, and format multi-source config lines in `format_summary`.
- [x] Task 2.2: Wire 3-tier config loading, external `State` initialization, config-source reporting, and `cmd_models` external output + `<repo-id>` / per-repo config path printing in `lib/AAPP/Loop.pm`.
- [x] Task 2.3: Update `scripts/live-trial` so `do_setup()` configures `[logs] dir = <trial-dir>/logs` and `do_run()` reads `<trial-dir>/logs/<repo-id>/events.jsonl`.

### Phase 3: Verification & Documentation
- [x] Task 3.1: Add `t/lib/AAPP/Loop/TestEnv.pm` and update `t/loop_config.t`, `t/loop.t`, and `t/live_trial.t` per the test inventory; run `prove -lr t/`.
- [x] Task 3.2: Update `README.md`, `ARCHITECTURE.md`, and `.agents/CODEMAP.md` documenting `<repo-id>`, 3-tier config lookup, `models` output, and external log layout.

---

## 💥 4. Blast Radius & System Boundaries

### 📂 Target Files (Modifications & Additions)
- [ ] `lib/AAPP/Loop/Kit.pm` -> Single-owner `repo_id($repo_root)` slug generator.
- [ ] `lib/AAPP/Loop/Config.pm` -> 3-tier config lookup/merge, `allow_extra`, origin tracking, `[logs].dir` validation, and template-backed `propose()`.
- [ ] `templates/loop/loop.conf.example` -> Starter `loop.conf` template used by `aapp-loop models` and kept in sync with `README.md`.
- [ ] `lib/AAPP/Loop/State.pm` -> External default/configured `<log-root>/<repo-id>/` layout (`state/<item-id>.json`) and multi-source summary formatting.
- [ ] `lib/AAPP/Loop.pm` -> Wire 3-tier `Config` and external `State`, report config sources, update `cmd_models` output path and `<repo-id>` hint.
- [ ] `scripts/live-trial` -> Configure `[logs].dir` inside trial dir and read resolved `events.jsonl`.
- [ ] `t/lib/AAPP/Loop/TestEnv.pm` -> Host-boundary test environment isolation guard.
- [ ] `t/loop_config.t` -> Tests for `repo_id`, 3-tier config lookup/merge, `allow`/`allow_extra`, forbidden-allow per layer, `[logs].dir`, and `README.md` vs `templates/loop/loop.conf.example` sync.
- [ ] `t/loop.t` -> Tests for external log dir placement, `state/<item-id>.json`, `<repo-id>` uniqueness, fail-closed env, and summary sources.
- [ ] `t/live_trial.t` -> Tests for `[logs].dir` in generated trial config and isolated env.
- [ ] `README.md` -> Document 3-tier config files, `<repo-id>`, `models` output, and external log directory defaults.
- [ ] `ARCHITECTURE.md` -> Update module map, log layout, and 3-tier config resolution notes.
- [ ] `.agents/CODEMAP.md` -> Update `Kit`, `Config`, and `State` callable contracts and state management notes.

### 🛑 Out of Bounds (Do Not Touch)
- [ ] `lib/AAPP/Loop/Runner.pm` -> Subprocess runner unchanged.
- [ ] `lib/AAPP/Loop/Signing.pm` -> Signing behavior unchanged.
- [ ] `lib/AAPP/Loop/Vendor/` -> Vendor adapters unchanged.
- [ ] `lib/AAPP/Loop/Item.pm` -> Issue findings stay in `.plans/pickup/scratch/review/fix-<num>.md`.

---

## ❓ 5. Open Questions (Optional / Gate)
* [x] **Question 1:** Where should the **per-repo general config** live? — **Decision:** Outside the agents' reach under `<sys_conf_dir>/loop/<repo-id>/loop.conf` (e.g. `/etc/aapp/loop/<repo-id>/loop.conf`), never inside the repository.
* [x] **Question 2:** Should the 3 config layers **override whole-file** (CLI > per-repo > central, whichever exists first) or **merge key-by-key** (central provides defaults, per-repo overrides specific keys, CLI overrides on top)? — **Decision:** Key-by-key merge (`central` → `per-repo` → `cli`) tracking each key's origin file, with `[commands].allow` replaced when set by a higher layer. `AAPP::Config::load()` is `main.conf`-only and cannot be reused directly.
* [x] **Question 3:** Keep the security invariant that **central system config** must be root-owned (unless overridden by `config <path>`), and allow **per-repo config** to be owned by the running user? — **Decision:** Both central and per-repo configs live under `<sys_conf_dir>` and must be root-owned and not group/other writable; only explicit `config <path>` skips the ownership check.
* [x] **Question 4:** Should the tiny resume cursor (`<item-id>.json`) stay in `.plans/pickup/scratch/loop/` (tied to the repo) while `events.jsonl` and `turns/*.log` move to the external log dir, or should all three move to `<log-root>/`? — **Decision:** Option B — move `events.jsonl`, `turns/*.log`, and `state/<item-id>.json` into `<log-root>/<repo-id>/` so agents cannot touch logs or their own resume cursor.

---

## 📦 6. Change Log & Refinement History
* **2026-12-29:** Commit Mode switched to microcommits (config) for 5217bc6.
* **2026-12-29:** Plan frozen and activated into ⚡ In Development via freeze-start.
* **2026-12-29:** Drafted after P-2 landed to give logs a proper home outside the repo and support 3-tier `loop.conf` lookup.
* **2026-12-29:** Resolved Questions 1 & 3: both central and per-repo configs live under `<sys_conf_dir>` (`<sys_conf_dir>/loop.conf` and `<sys_conf_dir>/loop/<repo-id>/loop.conf`), root-owned and out of agents' reach; only explicit `config <path>` skips the ownership check.
* **2026-12-29:** Resolved Questions 2 & 4: key-by-key merge (`central` → `per-repo` → `cli`, `[commands].allow` replaced when set by a higher layer), and all loop runtime files (`events.jsonl`, `turns/*.log`, `state/<item-id>.json`) live under `<log-root>/<repo-id>/`.
* **2026-12-29:** Carried design-review decisions into blueprint: single-owner `AAPP::Loop::Kit::repo_id`, uniform `[logs].dir/<repo-id>/` resolution, deferred log rotation, `cmd_models` external output, 3-tier missing/partial-layer merge rules, `scripts/live-trial` `[logs].dir` setup, `t/lib/AAPP/Loop/TestEnv.pm` host-boundary isolation, and `.agents/CODEMAP.md` / `t/live_trial.t` targets.
* **2026-12-29:** Added `[commands]` `allow_extra =` append semantics, `templates/loop/loop.conf.example` starter template for `aapp-loop models`, and `README.md` sync test in `t/loop_config.t`.

## 🔍 7. Implementation Review
- **F1** 2026-12-29 · Lorand Veres · `lib/AAPP/Loop/Kit.pm` · repo_id() uses 12 hex chars (line 129) and strips dots from basename (line 125), deviating from §2 A (<sanitized-basename>-<first-8-hex-of-sha256> keeping [A-Za-z0-9._-]) without a logged deviation; align Kit.pm, README.md, and t/loop_config.t — done
- **F2** 2026-12-29 · Lorand Veres · `lib/AAPP/Loop/State.pm` · state_path() writes state/item-<id>.json (line 110) instead of state/<item-id>.json as specified in §2 B, Task 2.1, and §5 Q4; align State.pm, t/loop.t, and ARCHITECTURE.md — done
- **F3** 2026-12-29 · Lorand Veres · `t/loop_config.t` · 3-tier merge (central -> per-repo -> cli), partial overrides, cross-layer commands.allow replacement, cross-layer allow_extra appending, per-layer forbidden-allow rejection, and multi-file origin tracking are untested (lines 241-252 only load one file); test multi-layer merging directly without weakening production root-ownership checks — done
- **F4** 2026-12-29 · Lorand Veres · `README.md` · Logs & Tracing (lines 146, 150), events.jsonl sample log_path (lines 198, 200), and Troubleshooting (line 217) still document .plans/pickup/scratch/loop/ and item-<id>.json instead of <log-root>/<repo-id>/ and state/<item-id>.json — planned

## 🧩 8. Review Fixes
- [x] F1: repo_id() now keeps [A-Za-z0-9._-] and uses the first 8 hex chars of SHA-256; aligned README.md and t/loop_config.t (including My.Repo test).
- [x] F2: state_path() now writes state/<item-id>.json; aligned State.pm, t/loop.t, ARCHITECTURE.md, and README.md.
- [x] F3: Split _load_layers() from load() without weakening production root-ownership checks; added direct 3-tier merge, partial override, allow replacement, allow_extra append, per-layer forbidden-allow rejection, and multi-file origin tests in t/loop_config.t.
- [ ] F4: Updated README.md Logs & Tracing, events.jsonl sample log_path, and Troubleshooting to <log-root>/<repo-id>/ and state/<item-id>.json.

