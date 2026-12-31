# 🗺️ Plan P-9: List Models Per Vendor
* **Created:** 2026-12-31
* **Last Refined:** 2026-12-31
* **Target Issue:** #7
* **Plan ID:** P-9
* **Changelog:** Fixed: aapp-loop models works without a loop.conf, lists Claude models as well as agy ones, and names the CLI or config problem
* **Commit Mode:** microcommits
* **Changelog Mode:** plan
* **Status:** 🟣 Under Review
* **Base:** none
* **Commits:** none
<!-- AAPP-PROTOCOL:START v0.9.0 -->
<!-- AAPP-PROTOCOL:END -->

---

## 1. Context & Architectural Goal
`aapp-loop models` is the first command a new user runs, and without a `loop.conf` it always fails with `agy models returned an empty model list`. `cmd_models()` reads `$cfg->{isolation}{agent_user}` while `$cfg` is undefined; Perl turns it into an empty hash, the `agy` default is skipped, and the loop executes a command with no name (exit `127`).

The command also falls short when it works:
- Only the `agy` list is printed. The Claude names are fixed in `cmd_models()` and appear only as comments in the proposed `loop.conf`; `fable` is missing.
- A failing `agy` ends the command before anything about Claude is shown, and its exit code is hidden.
- An existing but invalid `loop.conf` is ignored without a word.
- A Claude role is always reported `ok`, whatever its model.

This plan makes `models` report on each vendor separately and truthfully. It also makes the documents say that `agy` and `claude` are the only vendors supported so far, which no document states today.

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
  - implementer (antigravity:gemini-4-neon-low): ok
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
5. **Role status:** `ok` when the model is in the vendor's list; `MISSING` for an `antigravity` model that is not in it; `not checked` for a Claude model given by another name, and for any role whose vendor could not be queried.
6. **Proposed file:** written only when the `agy` list was read, as today.
7. **Exit code:** `0` when both vendors answered, otherwise `1`. A run needs both CLIs installed and signed in, whichever vendor the roles use.

### `propose()` in `lib/AAPP/Loop/Config.pm`
The Claude names arrive as a list like the `agy` ones, so the comments read `# available: opus`.

### Documentation
- `README.md`: the prerequisites state that `agy` (Antigravity) and `claude` (Claude Code) are the only vendors supported so far, and that both must be installed and signed in. The quick start matches the new behaviour.
- `docs/guides/manual.md`: the same statement under Installation; the `models` entry describes the per-vendor output and the three role states; a troubleshooting entry covers a vendor that cannot be queried.
- `docs/reference/configuration.md`: `[roles]` and `[vendor.*]` name the two accepted vendors, and say that any other name is refused. Claude's short names are listed, and that a full model name also works.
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
- [ ] Task 1.5: Run the new tests and confirm that they fail for the expected reason.

### Phase 2: Implementation
- [ ] Task 2.1: Add `model_names()` to the Claude adapter.
- [ ] Task 2.2: Rework `cmd_models()` as described in §2.
- [ ] Task 2.3: Take the Claude names as a list in `propose()`.

### Phase 3: Documentation & Verification
- [ ] Task 3.1: Update `README.md`, `docs/guides/manual.md` and `docs/reference/configuration.md`.
- [ ] Task 3.2: Update `ARCHITECTURE.md` and `.agents/CODEMAP.md`.
- [ ] Task 3.3: Run `prove -lr t/` and confirm that all tests pass.
- [ ] Task 3.4: Follow the README quick start for real up to the proposed file: run `./aapp-loop models` without a `loop.conf` against the installed `agy` and `claude`.
- [ ] Task 3.5: Check the relative links and anchors in the changed documents.
- [ ] Task 3.6: Log every finding outside the Target Files with `aapp issue log`.

---

## 💥 4. Blast Radius & System Boundaries

### 📂 Target Files (Modifications & Additions)
- [ ] `lib/AAPP/Loop.pm` -> `cmd_models()`.
- [ ] `lib/AAPP/Loop/Vendor/Claude.pm` -> `model_names()`.
- [ ] `lib/AAPP/Loop/Config.pm` -> Claude names as a list in `propose()`.
- [ ] `t/loop.t` -> Subtest for `cmd_models()`; `propose()` call.
- [ ] `t/loop_vendor.t` -> Test for `model_names()`.
- [ ] `t/loop_config.t` -> `propose()` calls.
- [ ] `README.md` -> Supported vendors, quick start.
- [ ] `docs/guides/manual.md` -> Supported vendors, `models`, troubleshooting.
- [ ] `docs/reference/configuration.md` -> Accepted vendors and Claude names.
- [ ] `ARCHITECTURE.md` -> Implemented adapters.
- [ ] `.agents/CODEMAP.md` -> Claude adapter entry.

### 🛑 Out of Bounds (Do Not Touch)
- [ ] `templates/loop/loop.conf.example` -> The settings do not change.
- [ ] `lib/AAPP/Loop/Vendor/Antigravity.pm` -> Its parser is correct.
- [ ] `scripts/` -> No change to the installer or the live-trial helper.

**Not part of this plan:** new vendors, and letting a run start with only one of the two CLIs.

---

## ❓ 5. Open Questions (Optional / Gate)
* [ ] **Question 1:** Without a `loop.conf`, the proposed file fills in the first `agy` model as `model_low` and the last as `model_high`. With the current list that gives `gemini-4-neon-high` for low and `claude-sonnet-5-5-high` for high, chosen only by their position. Should the proposal keep the `<id from: aapp-loop models>` placeholders instead, so that a person chooses (as the documents already say, and as `.agents/PROJECT.MD` §3 asks: no default model in the code), or keep the automatic choice?

---

## 📦 6. Change Log & Refinement History
* **2026-12-31:** Drafted from `#7`. Agreed with the developer: list Claude as well as `agy`, and state in the documents that only these two vendors are implemented so far.
