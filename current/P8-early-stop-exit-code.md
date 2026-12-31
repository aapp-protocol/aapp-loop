# 🗺️ Plan P-8: Early Stop Exit Code
* **Created:** 2026-12-31
* **Last Refined:** 2026-12-31
* **Target Issue:** #6
* **Plan ID:** P-8
* **Changelog:** Fixed: A run stopped early by low quota or a pause exits 75 instead of 0, and run_end records the reason
* **Commit Mode:** microcommits
* **Changelog Mode:** plan
* **Status:** 🏁 Implemented
* **Base:** `e9c41c5` (develop)
* **Worktree:** .workspace/P8 (plan/P8-early-stop-exit-code)
* **Commits:** `a3dc117`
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
When low quota or a pause stops the queue, the items left over are recorded as `not started`, but `main()` works out its exit code only from items that ran. A run that did no work can therefore exit `0`, and a cron job or script cannot tell it from a successful run.

This plan gives "stopped early, try again later" its own exit code, `75` (the conventional `EX_TEMPFAIL`, a temporary failure). Callers can then retry on `75` and alert on `1`.

Not every `not started` item is a problem. The symptom of `#6` also names the item limit, but `max_items` and `limit <n>` are limits the user asked for, so reaching one stays `0`.

---

## 2. Technical Blueprint

### Exit codes

| Situation | Now | After |
| :--- | :--- | :--- |
| Quota below `min_quota_plan` / `min_quota_issue`, or weekly quota used up, before an item starts | `0` | `75` |
| Repository paused while the queue is running | `0` | `75` |
| Repository already paused when `aapp-loop` starts | `1` | `75` |
| `max_items` or `limit <n>` reached | `0` | `0` |
| Plans held back because `aapp.planWorktrees` is off and an earlier plan was not archived | set by the earlier plan's outcome | unchanged |
| An item ended `capped`, `blocked`, `failed` or `interrupted` | `1` | unchanged |
| `.git/config` tampering, `SIGINT`, `SIGTERM` | `1`, `130`, `143` | unchanged |

**Precedence, highest first:** the stop code (signal or tampering), then `1` for a bad item, then `75`, then `0`. Items that finished before the early stop do not turn `75` into `0`.

### `lib/AAPP/Loop.pm`
1. A named constant holds `75`.
2. One helper, `_run_exit_code( $stop_code, $any_bad, $early_reason )`, applies the precedence. `main()` calls it once and uses the result for both the `run_end` event and its return value, which are computed separately today.
3. The queue loop keeps an early-stop reason. The quota branch and the pause branch set it; the item limit and the `planWorktrees` rule do not.
4. `run_end` carries `reason` whenever the run stopped early, also when the exit code is `1` or a signal code. Without an early stop the key is absent.
5. The pause check at startup returns `75` through the same constant. It still prints its refusal on `stderr`. No events are written, because the run has not started yet. Every other startup refusal stays `1`.
6. The first item held back by quota gets an `item_skip` event with its reason, like the items after it. Today it appears only in the summary.
7. The `Returns` header of `main()` lists every exit code: `0`, `1`, `75`, `130`, `143`.

### Documentation
- `README.md` and `docs/guides/manual.md`: add `75` to the exit-code tables and correct the `0` and `1` rows (a paused repository is no longer a `1` refusal). In the manual, also update "When a Run Stops Early", and replace the troubleshooting entry about a run that exits `0` but did nothing.
- `docs/reference/logging.md`: `run_end` no longer needs the "nothing ran" workaround; describe `75` and `reason`.
- `ARCHITECTURE.md`: add the early stops and exit code `75` to "Limits & Stop Rules".
- `.agents/CODEMAP.md`: add the exit codes to the `AAPP::Loop` entry.

### 🔄 Migration & Compatibility Strategy
- **Compatibility Mode**: `Clean Break` (Default)
- **Fallback Inventory**: `None (Clean Break)`
- **Effect on callers**: a script that treats any non-zero code as a failure will now report low quota and pauses. That is the purpose of the fix; the changelog entry states it.

---

## 🔨 3. Implementation Steps & Execution Checklist

### Phase 1: Failing Tests First
- [x] Task 1.1: In `t/loop.t`, add a subtest for `_run_exit_code` covering each result and the precedence between them.
- [x] Task 1.2: In `t/loop.t`, add a subtest that runs `main()` in a throwaway repository with pre-flight, queue, quota, pause and `_run_item` stubbed, and checks the return value against the exit code in `run_end`. Cases: quota stop before the first item; quota stop after a finished item; pause during the run; item limit reached (`0`); a failed item followed by a quota stop (`1`, with `reason`).
- [x] Task 1.3: In the same subtest, check that every item held back by quota, the first included, has an `item_skip` event with a reason.
- [x] Task 1.4: In `t/loop.t`, check that `main()` in an already paused repository returns `75` with its message on `stderr`, and that another startup refusal still returns `1`.
- [x] Task 1.5: Run the new tests and confirm that they fail for the expected reason.

### Phase 2: Implementation
- [x] Task 2.1: Add the constant and `_run_exit_code` to `lib/AAPP/Loop.pm`, and use the helper for `run_end` and the return value.
- [x] Task 2.2: Set the early-stop reason in the quota and pause branches, and add it to `run_end`.
- [x] Task 2.3: Return `75` from the pause check at startup.
- [x] Task 2.4: Record `item_skip` for the first item held back by quota.
- [x] Task 2.5: Update the `Returns` header of `main()`.

### Phase 3: Documentation & Verification
- [x] Task 3.1: Update `README.md`, `docs/guides/manual.md` and `docs/reference/logging.md`.
- [x] Task 3.2: Update `ARCHITECTURE.md` and `.agents/CODEMAP.md`.
- [x] Task 3.3: Run `prove -lr t/` and confirm that all tests pass.
- [x] Task 3.4: Check the relative links and anchors in the changed documents.
- [x] Task 3.5: Log every finding outside the Target Files with `aapp issue log`.

---

## 💥 4. Blast Radius & System Boundaries

### 📂 Target Files (Modifications & Additions)
- [ ] `lib/AAPP/Loop.pm` -> Exit-code helper, early-stop reason, pause check at startup, `run_end` reason, missing `item_skip`.
- [ ] `t/loop.t` -> New subtests for the helper and for the queue loop.
- [ ] `README.md` -> Exit-code table.
- [ ] `docs/guides/manual.md` -> Exit-code table, early stops, troubleshooting.
- [ ] `docs/reference/logging.md` -> `run_end` description.
- [ ] `ARCHITECTURE.md` -> Limits and stop rules.
- [ ] `.agents/CODEMAP.md` -> Exit codes of `AAPP::Loop`.

### 🛑 Out of Bounds (Do Not Touch)
- [ ] `lib/AAPP/Loop/` -> The change stays in the queue loop; config, state, runner and vendor modules are unaffected.
- [ ] `templates/` -> No new setting and no prompt change.
- [ ] `scripts/` -> No change to the installer or the live-trial helper.

**Not part of this plan:** a run in which every item is `skipped` still exits `0`, as documented.

---

## ❓ 5. Open Questions (Optional / Gate)
* [x] **Question 1:** If the repository is already paused when `aapp-loop` starts, the run is refused with exit code `1`. Should that stay `1`, like every other refusal, or become `75`, so that a pause always gives the same code whenever it happens? — **Decision:** `75`. The outcome is the same whenever the pause happens.

---

## 📦 6. Change Log & Refinement History
* **2026-12-31:** Plan frozen and activated into ⚡ In Development via freeze-start.
* **2026-12-31:** Drafted from `#6`. Decided with the developer: `75` for quota and pause during a run, `0` for the item limit.
* **2026-12-31:** Answered Question 1: a repository already paused at startup also exits `75`. Updated §2, the tasks and the Target Files text.
* **2026-12-31:** Implemented all tasks. The new tests failed on the old code and pass now; `prove -lr t/` passed (9 files, 78 tests) and all relative links verified. No findings outside the Target Files.
