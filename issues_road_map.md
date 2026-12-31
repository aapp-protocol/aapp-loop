# 🗺️ Issue Work Queue

> **Role:** The issues that may be worked on, and nothing else. Every issue is recorded in `ISSUES.md` and listed by `aapp issue list`; this file holds only the two kinds of work an agent may take.
>
> **Written by verbs only.** `aapp issue hotfix` adds a line to 🧱 Plan Blockers; `aapp issue queue <num> [urgent | low]` (a person's decision) adds one to a level of 📋 Queued, Normal by default, and `aapp issue queue <num> remove` takes it off. Inside a level the oldest comes first, so a waiting issue rises. `aapp issue close` and `aapp done` remove the line of an issue they close.
>
> **Rule for Agents:** `aapp issue fix` opens only an issue listed here. Read it with `aapp issue list queue`. Never queue an issue yourself: queueing is the person's call.

---

## 🧱 Plan Blockers

## 📋 Queued
### 🔺 Urgent
### Normal
- [ ] #2 -> scripts/install emits Perl 'Name "AAPP::Loop::OS::OS" used only once' warning on line 205; replace with AAPP::Loop::OS::detect() and assert clean stderr in t/installer.t. (queued 2026-12-31)
- [ ] #3 -> scripts/install prints nothing when loop_user/agent_user are already in group 'aapp', causing t/installer.t subtest 8 to fail on hosts with an existing install; report already-in-group membership. (queued 2026-12-31)
### Low
