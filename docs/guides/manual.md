# aapp-loop Operator Manual

> Headless implementation loop for AAPP — host setup, CLI usage, amendment requests, signing, two-user isolation, and troubleshooting.

**Docs:** [README](../../README.md) · **Operator Manual** · [Configuration](../reference/configuration.md) · [Logging & Monitoring](../reference/logging.md) · [Architecture](../../ARCHITECTURE.md)

**On this page:** [Implementation Review Only](#implementation-review-only) · [Installation](#installation) · [Commands](#commands) · [Live Trial Helper](#live-trial-helper) · [Configuration](#configuration) · [Amendment Requests](#how-amendment-requests-work) · [Signing Key](#signing-key) · [Two-User Isolation](#two-user-isolation) · [Logs and Tracing](#logs-and-tracing) · [Outcomes](#outcomes) · [Troubleshooting](#troubleshooting) · [Tests](#tests)

Part of the AAPP tooling; it needs the kit (`aapp`) and core Perl 5.26+.

## Implementation Review Only

`aapp-loop` reviews finished code, never the design behind it:

1. **Before the loop:** people settle the design and review it in the plan's RFC (`aapp review draft`), then freeze the plan.
2. **Implementation:** the loop starts the `🔷 Frozen` plan, and the implementer agent writes and commits the code.
3. **Code review:** once the plan is `🏁 Implemented` and its tests pass, the reviewer agent checks the code. If it finds problems, they go back to the implementer for another round, up to `max_rounds` (default `2`, allowed `1`–`2`).

A queued issue has no design step or plan status: it is reviewed once its fix is committed and the tests pass.

## Installation

Install the AAPP kit on the system first (`sudo aapp install`). Then, as an ordinary user, download the `aapp-loop` release, check it, and unpack it:

> **Placeholder URL:** Replace `https://example.invalid/...` below once the first release is published.

```sh
curl -fsSLO https://example.invalid/aapp-loop-<version>.tar.gz
curl -fsSLO https://example.invalid/aapp-loop-<version>.tar.gz.sha256
sha256sum -c aapp-loop-<version>.tar.gz.sha256
tar -xzf aapp-loop-<version>.tar.gz
cd aapp-loop-<version>
```

Preview what the installer will do, then install:

```text
scripts/install dry-run
sudo scripts/install
```

All options are plain words, without dashes. `install` is the default:

```text
scripts/install [install] [prefix <dir>] [sysconf <dir>] [logroot <dir>] [sudoers <path>] [loop_user <name>] [agent_user <name>] [agent_group <name>] [allow-dev-kit] [dry-run]
scripts/install uninstall [prefix <dir>] [sudoers <path>] [dry-run]
```

### What the Installer Creates

| Path | Default | Details |
| :--- | :--- | :--- |
| Program files | `/usr/local/share/aapp-loop` | Owned by `root:root` (`0755`/`0644`). `prefix <dir>` or `AAPP_SYSTEM_PREFIX` changes `/usr/local`. |
| Command | `/usr/local/bin/aapp-loop` | Symlink to the program files. |
| Configuration | `/etc/aapp/loop.conf` | Written only if it does not exist, with `[logs].dir` set to the log directory. `sysconf <dir>` or `AAPP_SYS_CONF_DIR` changes `/etc/aapp`. |
| Per-repo configuration | `/etc/aapp/loop/` | Created empty. |
| Logs | `/var/log/aapp/loop` | Mode `0700`, owned by the loop user. `logroot <dir>` changes it. |

### Accounts

The installer creates one group and two users, and adds both users to the group:

- `aapp-loop` (group), changed with `agent_group <name>`.
- `aapp-loop` (user), which runs the loop, changed with `loop_user <name>`.
- `aapp-agent` (user), which runs the vendor CLIs, changed with `agent_user <name>`.

It uses `groupadd`, `useradd`, and `usermod` on Linux, and `/usr/sbin/pw` on FreeBSD. If the host has an `aapp` group, both users join it too, so that they can write to the kit log at `/var/log/aapp/kit.log`.

### `sudo` and `doas`

The loop user needs permission to run commands as the agent user:

- **With `sudo`** (Linux, macOS, or FreeBSD with `sudo`): the installer writes the `<sudoers>` file (`0440`) with `Defaults:<loop_user> !use_pty` and `NOPASSWD: /usr/bin/env, /bin/kill`. It checks the file with `visudo -cf` before putting it in place.
- **With `doas`** (FreeBSD or OpenBSD): the installer prints the `permit nopass` rules for you to add to `/usr/local/etc/doas.conf` or `/etc/doas.conf`. It does not change those files.

### System Kit Check

The installer refuses to run if the kit is missing from `<prefix>/share/aapp-kit`. For trials only, `allow-dev-kit` accepts a `develop` or home copy of the kit. Without a system kit, guarded kit settings are still read from `.git/config`.

### Uninstalling

`sudo scripts/install uninstall` removes the program files, the command, and the sudoers file. The command is removed only if it links into `<prefix>/share/aapp-loop`. Users, configuration, and logs are kept.

## Commands

```text
aapp-loop plans  [ <id> ]...  [ limit <n> ] [ rereview ] [ config <path> ] [ kit <path> ]
aapp-loop issues [ <num> ]... [ limit <n> ] [ rereview ] [ config <path> ] [ kit <path> ]
aapp-loop all                 [ limit <n> ] [ rereview ] [ config <path> ] [ kit <path> ]
aapp-loop models              [ config <path> ] [ kit <path> ]
```

- `plans`: runs the plans you name, in that order. With no names, it runs the plans queue and skips plans that are already `In Development` or `Implemented`.
- `issues`: runs the issues you name. With no names, it runs the work queue, plan blockers first.
- `all`: runs issues, then plans.
- `models`: lists the available models and shows whether each configured role is `ok` or `MISSING`. It also writes a proposed `loop.conf` to `<log-root>/<repo-id>/loop.conf` and prints the `sudo install` commands for the central and per-repo paths. It never writes system files itself.
- `rereview`: reviews again, even if this commit already passed. Normally, a commit that passed is not reviewed twice. Earlier findings (the plan's `§7`), `events.jsonl`, and the turn logs are kept.

### Exit Codes

| Exit code | Meaning |
| :--- | :--- |
| `0` | No item ended badly, and nothing was held back by low quota or a pause. Items beyond `max_items` or `limit <n>` can still be `not started`. |
| `1` | The run was refused, `.git/config` was tampered with, or an item ended `capped`, `blocked`, `failed`, or `interrupted`. |
| `75` | Low quota or a paused repository held the run back, and no item ended badly. Run it again later. |
| `130` | Stopped with Ctrl-C (`SIGINT`). |
| `143` | Stopped with `SIGTERM`. |

## Live Trial Helper

`scripts/live-trial` lets you try the loop with real vendor CLIs in a throwaway repository. It creates the repository with SSH-signed commits, runs the loop in it, and cleans up afterwards:

```text
scripts/live-trial setup [ dir <path> ] [ scenario plan|issue|both|amend ] [ impl <vendor>:<model> ] [ rev <vendor>:<model> ]
scripts/live-trial run   [ dir <path> ] [ mode plans|issues|all ] [ rereview ]
scripts/live-trial clean [ dir <path> ]
```

- `dir` defaults to `aapp-loop-trial` in the system's temporary directory.
- `scenario` defaults to `both`: one queued issue and one frozen, queued plan.
- `scenario amend` creates a plan that needs `fmt.pl` but does not list it in its Target Files, so the implementer has to request it with `aapp amend request`.
- `clean` only removes a directory that contains the `.aapp-loop-trial` marker file.

## Configuration

Settings come from up to three `loop.conf` files: a central one, one for the repository, and one named on the command line with `config <path>`. The [Configuration Reference](../reference/configuration.md) explains how they combine, describes every section, and gives full examples.

## How Amendment Requests Work

Sometimes an implementer needs a file that is not in the plan's `Target Files`. It has to ask first:

1. The implementer runs `aapp amend request <id> file <path> "<reason>"` and ends its turn.
2. The loop starts a **request turn**: the reviewer agent reads the plan, the diff, and all pending requests, and decides them together.
3. The loop records each decision under the reviewer's identity, with `aapp amend approve <id> R<n>` or `aapp amend refuse <id> R<n> "<reason>"`.
4. The implementer continues.

A request to change a group plan's text (a `heading` request) is never decided by an agent. The item stops as `blocked` until a person decides.

**Limits:**

- `max_request_turns` limits the request turns for one item, across all its rounds. The default is `3`, the minimum is `1`, and there is no maximum. Past the limit, the item stops as `failed` with `max_request_turns (<n>) reached`.
- A request turn does not use up a review round (`max_rounds`).
- Each request turn gets up to `max_tries` attempts if the CLI fails or its answer is not valid.

## Signing Key

If the target repository signs its commits (`commit.gpgsign`), the loop needs its own key in the `[signing]` section:

- **SSH:** `format = ssh`, with `key` set to a private key outside the repository, readable only by its owner (mode `0600`).
- **OpenPGP:** `format = openpgp`, with `key` set to the key id.
- **Passphrase (optional):** `passphrase_cmd` is a command that prints the passphrase on its first line. It runs without a shell. If the key needs a passphrase and no command is set, signing fails at once instead of waiting for input.

See the [signing example](../reference/configuration.md#signing-example). Without [two-user isolation](#two-user-isolation), agents run as the same OS user as the loop and can read whatever that user can read, including the key.

## Two-User Isolation

By default, agents run as the same OS user as the loop. With `[isolation]`, they run as a separate user that cannot read the signing key, `passphrase_cmd`, or the resume state. This needs no containers or extra packages.

### Setting It Up

1. **Use two unprivileged users.** `aapp-loop` runs the loop. `aapp-agent` runs the vendor CLIs, and its home directory holds only the `agy` and `claude` logins. The [installer](#accounts) creates both.
2. **Share the repository.** Give both users access to the repository and its worktrees through a common group, such as `aapp-loop`: set `core.sharedRepository = group`, use setgid directories, and use a umask of `0002` or `0007`.
3. **Allow the switch between users.** `aapp-loop` must be able to run `/usr/bin/env` and `/bin/kill` as `aapp-agent`, with `Defaults:aapp-loop !use_pty` and without `sudo -E`. The [installer](#sudo-and-doas) writes this rule, or prints it for `doas`.
4. **Check what the agent user can read.** It must be able to read `aapp-kit/lib` and run `agy` and `claude`.
5. **Protect the hooks.** Keep `.githooks/` owned by the loop user or `root` (`0755`/`0644`), and never writable by the agent user.
6. **Add `[isolation]` to `/etc/aapp/loop.conf`:**
   - `agent_user` is required. `root` and any other UID 0 account are refused.
   - `agent_group` is optional: the group that shares the socket and settings directories.
   - `max_signs_per_turn` is optional: how many signatures one turn may request. The default is `20` for issues, and `max(20, open_tasks * 3 + 4)` for plans.
7. **Run the loop as its own user,** from the target repository:

   ```text
   sudo -u aapp-loop -H aapp-loop plans
   ```

### What the Loop Does

- **Signs on the agent's behalf.** The implementer never sees the key. It sends what needs signing to the loop through a temporary socket (`AAPP_LOOP_SIGN_SOCK`, `libexec/sign-client`), at most `64 KiB` at a time. In its environment, Git is set to `user.signingkey = aapp-loop-sign-proxy` and `safe.directory = *`. Reviewer and request turns get no socket; the loop itself signs the `.plans` commits for their findings and decisions.
- **Runs the tests as the agent user.** `aapp.testCommand` runs without the socket or any signing secrets, so tests written by an agent never run with the loop user's rights.
- **Checks `.git/config` around every agent turn.** The loop compares SHA-256 hashes from before and after the turn, including files pulled in by `[include]` and `[includeIf]`, and `config.worktree` when enabled. Symlinks are refused. If anything changed, it logs `config_tamper` and stops with exit code `1` before running `git` or `aapp` again.
- **Fixes the kit settings at startup.** This applies with or without isolation. Settings such as `aapp.testCommand`, `planWorktrees`, `governance`, `integrate`, `issueAutoClose`, and the commit, changelog, and fix limits are read once and used for the whole run. The implementer's prompt lists the active ones.

**Known limit:** if an agent leaves a process running in the background, that process could change `.git/config` just after the check.

## Logs and Tracing

Turn logs, the event log, and resume state are kept outside the repository, under `<log-root>/<repo-id>/`. [Logging & Monitoring](../reference/logging.md) explains each file and how to watch an unattended run.

## Outcomes

The summary at the end of a run gives each item one outcome, usually with a reason:

| Outcome | Meaning | What to do |
| :--- | :--- | :--- |
| `done` | Reviewed, and landed or closed by the loop. | Nothing. |
| `implemented` | The plan passed review but has not landed. | Run `aapp done <id>`. |
| `ready-to-close` | The issue fix passed review but is not closed. | Run `aapp issue close <num>`. |
| `capped` | The reviewer still had findings after the last round. | Fix the findings, then run the loop on that item again. |
| `blocked` | A person is needed: the agent asked for one, a hotfix blocks the plan, or a `heading` request is waiting. | Read the reason and decide. |
| `failed` | The tries ran out, the loop's own checks failed in the last round, or `max_request_turns` was exceeded. | Read the reason and the turn log. |
| `interrupted` | Stopped by a signal, an account problem (signed out, out of quota), or a changed `.git/config`. | Fix the cause, then run the loop on that item again. |
| `skipped` | The item could not be started, for example because it is blocked or already in progress, or an earlier issue was left open. | Read the reason. |
| `not started` | The run stopped or reached a limit before this item. | Read the reason, then run the loop again later. |

The loop lands or closes an item itself only if the reviewer left no design notes and the repository allows it:

- `aapp.governance` is `autonomous`, or `strict` with a `governanceHandler`.
- For issues, `issueAutoClose` is on.
- For plans in their own worktree, `integrate` is not `manual`.

The loop never removes worktrees itself.

### When a Run Stops Early

- **Everything stops** after two `failed` items in a row, or when an item is `interrupted`. Items it had not reached are missing from the summary.
- **No new items start** once `max_items` (or `limit <n>`) is reached, the remaining quota is below `min_quota_plan` or `min_quota_issue`, the weekly quota is used up, or the repository is paused. Quota and pauses make the run exit with `75`, unless an item ended badly or the run was stopped; reaching the item limit does not change the exit code.
- **The remaining issues are skipped** when an issue ends as anything but `done` or `skipped`. With `all`, plans still run.
- **The remaining plans are not started** when `aapp.planWorktrees` is off and a plan ends as anything but `done` or `skipped`.

## Troubleshooting

- **`agy` was denied a command:** without a person to ask, `agy` ends the attempt when it meets a command that is not in `[commands].allow`. The loop tells the implementer what was denied and tries again, up to `max_tries`. If the command is safe, add its exact prefix with `allow` or `allow_extra`. The command is named on stderr and in the turn log.
- **`max_request_turns` is reached as soon as an item resumes:** old counters were kept from an earlier run. Delete `<log-root>/<repo-id>/state/<item-id>.json`.
- **You need to stop a run:** press Ctrl-C. The loop stops the running agent (`TERM`, then `KILL`), saves its progress, and exits with `130`. `SIGTERM` does the same but exits with `143`.
- **The run exits with `75`:** low quota or a paused repository held it back. The reason is in the summary, or on `stderr` if the repository was already paused at the start. Wait for the quota to reset or run `aapp pause resume`, then run the loop again.

## Tests

```text
prove -lr t/
```
