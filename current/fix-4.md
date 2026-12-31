# 🩹 Issue Fix #4
* **Target Issue:** #4
* **Plan ID:** #4
* **Changelog:** Fixed: sign-client and SignProxy ignore SIGPIPE and sign-client reads proxy error responses after EPIPE on small-buffer Unix sockets
* **Status:** ⚡ In Development
* **Base:** `e060d46` (develop)
* **Worktree:** .workspace/fix-4 (fix/4)
* **Commits:** `8ffc15a`
<!-- AAPP-PROTOCOL v0.9.0 -->

Temporary mini plan (P-52): deleted by `aapp issue close 4`; the issue row is the record.

## 💥 4. Blast Radius & System Boundaries

### 📂 Target Files (Modifications & Additions)
- [ ] `libexec/sign-client`
- [ ] `lib/AAPP/Loop/SignProxy.pm`

### 🛑 Out of Bounds (Do Not Touch)
