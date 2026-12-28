# 🏛️ System Architecture Overview

> **Rule for All Agents:** Read this document at the start of every session to align with the core design patterns, structural choices, and technology rules of this project. Do NOT introduce frameworks, libraries, or global state patterns that violate this blueprint.

---

## 🚀 1. Executive Summary & Philosophy
* **Primary Purpose:** `aapp-loop` works through frozen AAPP plans and queued issues unattended. An implementer agent does the work, a second agent reviews the implementation, in a bounded number of rounds.
* **Core Pillars:**
  * **Implementation Review Only:** A design is reviewed before the freeze, in the plan's RFC, never here.
  * **Results, Not Reports:** The loop's own test run, the commit and a valid verdict decide, never an agent's word.
  * **Bounded and Safe to Stop:** Rounds, tries and items are limited; an interrupted item keeps its worktree and can be taken up again.
  * **Core Perl First:** Perl core modules, and the kit's code loaded, never copied.
* **State:** No code yet; the first design is in `.plans/current/`.

---

## ⚙️ 2. Technology Stack & Runtime
* **Core Language Runtime:** Perl 5.26 or later.
* **The kit:** loaded at run time, from the `aapp` on `PATH` or from `kit <path>`; its verbs run as `aapp` subprocesses.
* **Agents:** the vendor CLIs `agy` and `claude`, installed and signed in by a person.
* **Dependencies:** Perl core modules, and Git. The rule for others is in `.agents/PROJECT.MD` §3.

---

## 📂 3. Global Structural Mapping
```text
├── README.md          # What the tool is and how to run it
├── .plans/             # Isolated planning worktree (mounted on orphan branch)
│   ├── current/       # Active RFC blueprints
│   ├── done/          # Completed blueprints & master ledger (000-archive-ledger.md)
│   ├── pickup.md      # Fast agent scratchpad for active context
│   ├── ISSUES.md      # Canonical defect audit trail & triage ledger
│   └── issues_road_map.md # Work queue: plan blockers and issues queued for work
├── .agents/            # Agent behavioral contracts & codemap worktree
│   ├── AGENTS.md      # Agent behavioral contracts & protocol rules
│   ├── CODEMAP.md     # Module ownership and interface registry
│   ├── PROJECT.MD     # Project rules: style, dependencies, errors, testing
│   ├── claude/        # Canonical Claude Code configuration (settings.json)
│   └── skills/        # Universal AAPP skills (aapp-*/SKILL.md)
├── .claude/            # Gitignored Claude Code bridge (symlinked to .agents/)
├── .githooks/          # Blast radius enforcement worktree
│   ├── pre-commit     # Master runner (project-owned)
│   └── aapp-pre-commit # Managed blast radius engine
├── CHANGELOG.md       # Public release notes & keep-a-changelog ledger
└── ARCHITECTURE.md    # High-level architecture and invariants
```
The code follows the standard Perl module layout: the executable at the top, `lib/`, `t/`, and the prompts in `templates/`.

---

## 🚦 4. Invariant Architectural Rules
1. **Zero Reinvention:** Always check `CODEMAP.md` before creating helper functions.
2. **The Kit Decides:** The loop uses the kit's own verbs and gates. It never changes the target repository's `aapp.*` settings or its `.agents/`.
3. **No Agent Judges Its Own Work:** An implementer never reviews its own work and never approves its own amendment request.
4. **Fail Closed:** What is missing, unclear or unfinished is never counted as passed.
5. **Nothing Left Running:** Stopping the loop ends the agent it started and the commands of that agent.
6. **Documentation Synchronization:** Every implementation introducing new files, interfaces, or architectural contracts must update `ARCHITECTURE.md` and `.agents/CODEMAP.md`.
