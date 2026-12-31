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
- [ ] #4 -> On FreeBSD (8 KiB Unix socket sendspace), sign-client dies from SIGPIPE when SignProxy rejects an oversized (>64 KiB) frame and closes early; ignore SIGPIPE and read the proxy error response on EPIPE (or check payload size). (queued 2026-12-31)
- [ ] #5 -> Runner::wait() and stop() compute exit_code as $status >> 8 even when a child is killed by a signal ($status & 127), returning 0 on SIGPIPE/SIGKILL/SIGTERM; return 128 + sig on signal death and test it. (queued 2026-12-31)
### Low
