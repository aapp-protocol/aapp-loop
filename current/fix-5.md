# 🩹 Issue Fix #5
* **Target Issue:** #5
* **Plan ID:** #5
* **Changelog:** Fixed: Runner::wait() and stop() return 128 + signal instead of 0 when a child is terminated by a signal
* **Status:** ⚡ In Development
* **Base:** `a0ee16b` (develop)
* **Worktree:** .workspace/fix-5 (fix/5)
* **Commits:** `e060d46`
<!-- AAPP-PROTOCOL v0.9.0 -->

Temporary mini plan (P-52): deleted by `aapp issue close 5`; the issue row is the record.

## 💥 4. Blast Radius & System Boundaries

### 📂 Target Files (Modifications & Additions)
- [ ] `lib/AAPP/Loop/Runner.pm`
- [ ] `t/loop_runner.t`

### 🛑 Out of Bounds (Do Not Touch)
