# 🗺️ Code Map & Interface Registry

> **Rule for All Agents:** Before creating a new file, function, utility, or wrapper class, you MUST scan this map. If a module exists that covers the use case, you must extend or import it. Do NOT reinvent existing abstractions or add redundant wrappers.
>
> **The Callable Contract Standard:** For each component, record the callable contract so an agent can call, import, or test it without reading the source. Document the pattern fitting your system architecture:
> - **General Programming (Libraries / APIs / Services):** Record exported functions/classes, argument/return types, thrown errors, and state/database/network side effects.
> - **System & CLI Architecture (CLIs / Scripts / Daemons):** Record invocation forms (args, stdin), outputs (stdout, stderr), exit codes, environment variables read, and files/buffers touched.

---

## 🏗️ 1. Core Modules & Owners
* **`aapp-loop`**: Executable entry point; resolves `$BASE_DIR` via `dirname(realpath($0))`, sets UTF-8, prepends `lib/` to `@INC`, calls `AAPP::Loop::main`.
* **`AAPP::Loop` (`lib/AAPP/Loop.pm`)**: `parse_args(@argv)`, `main(\@argv, base_dir => $dir)`, `cmd_models($opts, $kit_base)`, `hash_git_config($repo, $worktree)`, `_load_kit_settings()`. Orchestrates pre-flight (run-start kit settings snapshot), lock, queue loop, rounds/tries, `.git/config` SHA-256 verification around isolated agent turns, Ctrl-C handling, and summary printing. `_run_exit_code($stop_code, $any_bad, $early_reason)` decides the run's exit code: `0`, `1` (refusal, tampering or bad item), `75` (held back by low quota or a pause), `130` (SIGINT), `143` (SIGTERM).
* **`AAPP::Loop::OS` (`lib/AAPP/Loop/OS.pm`)**: Package global `$OS`, `detect($uname_s)`, `find_tool($name, $os, %opt)`, `sudoers_path($os)`, `doas_conf_path($os)`, `env_bin($os)`, `kill_bin($os)`, `resolve_escalator($os, %opt)`, `build_user_swap_cmd($cmd, $env, $user, %opt)`, `build_user_kill_cmd($sig, $pid, $user, %opt)`, `group_add_cmd($group, $os, %opt)`, `user_add_cmd($user, $group, $os, %opt)`, `group_add_member_cmd($group, $user, $os, %opt)`. Core-Perl-only OS abstraction (zero `AAPP::*` dependencies).
* **`AAPP::Loop::Kit` (`lib/AAPP/Loop/Kit.pm`)**: `find_kit($explicit)` (prefers P-263 system kit over home kit), `is_kit($dir)`, `load_kit($explicit)`, `find_in_path($name)`, `sys_conf_dir()`, `repo_id($repo_root)`. Only module that locates the kit and computes deterministic `<repo-id>` slugs.
* **`AAPP::Loop::Config` (`lib/AAPP/Loop/Config.pm`)**: `default_path()`, `repo_config_path($repo)`, `template_path()`, `load($path, repo => $r, explicit => 0|1)`, `is_forbidden_allow($prefix)`, `propose($cfg, \%available)`. Fail-closed 3-tier INI parser, merger (`allow` / `allow_extra`), origin tracker, and template-backed proposer for `loop.conf`.
* **`AAPP::Loop::Runner` (`lib/AAPP/Loop/Runner.pm`)**: `build_isolated_cmd($cmd, $env, $user)`, `start(%opt)`, `wait($handle, %opt)`, `stop($handle, grace => $s)`, `run(%opt)`. Forks/execs directly (no shell) in its own session/process group; delegates `sudo`/`doas` env-allowlisted isolation and signal-escalation kill fallback to `AAPP::Loop::OS`.
* **`AAPP::Loop::Signing` (`lib/AAPP/Loop/Signing.pm`)**: `prepare(repo => $r, config => \%c, libexec => $d)`, `test_signature(repo => $r, env => \%env)`, `isolated_env()`, `proxy_env(format => $f, socket_path => $s, libexec => $d)`. Configures `GIT_CONFIG_COUNT`, proxy signing env, and secret-var stripping.
* **`AAPP::Loop::SignProxy` (`lib/AAPP/Loop/SignProxy.pm`)**: `default_max_signs($open_tasks, $is_issue)`, `start(...)`, `socket_path()`, `stop()`. Forked core `IO::Socket::UNIX` per-turn signing server for isolated implementer turns.
* **`AAPP::Loop::Vendor` (`lib/AAPP/Loop/Vendor.pm`)**: `get($name)`, `names()`, `is_account_error($text)`. Dispatches to vendor adapters:
  * **`AAPP::Loop::Vendor::Antigravity` (`lib/AAPP/Loop/Vendor/Antigravity.pm`)**: `build_cmd`, `build_settings`, `parse_event`, `parse_result`, `parse_models`, `parse_quota`, `auth_status`.
  * **`AAPP::Loop::Vendor::Claude` (`lib/AAPP/Loop/Vendor/Claude.pm`)**: `build_cmd`, `parse_event`, `parse_result`, `auth_status`.
* **`AAPP::Loop::State` (`lib/AAPP/Loop/State.pm`)**: `default_log_root()` (`/var/log/aapp/loop` for UID 0, else XDG/HOME), `new(root => $r, log_dir => $d)`, `event($type, %fields)`, `save_item`, `load_item`, `remove_item`, `save_turn_output`, `record_summary`, `format_summary`. Runtime files live under `<log-root>/<repo-id>/` (`events.jsonl`, `turns/`, `state/`).
* **`AAPP::Loop::Item` (`lib/AAPP/Loop/Item.pm`)**: `load_template`, `aapp_cmd`, `plan_status_json`, `amend_status_json`, `normalize_status`, `issue_findings_path`, `write_issue_findings`, `clean_closed_issue_findings`, `validate_verdict`, `validate_request_answers`, `plan_tasks`, `check_gate_a` (accepts optional `agent_user` + `test_env` for isolated test runs), `gate_b_decision`, `can_land`, `implementer_prompt` (accepts `kit_settings` to render active read-only repository settings), `reviewer_prompt`, `parse_agents_ready`, `parse_needs_person`.
* **Helpers (`libexec/gpg-sign`, `libexec/passphrase`, `libexec/sign-client`)**: Non-interactive GPG signing wrapper, `SSH_ASKPASS` / passphrase reader executing `AAPP_LOOP_PASSPHRASE_CMD` without a shell, and thin `git` signing client (SSH `<file>.sig` and OpenPGP `--status-fd` + `SIG_CREATED`) talking to `AAPP_LOOP_SIGN_SOCK`.
* **Installer (`scripts/install`)**: Bare-token idempotent local host installer (`[install] [prefix <dir>] [sysconf <dir>] [logroot <dir>] [sudoers <path>] [loop_user <name>] [agent_user <name>] [agent_group <name>] [allow-dev-kit] [dry-run]`) and safe uninstaller (`uninstall [prefix <dir>] [sudoers <path>] [dry-run]`); reads `AAPP_SYSTEM_PREFIX` and `AAPP_SYS_CONF_DIR`, uses `AAPP::Loop::OS` and `AAPP::Loop::Kit`.

---

## 🛑 2. Shared Utilities (Look Here First)
Check the kit's modules and Perl core modules (`JSON::PP`, `IO::Select`, `POSIX`, `Time::HiRes`, `File::Temp`, `File::Path`, `File::Spec`, `Cwd`) before adding any utility.

---

## 🚦 3. Interface Contracts & Architectural Invariants
* **Error Handling:** Fail closed, bare `eval` blocks; see `.agents/PROJECT.MD` §4.
* **State Management:** The state of a plan or an issue is the target repository's `.plans`, read through the kit. The loop's own runtime files live outside the repository under `<log-root>/<repo-id>/`.
* **Boundary Invariants:** The kit's code is loaded, never copied or changed. The kit's verbs run as `aapp` subprocesses.
