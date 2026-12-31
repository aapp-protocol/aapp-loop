# 🏛️ Master Issue Archive Ledger

Append-only historical ledger of verified and resolved issues.

| # | Sev | Type | Date Opened | Location | Symptom / Problem | Date Resolved | Target Commit / Release | Plan / Resolution Summary |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| #1 | `Low` | `CORE` | 2026-12-31 | `README.md` | README.md lacks a per-repo loop.conf example showing how to override central settings and use [commands].allow_extra (only briefly mentioned in a bullet); add a per-project config example after the central example. | 2026-12-31 | `56d1a63` | README.md adds a per-repo loop.conf example documenting [commands].allow_extra and partial overrides |
| #2 | `Low` | `CORE` | 2026-12-31 | `scripts/install`, `t/installer.t` | scripts/install emits Perl 'Name "AAPP::Loop::OS::OS" used only once' warning on line 205; replace with AAPP::Loop::OS::detect() and assert clean stderr in t/installer.t. | 2026-12-31 | `ecec875` | scripts/install calls AAPP::Loop::OS::detect() to eliminate the Perl used-only-once warning |
