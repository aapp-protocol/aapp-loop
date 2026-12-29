# 🗺️ Code Map & Interface Registry

> **Rule for All Agents:** Before creating a new file, function, utility, or wrapper class, you MUST scan this map. If a module exists that covers the use case, you must extend or import it. Do NOT reinvent existing abstractions or add redundant wrappers.
>
> **The Callable Contract Standard:** For each component, record the callable contract so an agent can call, import, or test it without reading the source. Document the pattern fitting your system architecture:
> - **General Programming (Libraries / APIs / Services):** Record exported functions/classes, argument/return types, thrown errors, and state/database/network side effects.
> - **System & CLI Architecture (CLIs / Scripts / Daemons):** Record invocation forms (args, stdin), outputs (stdout, stderr), exit codes, environment variables read, and files/buffers touched.

---

## 🏗️ 1. Core Modules & Owners
* **`aapp-loop`**: Executable entry point; sets UTF-8, prepends `lib/` to `@INC`, calls `AAPP::Loop::main`.
* **`AAPP::Loop` (`lib/AAPP/Loop.pm`)**: `parse_args(@argv)`, `main(\@argv, base_dir => $dir)`, `cmd_models($opts, $kit_base)`. Orchestrates pre-flight, lock, queue loop, rounds/tries, Ctrl-C handling, and summary printing.
* **`AAPP::Loop::Kit` (`lib/AAPP/Loop/Kit.pm`)**: `find_kit($explicit)`, `is_kit($dir)`, `load_kit($explicit)`, `find_in_path($name)`, `sys_conf_dir()`, `repo_id($repo_root)`. Only module that locates the kit and computes deterministic `<repo-id>` slugs.
* **`AAPP::Loop::Config` (`lib/AAPP/Loop/Config.pm`)**: `default_path()`, `repo_config_path($repo)`, `template_path()`, `load($path, repo => $r, explicit => 0|1)`, `is_forbidden_allow($prefix)`, `propose($cfg, \%available)`. Fail-closed 3-tier INI parser, merger (`allow` / `allow_extra`), origin tracker, and template-backed proposer for `loop.conf`.
* **`AAPP::Loop::Runner` (`lib/AAPP/Loop/Runner.pm`)**: `start(%opt)`, `wait($handle, %opt)`, `stop($handle, grace => $s)`, `run(%opt)`. Forks/execs directly (no shell) in its own session/process group; TERM then KILL cleanup.
* **`AAPP::Loop::Signing` (`lib/AAPP/Loop/Signing.pm`)**: `prepare(repo => $r, config => \%c, libexec => $d)`, `test_signature(repo => $r, env => \%env)`. Configures `GIT_CONFIG_COUNT` and runs non-destructive `git commit-tree -S`.
* **`AAPP::Loop::Vendor` (`lib/AAPP/Loop/Vendor.pm`)**: `get($name)`, `names()`, `is_account_error($text)`. Dispatches to vendor adapters:
  * **`AAPP::Loop::Vendor::Antigravity` (`lib/AAPP/Loop/Vendor/Antigravity.pm`)**: `build_cmd`, `build_settings`, `parse_event`, `parse_result`, `parse_models`, `parse_quota`, `auth_status`.
  * **`AAPP::Loop::Vendor::Claude` (`lib/AAPP/Loop/Vendor/Claude.pm`)**: `build_cmd`, `parse_event`, `parse_result`, `auth_status`.
* **`AAPP::Loop::State` (`lib/AAPP/Loop/State.pm`)**: `default_log_root()`, `new(root => $r, log_dir => $d)`, `event($type, %fields)`, `save_item`, `load_item`, `remove_item`, `save_turn_output`, `record_summary`, `format_summary`. Runtime files live under `<log-root>/<repo-id>/` (`events.jsonl`, `turns/`, `state/`).
* **`AAPP::Loop::Item` (`lib/AAPP/Loop/Item.pm`)**: `load_template`, `aapp_cmd`, `plan_status_json`, `amend_status_json`, `normalize_status`, `issue_findings_path`, `write_issue_findings`, `clean_closed_issue_findings`, `validate_verdict`, `validate_request_answers`, `plan_tasks`, `check_gate_a`, `gate_b_decision`, `can_land`, `implementer_prompt`, `reviewer_prompt`, `parse_agents_ready`, `parse_needs_person`.
* **Helpers (`libexec/gpg-sign`, `libexec/passphrase`)**: Non-interactive GPG signing wrapper and `SSH_ASKPASS` / passphrase reader executing `AAPP_LOOP_PASSPHRASE_CMD` without a shell.

---

## 🛑 2. Shared Utilities (Look Here First)
Check the kit's modules and Perl core modules (`JSON::PP`, `IO::Select`, `POSIX`, `Time::HiRes`, `File::Temp`, `File::Path`, `File::Spec`, `Cwd`) before adding any utility.

---

## 🚦 3. Interface Contracts & Architectural Invariants
* **Error Handling:** Fail closed, bare `eval` blocks; see `.agents/PROJECT.MD` §4.
* **State Management:** The state of a plan or an issue is the target repository's `.plans`, read through the kit. The loop's own runtime files live outside the repository under `<log-root>/<repo-id>/`.
* **Boundary Invariants:** The kit's code is loaded, never copied or changed. The kit's verbs run as `aapp` subprocesses.
