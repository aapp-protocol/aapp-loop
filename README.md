# aapp-loop

> **Headless implementation loop for AAPP.** One agent implements your frozen plans and queued issues, and a second, independent agent reviews the code. If the review finds problems, the work goes back for another round: 2 rounds by default, set with [`max_rounds`](docs/reference/configuration.md#sections).

**Docs:** [Operator Manual](docs/guides/manual.md) · [Configuration](docs/reference/configuration.md) · [Logging & Monitoring](docs/reference/logging.md) · [Architecture](ARCHITECTURE.md)

## Prerequisites

- The AAPP kit (`aapp`), installed on the system (`sudo aapp install`)
- Core Perl 5.26+ and Git
- Vendor CLIs (`agy`, `claude`) installed and signed in

## Quick Start

1. Install `aapp-loop` (see full host setup, accounts, and `sudo`/`doas` rules in the [Operator Manual](docs/guides/manual.md#installation)):

   ```text
   scripts/install dry-run
   sudo scripts/install
   ```

2. In the target repository, list the available models. This also writes a proposed `loop.conf` and prints the commands that install it:

   ```text
   aapp-loop models
   ```

3. Open the proposed file, fill in the `antigravity` model ids, and install it with one of the printed `sudo install` commands. See the [Configuration Reference](docs/reference/configuration.md).

4. Run the queued issues or the frozen plans:

   ```text
   aapp-loop issues
   aapp-loop plans
   ```

## Commands

```text
aapp-loop plans  [ <id> ]...  [ limit <n> ] [ rereview ] [ config <path> ] [ kit <path> ]
aapp-loop issues [ <num> ]... [ limit <n> ] [ rereview ] [ config <path> ] [ kit <path> ]
aapp-loop all                 [ limit <n> ] [ rereview ] [ config <path> ] [ kit <path> ]
aapp-loop models              [ config <path> ] [ kit <path> ]
```

| Exit code | Meaning |
| :--- | :--- |
| `0` | No item ended badly, and nothing was held back by low quota or a pause. Items beyond `max_items` or `limit <n>` can still be `not started`. |
| `1` | The run was refused, `.git/config` was tampered with, or an item ended `capped`, `blocked`, `failed`, or `interrupted`. |
| `75` | Low quota or a paused repository held the run back, and no item ended badly. Run it again later. |
| `130` | Stopped with Ctrl-C (`SIGINT`). |
| `143` | Stopped with `SIGTERM`. |

## Documentation

- **[Operator Manual](docs/guides/manual.md)** — installation, commands, `live-trial`, amendment requests, signing, two-user isolation, and troubleshooting.
- **[Configuration Reference](docs/reference/configuration.md)** — `loop.conf` layers, sections, template example, and per-repo overrides.
- **[Logging & Monitoring](docs/reference/logging.md)** — per-turn logs, resume state, `events.jsonl` schema and samples, and headless alerting.
- **[Architecture](ARCHITECTURE.md)** — internals, invariants, and flow diagrams.

## Tests

```text
prove -lr t/
```
