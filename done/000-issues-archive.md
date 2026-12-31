# 🏛️ Master Issue Archive Ledger

Append-only historical ledger of verified and resolved issues.

| # | Sev | Type | Date Opened | Location | Symptom / Problem | Date Resolved | Target Commit / Release | Plan / Resolution Summary |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| #1 | `Low` | `CORE` | 2026-12-31 | `README.md` | README.md lacks a per-repo loop.conf example showing how to override central settings and use [commands].allow_extra (only briefly mentioned in a bullet); add a per-project config example after the central example. | 2026-12-31 | `56d1a63` | README.md adds a per-repo loop.conf example documenting [commands].allow_extra and partial overrides |
| #2 | `Low` | `CORE` | 2026-12-31 | `scripts/install`, `t/installer.t` | scripts/install emits Perl 'Name "AAPP::Loop::OS::OS" used only once' warning on line 205; replace with AAPP::Loop::OS::detect() and assert clean stderr in t/installer.t. | 2026-12-31 | `ecec875` | scripts/install calls AAPP::Loop::OS::detect() to eliminate the Perl used-only-once warning |
| #3 | `Medium` | `CORE` | 2026-12-31 | `scripts/install` | scripts/install prints nothing when loop_user/agent_user are already in group 'aapp', causing t/installer.t subtest 8 to fail on hosts with an existing install; report already-in-group membership. | 2026-12-31 | `a0ee16b` | scripts/install reports existing aapp group membership so dry-run and t/installer.t pass on already-installed hosts |
| #5 | `High` | `CORE` | 2026-12-31 | `lib/AAPP/Loop/Runner.pm`, `t/loop_runner.t` | Runner::wait() and stop() compute exit_code as $status >> 8 even when a child is killed by a signal ($status & 127), returning 0 on SIGPIPE/SIGKILL/SIGTERM; return 128 + sig on signal death and test it. | 2026-12-31 | `e060d46` | Runner::wait() and stop() return 128 + signal instead of 0 when a child is terminated by a signal |
