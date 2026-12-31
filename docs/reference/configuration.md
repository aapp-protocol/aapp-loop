# Configuration Reference (`loop.conf`)

**Docs:** [README](../../README.md) · [Operator Manual](../guides/manual.md) · **Configuration** · [Logging & Monitoring](logging.md) · [Architecture](../../ARCHITECTURE.md)

**On this page:** [Merge Order](#merge-order) · [Sections](#sections) · [Central Config Example](#central-config-example) · [Per-Repo Override Example](#per-repo-override-example) · [Signing Example](#signing-example)

## Merge Order

Settings are read from up to three files. Later files override earlier ones, one key at a time:

1. **Central:** `/etc/aapp/loop.conf`
2. **Per repository:** `/etc/aapp/loop/<repo-id>/loop.conf`
3. **Command line:** the file named with `config <path>`

`<repo-id>` is the repository's directory name plus a short hash; `aapp-loop models` prints it. `/etc/aapp` is the kit's system configuration directory and may differ on your host.

The central and per-repo files must be owned by `root` and not writable by group or others, so that agents cannot change them. A file named with `config <path>` is not checked this way, which is meant for tests and trials; the summary marks it as `explicit`.

A missing central or per-repo file is skipped. The loop refuses to start if it finds no file at all, or if the file named with `config <path>` is missing.

## Sections

The merged configuration must contain `[roles]`, `[limits]`, `[commands]`, `[issues]`, `[vendor.antigravity]`, and `[vendor.claude]`, with every key shown in the [central example](#central-config-example). `[logs]`, `[signing]`, and `[isolation]` are optional.

- **`[roles]`**: which model does each job. Set `implementer` and `reviewer` to `<vendor>:low`, `<vendor>:high`, or `<vendor>:<model-id>`. A `low` reviewer cannot be combined with a `high` implementer.
- **`[limits]`**:
  - `max_rounds` (`1`–`2`): how many times an item can go through implementation and review. If findings remain after the last round, the item ends as `capped`.
  - `max_items` (at least `1`): how many plans and issues one run attempts. `limit <n>` on the command line overrides it.
  - `max_tries` (`1`–`5`): how many attempts each turn gets when the CLI fails or its answer is not valid.
  - `max_request_turns` (at least `1`): how many [amendment request](../guides/manual.md#how-amendment-requests-work) turns an item gets across all its rounds.
  - `retry_wait` (seconds, `0` for none): how long to wait before trying a failed turn again.
  - `min_quota_plan`, `min_quota_issue` (`0`–`100`): the percentage of the 5-hour quota that must remain before a plan or an issue is started.
- **`[commands]`**: the commands an implementer may run, matched by prefix. Both keys can be repeated.
  - `allow` replaces the list from earlier files, so a repository can be stricter than the central file.
  - `allow_extra` adds to that list.
  - Prefixes that would allow `aapp amend approve`, `refuse`, or `decision` are refused in every file.
- **`[issues]`**: `send_notes` controls whether issue notes are included in prompts. With `false`, they stay out of prompts and logs.
- **`[logs]`**: `dir` sets the log root. See [Logging & Monitoring](logging.md) for the default and the files kept there.
- **`[signing]`**: the loop's signing key. Required if the target repository has `commit.gpgsign` on. See the [example](#signing-example).
- **`[isolation]`**: runs agents as a separate OS user. `agent_user` is required in this section; `agent_group` and `max_signs_per_turn` are optional. See [Two-User Isolation](../guides/manual.md#two-user-isolation).
- **`[vendor.antigravity]`, `[vendor.claude]`**: the CLI command, and the model for `low` and `high`. Claude also takes an effort level for each.

## Central Config Example

Path: `/etc/aapp/loop.conf`. This is the same text as `templates/loop/loop.conf.example`. Run `aapp-loop models` to see which `antigravity` model ids you can fill in:

```ini
[roles]
implementer = antigravity:low
reviewer    = claude:high

[limits]
# Max implementer->reviewer rounds per item (1-2). Exceeding leaves findings open (`capped`).
max_rounds        = 2
# Max plans/issues to attempt in a single `aapp-loop` run (>= 1). `limit <n>` overrides this.
max_items         = 5
# Max attempts per individual turn (implementer, reviewer, or request) on CLI/JSON errors (1-5).
max_tries         = 3
# Max batched amendment request turns per item across all rounds (>= 1; uses no round).
max_request_turns = 3
# Seconds to wait before retrying a failed turn (>= 0; 0 disables waiting).
retry_wait        = 60
# Minimum remaining 5-hour quota (%) required to start a plan (0-100).
min_quota_plan    = 30
# Minimum remaining 5-hour quota (%) required to start an issue (0-100).
min_quota_issue   = 15

[commands]
allow = aapp commit
allow = aapp plan commit
allow = aapp plan status
allow = aapp status
allow = aapp help
allow = aapp review fix
allow = aapp review check
allow = aapp amend request
allow = aapp amend status
allow = aapp amend deviation
allow = aapp amend withdraw
allow = aapp group spec
allow = aapp issue log
allow = aapp issue hotfix
allow = git add
allow = git status
allow = git diff
allow = git show
allow = git log
allow = prove

[issues]
send_notes = false

# Optional two-user isolation (requires sudoers rule for `agent_user`).
# [isolation]
# agent_user         = aapp-agent
# agent_group        = aapp-loop
# max_signs_per_turn = 20

[vendor.antigravity]
cmd        = agy
model_low  = <id from: aapp-loop models>
model_high = <id from: aapp-loop models>

[vendor.claude]
cmd         = claude
model_low   = sonnet
effort_low  = medium
model_high  = opus
effort_high = medium
```

## Per-Repo Override Example

Path: `/etc/aapp/loop/<repo-id>/loop.conf`. Include only the keys you want to change. Run `aapp-loop models` in the repository to see its exact path:

```ini
[limits]
max_items = 2

[commands]
# Appends to central [commands].allow without repeating the baseline commands
# (use `allow =` instead to replace the central allow list).
allow_extra = make test
allow_extra = perl -c
```

## Signing Example

Add this to the central or per-repo file. The key must be outside the repository, with mode `0600`:

```ini
[signing]
format         = ssh
key            = /home/aapp-loop/.ssh/id_ed25519
# Only if the key has a passphrase: a command that prints it on its first line.
passphrase_cmd = cat /home/aapp-loop/.signing-passphrase
```

For OpenPGP, use `format = openpgp` and set `key` to the key id.
