# 🗺️ Plan P-9: List Models Per Vendor
* **Created:** 2026-12-31
* **Last Refined:** 2026-12-31
* **Target Issue:** #7
* **Plan ID:** P-9
* **Changelog:** Fixed: aapp-loop models works without a loop.conf, lists Claude as well as agy models, names CLI and config problems, and loop.conf ships with default models
* **Commit Mode:** microcommits
* **Changelog Mode:** plan
* **Status:** ⚡ In Development
* **Base:** `2872d63` (develop)
* **Worktree:** .workspace/P9 (plan/P9-list-models-per-vendor)
* **Commits:** none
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
`aapp-loop models` is the first command a new user runs, and without a `loop.conf` it always fails with `agy models returned an empty model list`. `cmd_models()` reads `$cfg->{isolation}{agent_user}` while `$cfg` is undefined; Perl turns it into an empty hash, the `agy` default is skipped, and the loop executes a command with no name (exit `127`).

The command also falls short when it works:
- Only the `agy` list is printed. The Claude names are fixed in `cmd_models()` and appear only as comments in the proposed `loop.conf`; `fable` is missing.
- A failing `agy` ends the command before anything about Claude is shown, and its exit code is hidden.
- An existing but invalid `loop.conf` is ignored without a word.
- A Claude role is always reported `ok`, whatever its model.
- `loop.conf` does not work as shipped: Claude has default models, but the `agy` ones are placeholders. The proposed file fills them by position in the `agy` list, which can put a `high` model in `model_low`.

This plan makes `models` report on each vendor separately and truthfully, and ships working default models for both vendors, so that a new installation runs without editing `loop.conf`. It also makes the documents say that `agy` and `claude` are the only vendors supported so far, which no document states today.

**Constraint:** the `claude` CLI (checked with 2.1.358) has no command that lists models. It accepts short names for the latest models, or a full model name.

---

## 2. Technical Blueprint

### Output
```text
antigravity (agy): 23 models
  - gemini-4-neon-high
  - ...
claude (claude): signed in
  - fable
  - opus
  - sonnet
  - haiku
  (or any full model name; claude has no command to list them)
Configured roles:
  - implementer (antigravity:gemini-helium-medium): ok
  - reviewer (claude:opus): ok
```

### Vendor modules
1. `AAPP::Loop::Vendor::Claude->model_names()` returns the short names `fable`, `opus`, `sonnet`, `haiku`. It is their only owner; the hash in `cmd_models()` goes. These are names the CLI resolves itself, not model ids, so the rule in `.agents/PROJECT.MD` §3 holds.
2. `AAPP::Loop::Vendor::Antigravity->parse_models()` stays as it is.

### `cmd_models()` in `lib/AAPP/Loop.pm`
1. **No `loop.conf`:** the isolation setting is read only from a loaded config. The commands default to `agy` and `claude`.
2. **Invalid `loop.conf`:** when a central, per-repo or `config <path>` file is named or present but does not load, the command prints the load error and exits `1`. Only a complete absence of files counts as "no config".
3. **Each vendor on its own:** `agy models` and `claude auth status` both run, as the agent user when isolation is on. A problem with one is printed to `stderr` and does not stop the other.
4. **Clear errors:** a non-zero exit names the command and its exit code; `127` reads as "not found or cannot be run". "Empty model list" is kept for a list that really is empty.
5. **Role status:** `ok` when the model is in the vendor's list; `MISSING` for an `antigravity` model that is not in it; `not checked` for a Claude model given by another name, and for any role whose vendor could not be queried. Without a `loop.conf`, the lines describe the proposed file, under the heading `Proposed roles:`.
6. **Proposed file:** written only when the `agy` list was read, as today.
7. **Exit code:** `0` when both vendors answered, otherwise `1`. A run needs both CLIs installed and signed in, whichever vendor the roles use.

### Default models
1. `templates/loop/loop.conf.example` is the only owner of the defaults. The code holds no model id, as `.agents/PROJECT.MD` §3 asks. `[vendor.antigravity]` gets `model_low = gemini-helium-medium` and `model_high = gemini-4-neon-medium`; `[vendor.claude]` keeps `sonnet` and `opus`. The roles stay `antigravity:low` and `claude:high`.
2. The installer already copies this file to `/etc/aapp/loop.conf`, so a new installation gets the defaults without a change to `scripts/install`.
3. `scripts/live-trial` takes its `[vendor.*]` sections from the same file, and its roles default to `claude:low` (implementer) and `antigravity:low` (reviewer). Its own copy of the sections and its placeholders go. `impl` and `rev` still override the roles.
4. A comment above each vendor's models in the template says how to find other names: `aapp-loop models` or `agy models` for `[vendor.antigravity]`; for `[vendor.claude]`, the short names or a full model name (`claude --help`, option `--model`), because `claude` has no command that lists them.
5. If a default model is no longer offered, nothing is substituted: `models` reports `MISSING`, and a run refuses to start and names the model, as today.

### `propose()` in `lib/AAPP/Loop/Config.pm`
1. The Claude names arrive as a list like the `agy` ones, so the comments read `# available: opus`.
2. Without a `loop.conf`, the proposal keeps the defaults of the template and no longer picks models by their position. A default that `agy` does not offer gets a `# MISSING:` comment, as in a proposal made from an existing file.

### Documentation
- `README.md`: the prerequisites state that `agy` (Antigravity) and `claude` (Claude Code) are the only vendors supported so far, and that both must be installed and signed in. The quick start becomes: install, check with `aapp-loop models`, run. Editing `loop.conf` is described as optional, for choosing other models.
- `docs/guides/manual.md`: the same statement under Installation; the `models` entry describes the per-vendor output and the three role states; a troubleshooting entry covers a vendor that cannot be queried.
- `docs/reference/configuration.md`: `[roles]` and `[vendor.*]` name the two accepted vendors, and say that any other name is refused. It lists Claude's short names, says that a full model name also works, and names the default models. The full example stays identical to the template. A short table says how to find the models of each vendor:

  | Vendor | How to find its models |
  | :--- | :--- |
  | both | `aapp-loop models` |
  | `antigravity` | `agy models` |
  | `claude` | no command lists them; use `fable`, `opus`, `sonnet`, `haiku`, or a full model name (`claude --help`, option `--model`) |
- `ARCHITECTURE.md`: the Agents line says that these two adapters are the only ones implemented.
- `.agents/CODEMAP.md`: `model_names` on the Claude adapter.

### 🔄 Migration & Compatibility Strategy
- **Compatibility Mode**: `Clean Break` (Default)
- **Fallback Inventory**: `None (Clean Break)`

---

## 🔨 3. Implementation Steps & Execution Checklist

### Phase 1: Failing Tests First
- [ ] Task 1.1: In `t/loop.t`, add a subtest that runs `cmd_models()` in a throwaway repository with fake `agy` and `claude` commands: without a `loop.conf`; with a valid one; with an invalid one; with `agy` missing; with `agy` failing; with `claude` signed out. Check output, `stderr`, exit code and the proposed file.
- [ ] Task 1.2: In the same subtest, check the role states `ok`, `MISSING` and `not checked`.
- [ ] Task 1.3: In `t/loop_vendor.t`, check `model_names()`.
- [ ] Task 1.4: In `t/loop.t` and `t/loop_config.t`, pass the Claude names to `propose()` as a list, and check the comment lines.
- [ ] Task 1.5: In `t/loop_config.t`, check that the template loads with no placeholder left, that a proposal without a `loop.conf` keeps its models, and that a default missing from the `agy` list is marked `# MISSING:`.
- [ ] Task 1.6: In `t/live_trial.t`, check the role defaults, that the generated configuration has the template's vendor sections, and that `impl` and `rev` still override the roles.
- [ ] Task 1.7: Run the new tests and confirm that they fail for the expected reason.

### Phase 2: Implementation
- [ ] Task 2.1: Add `model_names()` to the Claude adapter.
- [ ] Task 2.2: Rework `cmd_models()` as described in §2.
- [ ] Task 2.3: Put the default models in `templates/loop/loop.conf.example`.
- [ ] Task 2.4: Change `propose()` as described in §2.
- [ ] Task 2.5: Make `scripts/live-trial` use the template's vendor sections and working role defaults.

### Phase 3: Documentation & Verification
- [ ] Task 3.1: Update `README.md`, `docs/guides/manual.md` and `docs/reference/configuration.md`.
- [ ] Task 3.2: Update `ARCHITECTURE.md` and `.agents/CODEMAP.md`.
- [ ] Task 3.3: Run `prove -lr t/` and confirm that all tests pass.
- [ ] Task 3.4: Follow the README quick start for real up to the proposed file: run `./aapp-loop models` without a `loop.conf` against the installed `agy` and `claude`. Both roles must show `ok`.
- [ ] Task 3.5: Run `scripts/live-trial setup` in a temporary directory, check with `aapp-loop models` that its configuration loads and both roles show `ok`, then remove it with `clean`.
- [ ] Task 3.6: Check the relative links and anchors in the changed documents.
- [ ] Task 3.7: Log every finding outside the Target Files with `aapp issue log`.

---

## 💥 4. Blast Radius & System Boundaries

### 📂 Target Files (Modifications & Additions)
- [ ] `lib/AAPP/Loop.pm` -> `cmd_models()`.
- [ ] `lib/AAPP/Loop/Vendor/Claude.pm` -> `model_names()`.
- [ ] `lib/AAPP/Loop/Config.pm` -> Claude names as a list and template defaults in `propose()`.
- [ ] `templates/loop/loop.conf.example` -> Default `agy` models, comments on finding other models.
- [ ] `scripts/live-trial` -> Vendor sections from the template, role defaults.
- [ ] `t/loop.t` -> Subtest for `cmd_models()`; `propose()` call.
- [ ] `t/loop_vendor.t` -> Test for `model_names()`.
- [ ] `t/loop_config.t` -> `propose()` calls, template defaults.
- [ ] `t/live_trial.t` -> Defaults of the live-trial configuration.
- [ ] `README.md` -> Supported vendors, quick start.
- [ ] `docs/guides/manual.md` -> Supported vendors, `models`, troubleshooting.
- [ ] `docs/reference/configuration.md` -> Accepted vendors, Claude names, default models, how to find models.
- [ ] `ARCHITECTURE.md` -> Implemented adapters.
- [ ] `.agents/CODEMAP.md` -> Claude adapter entry.

### 🛑 Out of Bounds (Do Not Touch)
- [ ] `lib/AAPP/Loop/Vendor/Antigravity.pm` -> Its parser is correct.
- [ ] `scripts/install` -> It already copies the template.

**Not part of this plan:** new vendors, and letting a run start with only one of the two CLIs.

---

## ❓ 5. Open Questions (Optional / Gate)
* [x] **Question 1:** Should `loop.conf` leave the `agy` models as placeholders for a person to fill in, or come with defaults? — **Decision:** Defaults. Both vendors are supported, so the project should run out of the box, as Claude's settings already do.

---

## 📦 6. Change Log & Refinement History
* **2026-12-31:** Plan frozen and activated into ⚡ In Development via freeze-start.
* **2026-12-31:** Drafted from `#7`. Agreed with the developer: list Claude as well as `agy`, and state in the documents that only these two vendors are implemented so far.
* **2026-12-31:** Answered Question 1: ship working default models for both vendors, owned by the template and shared with the live trial. Added the template and `scripts/live-trial` to the Target Files.
* **2026-12-31:** The developer chose the default `agy` models: `gemini-helium-medium` (`low`) and `gemini-4-neon-medium` (`high`).
* **2026-12-31:** Added how to find each vendor's models to the template comments and the configuration reference.
