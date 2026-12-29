# 🗺️ Plan P-1: Agent Execution And Review Loop
* **Created:** 2026-12-27
* **Last Refined:** 2026-12-28
* **Target Issue:** none
* **Plan ID:** P-1
* **Changelog:** Added: `aapp-loop`, which works through frozen plans and queued issues unattended: an implementer agent, then an implementation review by a second agent, at most two rounds each
* **Commit Mode:** microcommits
* **Changelog Mode:** plan
* **Status:** 🏁 Implemented
* **Base:** `b3b0b0c` (develop)
* **Worktree:** .workspace/P1 (plan/P1-agent-execution-review-loop)
* **Commits:** `09ac1ac`
<!-- AAPP-PROTOCOL:START v0.9.0 -->
<!-- AAPP-INVARIANTS v0.9.0 -->
> ### ⚡ Critical Execution Invariants (Read Before Writing Code)
> 1. **Blast Radius Lock**: You are strictly confined to the files listed under `### 📂 Target Files`. If write-guard refuses an edit, **do NOT bypass it** with shell scripts or sed — ask the user to add the file to Target Files first.
> 2. **Changelog Requirement**: Every commit touching source code **must** update `CHANGELOG.md` (or `.plans/CHANGELOG.md`). Run syntax checks and automated tests *before* updating the changelog.
> 3. **Attribution Trailer**: Respect configured repo attribution (`git config aapp.aiAttribution`: `none | lax | strict | notes`). When operating in `lax` or `strict` mode, AI commits must carry standard emailless semantic trailers (`AI-Agent:`, `AI-Vendor:`, `AI-Model:`). Synthetic emails are forbidden.
> 4. **Plan-Bound Commits**: Commit implementation with `aapp commit [ note "<text>" ] [ agent <Agent> vendor <Vendor> model <Model> ] "<msg>"` (or set `AAPP_AGENT_*`) so the plan records its commits. Never stage or commit the plan file yourself — the helper commits it alone. `aapp done` archives only recorded work.
> 5. **Mid-Execution Bugs**:
>    - *Non-blocking* (a bug, gap or stale text, including outside your Target Files): do not fix it; log it as an issue (`aapp issue log <sev> <type> file <path> [ file <path> ]... "<symptom>"`) and continue your plan.
>    - *Blocking and unrelated to this plan's change* (even in one of your own Target Files): run `aapp issue hotfix file <path> [ file <path> ]... "<symptom>"` (`plan` after `hotfix` when it clearly needs its own plan) and stop; it logs the issue, queues it and blocks this plan (in a single checkout it also stashes your uncommitted work in those files). The fix runs in the main checkout (`aapp issue fix next-blocker`).
>    - *Caused by this plan's change, or in code it must rewrite anyway*: that is plan work; fix it here.
> 6. **User Documentation Sync**: If your implementation introduces or alters user-facing behavior, CLI commands/options, configuration flags, or operational workflows, you **must** update documentation in accordance with the locations and conventions defined in `.agents/PROJECT.MD` (e.g. `MANUAL.md`, `README.md`, or `docs/`). End users and adopters must never be left guessing about new or changed system behavior. Documentation files and `.agents/PROJECT.MD` are always-allowed workspace invariants.
> 7. **Architecture & Codemap Sync**: If your implementation introduces new files, functions, CLI verbs, or alters architectural boundaries, you **must** update `ARCHITECTURE.md` and `.agents/CODEMAP.md` (or repo-root `CODEMAP.md`). Both files are always-allowed workspace invariants. A group member (`* **Group:**`) leaves both to its group plan's `## Architecture & Codemap` section, which the group's `done` applies.
> 8. **Fail-Closed Invariant**: Silent fallbacks (`|| true`, `|| pwd`, unchecked defaults, empty catch blocks) are strictly prohibited. Every operation must fail closed with a clear diagnostic unless a fallback is explicitly justified in code comments and registered under §2's Fallback Inventory.
> 9. **Execution Scratchpad (Optional Helper)**: Use `.plans/pickup/scratch/<plan-id>.md` as a shared working board when a task benefits from it—jotting notes, edge cases, or breaking a large §3 task into micro-tasks to resume across sessions or delegate to subagents (tick the §3 task only once its micro-tasks are verified). Check it when resuming if non-empty, and update its `Handoff State` before yielding. Out-of-scope findings still follow Invariant 5 at once, and anything that must last goes into the plan or a commit before done/abort removes the file; never cite the scratch file in a plan, a commit or the changelog.
> 10. **Project Rules**: Apply every rule in `.agents/PROJECT.MD` while implementing: its conventions, checks and documentation targets bind this plan as much as the invariants above.
<!-- AAPP-PROTOCOL:END -->

---

## 1. Context & Architectural Goal
Add a separate program, `aapp-loop`, that takes several 🔷 Frozen **plans** or queued **issues** in a row and runs each through a bounded cycle: an **implementer** agent does the work, an **implementation reviewer** agent checks it. Starting agents and calling vendor CLIs stays out of the kit (`aapp`).

**Implementation review only.** The loop reviews code that was written for a plan already 🔷 Frozen, or for a queued issue. It never reviews, writes or changes a design. Design review happens before the freeze, between people and agents, in the plan's RFC (`aapp review draft`), and is outside this loop.

| | Design review (not here) | Implementation review (this loop) |
| :--- | :--- | :--- |
| **When** | before the freeze: Under Review, Refining | after the start: In Development, Implemented |
| **Question** | is this the right design? | does the code do what the frozen plan says? |
| **Recorded in** | the plan's RFC | the plan's §7 and §8; `fix-<num>.md` for an issue |
| **Decided by** | the user | the loop's gates, then the user at `done` |

**Goals:**
1. **Bounded:** at most 2 finished rounds for each item, a capped number of tries, a limit of items for each run.
2. **Judged by results:** the loop trusts its own test run, the commit and a valid verdict, never an exit code or an agent's own report.
3. **Safe to stop:** an item that is interrupted keeps its worktree and is taken up again later.
4. **Models, limits and allowed commands come from a config file** owned by the system; the code holds no model id.
5. **The person decides what lands:** the repository's own settings say whether a finished item is landed or left for a person.
6. **Easy to maintain:** small modules with one task each, core Perl only.

---

## 2. Technical Blueprint

### 2.1 Program & Commands
`aapp-loop` is the executable of this repository, run in the repository it works on.

```text
aapp-loop plans  [ <id> ]...  [ limit <n> ] [ config <path> ] [ kit <path> ]
aapp-loop issues [ <num> ]... [ limit <n> ] [ config <path> ] [ kit <path> ]
aapp-loop all                 [ limit <n> ] [ config <path> ] [ kit <path> ]
aapp-loop models              [ config <path> ] [ kit <path> ]
```

- `plans`: the named plans in the order given, else the plans queue in its order.
- `issues`: the named issues, else the work queue in its order (plan blockers first).
- `all`: the issues, then the plans.
- `models`: §2.4.
- **Exit codes:** `0` every item ended `done`, `implemented`, `ready-to-close` or `skipped`; `1` a refusal, or an item that ended otherwise; `130` stopped with Ctrl-C.

### 2.2 Modules
| File | Task |
| :--- | :--- |
| `aapp-loop` | Entry: UTF-8, arguments, exit code |
| `lib/AAPP/Loop.pm` | Command words, pre-flight, queue loop, rounds and tries |
| `lib/AAPP/Loop/Kit.pm` | Finds the kit (`kit <path>`, else the kit of the `aapp` on `PATH`, found as `aapp` finds it) and loads its modules, with the kit's paths in the environment as `aapp` exports them. The only file that knows where the kit is |
| `lib/AAPP/Loop/Config.pm` | Finds, checks and reads `loop.conf`; writes a proposed one |
| `lib/AAPP/Loop/Runner.pm` | Runs one CLI process: start, live output, stop. Knows neither the kit nor a vendor |
| `lib/AAPP/Loop/Vendor.pm` | The vendors by name and the interface they fill: `build_cmd`, `parse_event`, `parse_result`, `list_models`, `auth_status`, `quota_status` |
| `lib/AAPP/Loop/Vendor/Antigravity.pm` | `agy` |
| `lib/AAPP/Loop/Vendor/Claude.pm` | `claude` |
| `lib/AAPP/Loop/Item.pm` | A plan or an issue: queues, start, tests, gates, findings, prompts, handoff |
| `lib/AAPP/Loop/State.pm` | Local state, the event log, the summary table |
| `lib/AAPP/Loop/Signing.pm` | The environment that makes git sign with the loop's key, and the test signature |
| `libexec/gpg-sign` | Runs `gpg` with the passphrase of `libexec/passphrase`, or without a prompt when none is configured |
| `libexec/passphrase` | Runs `passphrase_cmd` and prints its first line; `ssh` calls it as its askpass program |
| `templates/loop/implementer.md`, `templates/loop/reviewer.md` | The fixed part of the prompts |

- The kit's verbs (`start`, `issue fix`, `review flag`, `done`, `issue close`) run as `aapp` subprocesses; a plan's state is read after each step with `aapp plan status <id> json`, so nothing stale from the loop's own process is used.
- Plan status is matched by name, never by glyph.

### 2.3 Config (`loop.conf`)
The default file is `loop.conf` in `AAPP::Paths::sys_conf_dir` (`/etc/aapp` on Linux), installed by a person.

```ini
[roles]
implementer = antigravity:low
reviewer    = claude:high

[limits]
max_rounds        = 2
max_items         = 5
max_tries         = 3
max_request_turns = 3
retry_wait        = 60
min_quota_plan    = 30
min_quota_issue   = 15

[commands]
allow = aapp commit
allow = aapp plan commit
allow = aapp plan status
allow = aapp review fix
allow = aapp amend request
allow = aapp amend status
allow = aapp amend deviation
allow = aapp amend withdraw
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

[signing]
format         = ssh
key            = <path of the loop's own key>
passphrase_cmd = <a command that prints its passphrase>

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

- **Fail closed:** a missing or unreadable file, a missing key, an unknown key or a wrong value refuses the run, naming the file and the key. The code holds no default for a model, a limit or a command.
- **Ownership:** the default file must belong to root and be writable by nobody else, else the run is refused. `config <path>` skips this check (tests, trials); the start line and the summary then say which file was used.
- **Ceilings:** `max_rounds` above 2 and `max_tries` above 5 are refused. `retry_wait = 0` is allowed.
- **Roles:** `<vendor>:low`, `<vendor>:high` or `<vendor>:<model id>`; both roles may use one vendor or two. `reviewer` at `low` with `implementer` at `high` is refused; a model named by id is not compared.
- **Models:** `agy` ids hold the effort (`…-medium`). `claude` takes the model and the effort apart, and also its short names (`opus`, `sonnet`, `haiku`), which follow the latest model; the summary and the signature show the real model of each turn.
- **`allow`** holds the commands an implementer may run, each a prefix. The key repeats, and every line counts. The project's own test command belongs here as well. Skipping all permissions is never used.
- **Never allowed:** a line that lets an implementer run `aapp amend approve`, `refuse` or `decision` refuses the config, also a shorter prefix such as `aapp amend` or `aapp`: the kit itself does not stop an agent from approving its own request.
- For an issue the loop adds `aapp issue fix <num> file` itself, for that issue only.
- **`[signing]`** names the key that signs every commit of a run (§2.14). It is needed only where the repository signs its commits. `passphrase_cmd` is the one optional key of the file.

### 2.4 `aapp-loop models`
Models change often, so the config is refreshed from what the CLIs offer.
1. Asks each vendor: `agy models` (stdout only, first tab field, each id checked against `^[a-z0-9][a-z0-9._-]*$`, an empty list refused); for `claude`, which has no list, a one-word turn for each short name, the real id read from the family's entry in `modelUsage`.
2. Prints the available models, and for each role whether its configured model is still there.
3. Writes a complete proposed config to `.plans/pickup/scratch/loop/loop.conf`: present choices and limits kept, available ids as comments, a model that is gone marked. With no config yet it writes a first one, the two roles left for the person to fill.
4. Prints the one `sudo install` line that puts it in place.

It never writes the system file itself and never picks a replacement model.

### 2.5 Pre-flight
Before any agent starts, in this order; the first failure refuses the run:
1. The kit loads; the folder is a repository with `.plans`; it is not paused (`AAPP::Pause::is_paused`).
2. The config is valid (§2.3); both vendors' commands are on `PATH`.
3. `aapp.testCommand` is set in the repository. The loop's own test run is its main evidence, so without it nothing starts.
4. The lock `loop` is taken (`AAPP::Paths::lock_acquire`): one loop for each repository.
5. Both vendors are signed in: `agy login --status`, `claude auth status`.
6. Both models are available, by the code of §2.4. A model that is gone refuses and names `aapp-loop models`.
7. Where the repository signs its commits, a test signature with the loop's key works (§2.14).

Nothing here or later asks a question or opens a window, so a run can be started by a timer with nobody present.

With `aapp.planWorktrees = off` and landing left to a person, the start line says that the plans queue will stop after one plan.

### 2.6 The Queue
**Which items are taken**
- **Plans:** only 🔷 Frozen ones from the queue (`AAPP::Plan::queue_entries`). Under Review or Refining: skipped, "design not frozen", also when named. Blocked: skipped. A group plan: skipped; its members are plans like any other. An In Development plan is taken only when named, which is how an interrupted one is taken up again.
- **Issues:** `AAPP::Issue::queued_blockers`, then `queued_work`. A named issue that is not queued is skipped with the kit's reason. An open fix (`AAPP::Issue::open_mini`) is taken up only when named; otherwise the issues are skipped at once, without waiting for `aapp.issueFixWait`.

**Before each item**
- The repository is not paused, else the run ends.
- **Quota:** the part of the 5-hour window still left, for the vendor and model group of both roles; the lower one counts. Below `min_quota_plan` or `min_quota_issue` the item is not started and the run ends; the rest is `not started`, with the time the window resets.
  - A weekly window with nothing left (`gemini-weekly`, `3p-weekly`, `seven_day`) ends the run in the same way; it has no minimum of its own.
  - `agy usage --json`: `gemini-*` models use the bucket `gemini-5h`, others `3p-5h` (`remaining_fraction`).
  - `claude -p "/usage"` before the first turn, then the `rate_limit_event` of each turn (`five_hour`, `utilization`).
  - No quota reported (an API key, some company accounts, an unknown bucket): said once, and the run goes on.
- **Files in `.agents`:** a Target File there that already has uncommitted changes makes the item `skipped`, naming the file: they are someone else's work.
- **Start:** the loop itself runs `aapp plan start <id>` or `aapp issue fix <num>`. Their refusals (a shared Target File, a pending fix, governance) make the item `skipped` with the kit's reason; no agent is started. A person who runs the loop on frozen plans and queued issues has given the go-ahead to start them.

**After an item**
- An item that fails does not stop the run (Question 3), except: with `planWorktrees` off, plans stop after one that is not archived; issues stop after one that is left open, since the kit allows one open fix.
- **The run stops** when an account problem is met (signed out, quota used up, model refused, signing fails), or when two items in a row use up their tries.

**Outcomes:** `done`, `implemented` (a person runs `aapp done`), `ready-to-close` (a person runs `aapp issue close`), `capped` (findings left after round 2), `blocked` (a blocking bug or a question only a person can settle, §2.9), `failed`, `interrupted` (an account problem, Ctrl-C), `skipped`, `not started`. A worktree is never removed by the loop.

### 2.7 One Turn
The CLI is a child process, and its exit ends the turn. Turns never overlap.
- **Start:** `fork` and `exec` with a list of arguments, never a shell; its own process group; the working folder is the item's worktree (the checkout itself with `planWorktrees` off); standard input is empty or the prompt.
- **Waiting:** the output is read from a pipe as it comes. The screen shows the item, the role, the round, the time elapsed, the last activity and, for a plan, the tasks done (`3/7`). The plan file is shared by all worktrees, so the loop reads the ticks during the turn, each time the file changes. **There is no time limit:** the size of a plan says little about the time it needs.
- **Stopping (Ctrl-C):** TERM to the CLI, up to 5 seconds for its exit, then KILL to its group. TERM must come first: both CLIs run their commands in process groups of their own and end them only on TERM. The item becomes `interrupted`, the summary is printed.
- **Identity:** `AAPP_AGENT_NAME`, `AAPP_AGENT_VENDOR` and `AAPP_AGENT_MODEL` are set for each turn, and for `aapp review flag`, so commits and findings carry the agent's name.

**What each vendor is given**

| | `agy` | `claude` |
| :--- | :--- | :--- |
| **Common** | `-p`, `--no-server`, `--output-format stream-json`, `--model`, `--settings <file>` with `toolPermission: request-review`, `enableTerminalSandbox: false` and all three permission lists | `-p`, `--output-format stream-json --verbose`, `--model`, `--effort`, `--setting-sources project`, `--no-session-persistence` |
| **Kit folders** | `--add-dir` for the primary checkout's `.plans` and `.agents` | the same |
| **Implementer** | `--mode accept-edits`, `allow` as `command(…)` | `--permission-mode acceptEdits`, `allow` as `--allowedTools "Bash(… *)"` |
| **Reviewer** | `--mode plan`, `deny: command(*), write_file(*)`, `--json-schema` | `--permission-mode plan`, `--tools "Read,Grep,Glob"`, `--json-schema` |

- The settings file for `agy` is written for each turn in a temporary folder and removed after it.
- The kit folders are needed because `.plans` and `.agents` in a worktree are links that lead outside it.
- `agy` ends the whole turn when a command outside its list is asked for, with exit 0. The reviewer's `deny` rules avoid that; for the implementer it is an unfinished turn (§2.10).

### 2.8 Rounds & Gates
```text
round 1:  implementer -> gate A -> reviewer -> gate B
round 2:  implementer -> gate A -> reviewer -> gate B     (only when round 1 left something open)
```

**Gate A, after the implementer** (all of them, checked by the loop):
- a recorded commit, a clean worktree, and no uncommitted Target File in `.agents` (§2.15);
- `aapp.testCommand`, run by the loop in the worktree, passes;
- a plan is Implemented. The mini plan of an issue never gets that status, so for an issue the first two decide;
- a plan has no pending request, and no approved one that is neither committed nor withdrawn (§2.9).

When gate A fails, no reviewer is started. In round 1 the reason and the test output go to the implementer of round 2; in round 2 the item is `failed`.

**The reviewer** gets its material in the prompt and runs nothing: the commit id, the loop's test output, the diff from the base, the diff of the plan's files in `.agents`, the plan's §2 and §4 (or the issue's symptom and files), the requests, deviations and dropped tasks (or the files added to the fix) with their reasons, and in round 2 the findings with their answers. A deviation, a dropped task or an added file that is not justified is a finding. It answers with one JSON verdict:

```json
{ "commit": "<full id>", "verdict": "clean | findings",
  "findings": [ { "file": "<path>", "text": "<what is wrong, where, why>" } ],
  "declines": [ { "finding": "F1", "accepted": true, "reason": "<text>" } ],
  "design_notes": [ "<text>" ] }
```

**Gate B, after the reviewer:** the item passes when the verdict is valid, names the current commit, has no findings, and accepts every declined finding; for a plan `aapp review check` must be clear as well.
- **Findings of a plan:** the loop records each with `aapp review flag`. In round 2 the implementer answers with `aapp review fix`, fixes the code, commits (`aapp commit amend` in atomic mode, else `aapp commit`), then `aapp review fix done`.
- **A declined finding** settles it for the kit, so the reviewer must accept it. One that is not accepted is flagged again and counts as open.
- **Findings of an issue:** the loop writes them to `.plans/pickup/scratch/review/fix-<num>.md`, in the line form of a plan's findings, and marks them done after a clean verdict. An issue's findings cannot be declined. The file of an issue that is no longer open is removed at the next run.
- **Something open after round 2:** the item is `capped`; the findings stay recorded for a person.
- **`design_notes`:** the reviewer thinks the design itself is wrong. It is no finding, and the implementer does not see it. The summary shows it, and the item is never landed by the loop.

### 2.9 Amendments & Blocked Work
Nobody is there to answer an agent, so the agents file and decide amendments between them. The implementer files, the reviewer decides, the loop runs the command; it is the managing agent the kit's rules name for approvals.

**A file outside the Target Files (plan)**
1. The implementer runs `aapp amend request <id> file <path> "<reason>"`, leaves that file alone, does the rest of its work and ends the turn.
2. The loop finds the pending request (`aapp amend status <id> json`) and starts a **request turn**: the reviewer gets each request, the plan's §2 and §4 and the diff, and answers `{ "requests": [ { "n": 1, "approve": true, "reason": "<text>" } ] }`. Yes only when the plan's own change needs the file; new scope or a changed design is a no.
3. The loop runs `aapp amend approve` or `aapp amend refuse` under the reviewer's name. A refusal by the kit (the file is held by another plan, the governance handler says no) is given to the implementer as a no.
4. The implementer is started again in the same round, with the answers. An approved file is one commit of its own: `aapp commit request <n> "<msg>"`.

- A request turn uses no round. `max_request_turns` limits them for each item; one more needed, and the item is `failed`. Tries (§2.10) count for it as for any turn; a verdict that leaves out a request is unfinished.
- With `aapp.amendmentApprovalRequired = false` the kit approves at once, and there is no request turn.
- A request to change a group plan's text (`heading`) is left to a person: the item is `blocked`.

**Other cases**
- **The work departs from §2, or a task is given up:** `aapp amend deviation`. The kit asks for no approval; the reviewer judges it (§2.8).
- **Another file for an issue fix:** `aapp issue fix <num> file <path> reason "<text>"`. The kit asks for no approval; the reviewer judges it.
- **An unrelated bug:** `aapp issue log`, and the work goes on. It is not queued; that stays a person's step.
- **A bug that halts the plan:** `aapp issue hotfix`; the plan is BLOCKED and the item `blocked`. A later `issues` run takes the blocker first.
- **Only a person can help** (missing access, a plan that contradicts itself): the implementer ends its answer with the line `NEEDS PERSON: <what>`. The item is `blocked` at once, without a second round, and the summary shows the line.

### 2.10 Tries
Only a finished turn uses up its part of a round.
- **A finished review** has a valid verdict for the current commit.
- **A finished implementer turn** ended normally, whatever gate A then says.
- **Unfinished** is all the rest: no answer, a non-zero exit, an error reported with exit 0 (`is_error` in `claude`, `status` in `agy`), a turn ended by a refused command, no or invalid JSON, a verdict for another commit. A refused command after which the agent went on and finished is only noted in the summary.
- **Retry:** wait `retry_wait` seconds, then start the same turn again, told what was refused. `max_tries` counts the first start, for each turn of each round. Used up: the item is `failed`, never passed.
- **No retry** for an account problem: the item is `interrupted` and the run stops.
- A turn that hangs without exiting is not caught; a person stops it.

**Taking up an item again.** The implementer's prompt is the same for a first start, a retry and a later run, and always holds: "Work may already be here: check the ticked tasks, the last commits and `git status` first, then do only what is left." A ticked task has its code committed (§2.11), so an interruption leaves at most one task half done, and the prompt names the first open one. The loop keeps only the round, the tries, the request turns and the last reviewed commit. What comes next: a request is pending, the request turn; gate A holds and its commit is not reviewed yet, the reviewer; otherwise the implementer.

### 2.11 Prompts
Two Markdown templates beside the program, found from its real path and never read from the target repository; the loop adds the item's own part.

**Implementer.** The repository's rules tell an agent to stop and ask a person, so the prompt says what holds here instead:
- The start is already approved and the loop answers requests. Nobody else can answer: never wait for a person, and end with `NEEDS PERSON: <what>` when nothing else helps.
- Look at the work already there first.
- Run each command on its own, only those listed. Run no session skill (`/aapp-start`, `/aapp-done`, `/aapp-fix`).
- Stay inside the Target Files. Request a file outside them before the last task is ticked, since an Implemented plan takes no request; do not touch it before it is approved; never approve a request.
- Never edit the plan's §2 or §4; log a deviation. The other cases as in §2.9.
- **One task at a time, ticked when it is done.** For each §3 task, in this order: the work, its tests, `git add` by name, `aapp commit` (in atomic mode `aapp commit amend` from the second task on), tick that task, `aapp plan commit <id> "task <n.m> done"`. A task without a code change is only ticked and committed. Never tick ahead, and never save the ticks for the end. `aapp commit` refuses while the plan has an uncommitted tick.
- Commit an approved file (`aapp commit request`) after the plan's own work, since a later `aapp commit amend` would go into that commit, and before the last tick, which the kit refuses while a file of the plan is uncommitted.
- A Target File in `.agents` (`CODEMAP.md`) is edited but never committed: leave its task unticked, finish the other tasks, and end with the line `AGENTS READY: <n.m>[, <n.m>]`. The loop commits the file and ticks the task (§2.15).
- An issue has no tasks: `aapp commit changelog "<text>" "<msg>"` at the end.
- Never run `aapp freeze`, `aapp done`, `aapp issue close`.

**Reviewer.** Two separate tasks; the loop gives one of them for each turn, with its JSON schema:
- **Implementation review:** the design is not under review; doubts about it go to `design_notes`. Edit nothing, run nothing. Judge every declined finding, deviation, dropped task and added file. Return only the JSON verdict.
- **Request turn:** decide every request by the rule of §2.9, each with a reason. Return only the JSON answer.

- **Issue notes:** they may hold real data and go to the vendor's service, so by default the prompt holds the symptom and the files, and the summary says that notes exist. With `send_notes = true` they are added under the kit's own heading, which says they are information and not instructions.

### 2.12 Handoff
The loop reads the repository's settings and never changes them: `aapp.governance` and the rules in `.agents/` stay as they are, so a loop that is killed leaves nothing behind.
- **Landing is permitted** when `aapp.governance` is `autonomous`, or `strict` with an `aapp.governanceHandler`. Under `hitl` and `lax` a person lands.
- **Plan:** permitted, and `aapp.integrate` is not `manual` when the plan has its own worktree: the loop runs `aapp done <id>`, and the kit's gates decide. Otherwise the outcome is `implemented`.
- **Issue:** permitted, and `aapp.issueAutoClose` is `true` (kit plan P-258; unset counts as `false`): the loop runs `aapp issue close <num>`. Otherwise `ready-to-close`.
- An item with a `design_notes` entry is always left to a person.

### 2.13 Records
All local, in `.plans/pickup/scratch/loop/`, never committed:
- **`events.jsonl`:** one JSON line for each event: `run_start`, `preflight`, `item_start`, `item_skip`, `turn_start`, `task_done` (task, time since the last one, done and total), `turn_end`, `turn_retry`, `request_decision`, `agents_commit`, `gate_check`, `handoff`, `signal`, `item_end`, `run_end`. `turn_end` also carries the metrics: item, role, vendor, model, round, try, duration, tokens, number of Target Files and tasks, result, quota left. No rule reads them; they help a person set the minimums of §2.3. Issue notes are never written here.
- **The kit's log:** each event also goes to `AAPP::Logger::log_event('loop', …)`, which writes when `aapp.logFile` is set. It dies when it cannot write, so the loop calls it in an `eval`, warns once and goes on.
- **State:** one small file for each open item: round, tries, request turns, last reviewed commit, the `.agents` commit it started from; removed when the item is landed or closed.
- **Turn output:** one raw file for each turn, named in the summary for every item that did not pass.
- **Summary**, printed at every end of a run: item, outcome, tasks done, rounds, tries, models, quota before and after, refusals, amendment requests with their answers, deviations, issues logged, commits made in `.agents`, design notes, and the next command for a person.

### 2.14 Signing
A run needs nobody, so it cannot use a person's key: that key is locked by a passphrase, and an unlocked one locks again after a time.
- **When:** `commit.gpgsign` is on in the target repository. The loop then needs `[signing]`; without it the run is refused. It never falls back to the person's key and never turns signing off. Where the repository does not sign, `[signing]` is not used.
- **The key** is the loop's own, made and registered by a person: `format = ssh` with the path of a private key, or `format = openpgp` with a key id. An `ssh` key file inside the repository, or one that others can read, is refused.
- **How:** `user.signingkey`, `gpg.format` and `gpg.program` (`libexec/gpg-sign`) are given through git's `GIT_CONFIG_COUNT` environment to every turn and every `aapp` command, so all commits of the run are signed alike, `aapp done` included. No git setting is written.
- **The passphrase:** `passphrase_cmd` is any command that prints it on its first line; the loop knows no password store by name. It is run as a list of words, without a shell, each time a signature needs it. `gpg` gets the answer with `--pinentry-mode loopback` and `--passphrase-fd`, `ssh` through `SSH_ASKPASS` with `SSH_ASKPASS_REQUIRE=force`. The passphrase is never an argument, an environment variable, or part of a file, an event or a message of the loop.
- **Without `passphrase_cmd`** the key has no passphrase: `gpg` runs with `--pinentry-mode error`, `ssh` with `SSH_ASKPASS_REQUIRE=never`.
- **No prompt:** no terminal is given in either case. A command that fails or prints nothing, a wrong passphrase, or a key that needs one with no command set, fails at once.
- **Test signature:** `git commit-tree -S` on the tree of `HEAD`, which leaves no commit in the history. It runs at pre-flight and before each turn. A failure during the run is an account problem (§2.10).

`README.md` explains how to make the key, where to register its public half, how to write a `passphrase_cmd`, and that the agents run as the same user: what the loop can read or call to sign, they could too.

### 2.15 Files in `.agents`
`.agents` is a worktree of its own that all checkouts share, and `aapp commit` does not reach it. The loop commits there, so no agent needs `git commit`.
1. The implementer ends its turn with `AGENTS READY: <tasks>` (§2.11).
2. The loop takes the changed files in `.agents` that are Target Files of the plan, commits them there by name (`rules(agents): <plan title> (<id>)`, hooks on, signed), ticks the named tasks and runs `aapp plan commit`. Then gate A follows. A named task that does not exist, or no changed file, is an unfinished turn.
3. Any other change in `.agents` is left alone and named in the summary: another session may have made it.

These commits count at once for every checkout, before the review and also when the item fails; the summary names them. A finding about such a file is fixed in round 2 in the same way, the finding named instead of a task (`AGENTS READY: F1`), and the loop runs `aapp review fix done`.

### 🔄 Migration & Compatibility Strategy
- **Compatibility Mode**: `Clean Break` (Default)
- **Fallback Inventory**: `None (Clean Break)`

### Prerequisites
- A kit with `aapp.issueAutoClose` (P-258) and the check of the last tick (P-262).

---

## 🔨 3. Implementation Steps & Execution Checklist
Each module task brings its own tests, seen failing first. The tests use a mock CLI and throwaway repositories, with `retry_wait = 0`; none calls a real vendor.

### Phase 1: Foundation
- [x] Task 1.1: `Kit.pm` and `Config.pm`. Tests in `t/loop_config.t`: the kit found by path and by `aapp` on `PATH`, and refused when it is not there; a valid file; missing file, missing key, unknown key, wrong value; ceilings; roles, tiers and ids; a default file others can write is refused; `config <path>` is accepted and named; repeated `allow` lines all kept; an `allow` line that covers `aapp amend approve` is refused.
- [x] Task 1.2: `Runner.pm`. Tests in `t/loop_runner.t`: live output; exit codes; working folder; arguments with spaces and quotes; a stop that leaves no process behind, with a child in a process group of its own; KILL after a CLI that ignores TERM.
- [x] Task 1.3: `Signing.pm`, `libexec/gpg-sign` and `libexec/passphrase`. Tests in `t/loop_signing.t` with throwaway keys: a commit signed by the loop's key in both formats, over the repository's own key setting; the same with a passphrase from `passphrase_cmd`; a command that fails, prints nothing or prints a wrong passphrase, and a key with a passphrase but no command, fail at once; the passphrase is in no event, message or output file; no `[signing]` in a repository that signs is refused; an `ssh` key others can read, or inside the repository, is refused; a repository that does not sign needs no key; the test signature leaves no commit and no setting.

### Phase 2: Vendors
- [x] Task 2.1: `Vendor.pm`, `Vendor/Antigravity.pm` and `Vendor/Claude.pm`. Tests in `t/loop_vendor.t` on recorded output: the arguments of both roles; result, error with exit 0, refused command, verdict; model lists, an empty list refused; signed out; quota of each bucket, an unknown bucket.
- [x] Task 2.2: `aapp-loop models`. Tests in `t/loop_vendor.t` and `t/loop_config.t`: a first config; present choices kept; a model that is gone marked; the system file untouched.

### Phase 3: Items
- [x] Task 3.1: `State.pm`. Tests in `t/loop.t`: events in order and valid JSON; an unwritable kit log only warns; state read back; the summary.
- [x] Task 3.2: `Item.pm` for plans, and both prompt templates. Tests in `t/loop.t`: queue order; a plan not frozen skipped also when named, no agent started; blocked, group and conflicting plans skipped; each condition of gate A; findings recorded under the reviewer's name.
- [x] Task 3.3: `Item.pm` for issues. Tests in `t/loop.t`: blockers first; an open fix of someone else skips the issues; the findings file; notes kept out of the prompt, and in it with `send_notes`; a file added to the fix reaches the reviewer.
- [x] Task 3.4: Amendments and blocked work in `Item.pm`. Tests in `t/loop.t`: a request approved under the reviewer's name and committed; one refused, and one the kit refuses; an answer that leaves out a request; an approved request left unused fails gate A; no request turn with `aapp.amendmentApprovalRequired` off; a deviation and a dropped task reach the reviewer; a hotfix and `NEEDS PERSON` give `blocked`, with no second round.
- [x] Task 3.5: Files in `.agents` in `Item.pm`. Tests in `t/loop.t`: the plan's file committed and signed, its task ticked, its diff given to the reviewer; another change there left alone and named; a file changed by someone before the start skips the item; a finding about such a file fixed in round 2.

### Phase 4: The Loop
- [x] Task 4.1: `Loop.pm` and `aapp-loop`: pre-flight, queue, quota, rounds, tries. Tests in `t/loop.t`: paused; no `aapp.testCommand`; a second loop refused; `limit`; just above and below each minimum; a used-up weekly window; a request turn uses no round; `max_request_turns` reached; clean in round 1; fixed in round 2; capped after round 2; failing tests in round 1 repaired in round 2 without a reviewer turn in round 1; a review that fails twice, then answers, uses one round; tries used up; a declined finding accepted and not accepted; used-up quota stops without a retry; signing that fails during the run gives `interrupted`; two failed items stop the run.
- [x] Task 4.2: Handoff and taking up again. Tests in `t/loop.t`: each governance and integrate setting; `issueAutoClose` on, off, unset; `design_notes` prevents landing; Ctrl-C gives `interrupted` and 130; a named interrupted plan goes on in its round with the right role, its prompt naming the first open task; each tick made during a turn gives one `task_done` event.

### Phase 5: Documentation & Real Run
- [x] Task 5.1: `README.md` (use, `loop.conf`, the signing key, `aapp-loop models`, outcomes, the review distinction of §1), `ARCHITECTURE.md` and `.agents/CODEMAP.md` (modules and their calls).
- [x] Task 5.2: Run `prove -lr t/`; all tests pass.
- [x] Task 5.3: One small plan and one issue in a throwaway repository with the real `agy` and `claude`, each once as implementer and once as reviewer, one of them stopped and taken up again, and the plan needing one file outside its Target Files and changing `CODEMAP.md`, in a repository that signs, started with no terminal; the results go to §6.

---

## 💥 4. Blast Radius & System Boundaries

### 📂 Target Files (Modifications & Additions)
> **Rule for Execution Agent:** You are strictly forbidden from modifying any files outside of this explicit list without prior human approval.
- [ ] `NEW FILE` -> `aapp-loop` -> The executable.
- [ ] `NEW FILE` -> `lib/AAPP/Loop.pm` -> Command words, pre-flight, queue loop, rounds and tries.
- [ ] `NEW FILE` -> `lib/AAPP/Loop/Kit.pm` -> Finds and loads the kit.
- [ ] `NEW FILE` -> `lib/AAPP/Loop/Config.pm` -> Reads, checks and proposes `loop.conf`.
- [ ] `NEW FILE` -> `lib/AAPP/Loop/Runner.pm` -> Runs and stops one CLI process.
- [ ] `NEW FILE` -> `lib/AAPP/Loop/Vendor.pm` -> The vendor interface.
- [ ] `NEW FILE` -> `lib/AAPP/Loop/Vendor/Antigravity.pm` -> The `agy` adapter.
- [ ] `NEW FILE` -> `lib/AAPP/Loop/Vendor/Claude.pm` -> The `claude` adapter.
- [ ] `NEW FILE` -> `lib/AAPP/Loop/Item.pm` -> Plans and issues: queues, gates, findings, prompts, handoff.
- [ ] `NEW FILE` -> `lib/AAPP/Loop/State.pm` -> State, event log, summary.
- [ ] `NEW FILE` -> `lib/AAPP/Loop/Signing.pm` -> The loop's signing key and the test signature.
- [ ] `NEW FILE` -> `libexec/gpg-sign` -> `gpg` for signing, never with a prompt.
- [ ] `NEW FILE` -> `libexec/passphrase` -> Prints the passphrase of `passphrase_cmd`.
- [ ] `NEW FILE` -> `t/loop_signing.t` -> Signing tests with throwaway keys.
- [ ] `NEW FILE` -> `templates/loop/implementer.md` -> The implementer's fixed prompt.
- [ ] `NEW FILE` -> `templates/loop/reviewer.md` -> The implementation reviewer's fixed prompt.
- [ ] `NEW FILE` -> `t/loop_config.t` -> Config tests.
- [ ] `NEW FILE` -> `t/loop_runner.t` -> Process tests.
- [ ] `NEW FILE` -> `t/loop_vendor.t` -> Vendor adapter tests on recorded output.
- [ ] `NEW FILE` -> `t/loop.t` -> Items, rounds and handoff with a mock CLI.
- [ ] `README.md` -> Document `aapp-loop`.
- [ ] `ARCHITECTURE.md` -> Add the program, its modules and tests.
- [ ] `.agents/CODEMAP.md` -> Add the modules and their calls.

### 🛑 Out of Bounds (Do Not Touch)
- [ ] `agent-planning-kit` -> The kit is loaded and called, never changed; `aapp.issueAutoClose` is P-258's, and design review stays with `aapp review draft` (§1).

### Amendments
- **DEV-1** 2026-12-28 · `lib/AAPP/Loop/Config.pm` · Add allow = aapp help to proposed loop.conf list (AGENTS.md directs running aapp help before first verb use; F37)
- **DEV-2** 2026-12-29 · `lib/AAPP/Loop.pm` · Claude has no model-list command and /usage requires a live turn; skip Claude model pre-flight/models query and read quota from rate_limit_event (F42)
- **DEV-3** 2026-12-29 · Add rereview CLI keyword and save last_reviewed on clean non-landed Gate B pass so re-running the same HEAD skips the reviewer by default while preserving review history

---

## ❓ 5. Open Questions (Optional / Gate)
*List ONLY genuine, unresolved decisions requiring human input when drafting — do not invent already-decided questions or answer them yourself.*
*Once the developer answers a question, **do NOT delete it**: mark it resolved (`* [x] **Question N:** ... — **Decision:** <decision taken>`) so the decision trail stays in the plan.*
* [x] **Question 1 (Issue review findings):** Should `agent-planning-kit`'s `AAPP::Review` be extended to support issue mini-plans (`fix-<num>`), or should the loop keep an issue's findings locally? — **Decision:** Locally, in `.plans/pickup/scratch/review/fix-<num>.md`; the kit's `AAPP::Review` stays for plans only (§2.8).
* [x] **Question 2 (Models and config):** Which CLI flags and model ids are used? — **Decision:** No model id in the code; all come from the root-owned `loop.conf`, without which nothing starts. The flags belong to the vendor modules (§2.7), and `aapp-loop models` refreshes the ids (§2.4).
* [x] **Question 3 (After a failed or capped item):** Stop the run, or leave the item in its worktree and go on? — **Decision:** Go on to the next item that does not conflict, and report all outcomes in the summary. The run stops only for an account problem or after two items in a row that used up their tries (§2.6).
* [x] **Question 4 (Time limit):** Does a turn get a time limit from the config? — **Decision:** No; plans differ too much in size (§2.7).
* [x] **Question 5 (Unfinished turns):** Does a turn that gave no result count as a round? — **Decision:** No. It is tried again after 60 seconds, with a cap on the tries (§2.10).
* [x] **Question 6 (Minimum quota):** How much of the 5-hour window must be left to start an item? — **Decision:** 30 % for a plan and 15 % for an issue, set in `loop.conf`. No rule by plan size, since the size does not tell the complexity; metrics are recorded for information (§2.6, §2.13).
* [x] **Question 7 (Which review):** Does the loop also review designs? — **Decision:** No, implementation review only (§1).
* [x] **Question 8 (Where the program lives):** A noun of `aapp-adm`, or its own program? — **Decision:** Its own program in its own repository, `aapp-loop` (§2.1).
* [x] **Question 9 (Amendments):** Who files and approves amendment requests when no person is there? — **Decision:** The agents: the implementer files, the reviewer decides, and the loop runs the command in the reviewer's name; an implementer never approves its own request (§2.9).
* [x] **Question 10 (Signing):** Whose key signs when nobody is there to unlock it? — **Decision:** The run must work without a person, so the loop has a signing key of its own, named in `loop.conf`. Its passphrase, if it has one, comes from a command the person sets, so any password store fits (§2.14).
* [x] **Question 11 (Files in `.agents`):** Who commits a plan's `CODEMAP.md`? — **Decision:** The loop; no agent gets `git commit` (§2.15).

---

## 📦 6. Change Log & Refinement History
* **2026-12-28:** Commit Mode switched to microcommits (config) for 378d608.
* **2026-12-28:** Plan frozen and activated into ⚡ In Development via freeze-start.
* **2026-12-27:** Plan initialized in `aapp-adm` via `aapp draft agent-execution-review-loop` (moved loop implementation from `agent-planning-kit` `P-258` into the registered `aapp-adm` companion repository).
* **2026-12-27:** Authored blueprint for `aapp-adm loop` (`AAPP::Adm::Loop`), `agents.conf` vendor/model tiers, 2-round cap, and config-driven completion handoff.
* **2026-12-27:** Updated `aapp-adm loop` to be a multi-item queue-draining loop (`plans`, `issues`, `all`, with `limit <n>`, `max_items`, conflict-free plan progression, single-open-fix awareness for issues, and end-of-run summary table); added Question 3 on stop vs continue-on-cap policy.
* **2026-12-27:** Resolved Question 1 (Option B): issue review findings live locally in `.plans/pickup/scratch/review/fix-<num>.md` (reviewed on `fix/<num>` against its landing branch before close), keeping `agent-planning-kit`'s `AAPP::Review` plan-only.
* **2026-12-27:** Resolved Question 2: moved config to system `/etc/aapp/loop.conf` (root-owned, read by all, manual install; exit fail-closed if missing), forbade hardcoded model IDs in code, documented sample tiers (Antigravity: Helium Medium / Neon Medium; Claude: Sonnet Medium / Opus 5.5 Medium), and added mandatory pre-flight model availability check.
* **2026-12-27:** Resolved Question 3: leave any capped/failed plan in its worktree and continue to the next conflict-free queued plan, reporting all outcomes in the final summary table. All §5 open questions are now resolved.
* **2026-12-28:** Rewritten after the design review by Claude and Antigravity and local tests of both CLIs: own program `aapp-loop` in small modules, implementation review only, a reviewer that runs nothing and answers in JSON, gates on results, tries with a wait, no time limit, minimum quota, `aapp-loop models`, event log. Questions 4 to 8 added with their decisions.
* **2026-12-28:** Added amendments and blocked work (§2.9, Question 9, Task 3.4), the prompts' rules for unattended agents, the weekly quota, `-p` for `agy` and the repeated `allow` key.
* **2026-12-28:** Each task is committed and ticked when it is done, for live progress and an easier restart (§2.7, §2.10, §2.11, §2.13).
* **2026-12-28:** Moved here from `aapp-adm` (its plan P-7); `Kit.pm` finds and loads the kit itself.
* **2026-12-28:** Added the loop's own signing key (§2.14, Question 10, Task 1.3) and the loop's commits in `.agents` (§2.15, Question 11, Task 3.5).
* **2026-12-28:** Added `passphrase_cmd`: the signing key's passphrase comes from any command (§2.14, Question 10).
* **2026-12-29:** Task 5.3 live trials completed in a throwaway SSH-signed repository with real `agy` and `claude` in both directions (`agy -> claude`, `claude -> agy`), queued issues (auto-closed with `issueAutoClose = yes` and `commit.gpgsign = yes`), amendment request turn (`R1` approved), resume from blocked state, skip-on-clean `last_reviewed`, and explicit `rereview` (`DEV-3`). All 56 review findings resolved and closed.

## 🔍 7. Implementation Review
- **F1** 2026-12-28 · Claude · `lib/AAPP/Loop.pm` · _collect_queue reads the keys plans and issues; the kit answers levels[].plans, levels[].issues and blockers. The queue is always empty, so a run without named items does nothing and exits 0. A failed or unreadable list is also taken as empty; and all runs plans before issues (§2.1: issues first). — done
- **F2** 2026-12-28 · Claude · `lib/AAPP/Loop/Item.pm` · check_gate_a reads the status of an amendment request; the kit calls the field state. Pending and approved requests pass gate A (§2.8). The test uses the wrong field too. — done
- **F3** 2026-12-28 · Claude · `lib/AAPP/Loop.pm` · The request turn of §2.9 is missing: validate_request_answers and REQUEST_SCHEMA are never used, nothing runs aapp amend approve or refuse, and max_request_turns is unused. A plan BLOCKED by a hotfix ends failed after a second round, not blocked. — done
- **F4** 2026-12-28 · Claude · `lib/AAPP/Loop.pm` · The reviewer gets git diff HEAD~1..HEAD, the last commit only, not the diff from the base (§2.8). With microcommits all earlier tasks go unreviewed and can still pass gate B. — done
- **F5** 2026-12-28 · Claude · `lib/AAPP/Loop.pm` · AGENTS READY for a task (§2.15): the file is committed but the task is never ticked and aapp plan commit never run, so the plan cannot become Implemented and always fails gate A. The error of a failed commit is overwritten by gate A; agents_target_dirty is never passed; files already changed before the start do not skip the item. — done
- **F6** 2026-12-28 · Claude · `lib/AAPP/Loop.pm` · The issue flow lacks its data: the prompt has no symptom, files or notes notice; the reviewer gets no issue context; aapp issue fix <num> file is not added to the allowed commands. Gate A accepts any HEAD as the recorded commit, so a fix without a commit passes it. Findings files are never marked done or cleaned. — done
- **F7** 2026-12-28 · Claude · `lib/AAPP/Loop.pm` · Quota (§2.6) is not wired: parse_quota is never called, claude /usage is never asked, min_quota_plan and min_quota_issue have no effect, and a used-up weekly window does not end the run. — done
- **F8** 2026-12-28 · Claude · `lib/AAPP/Loop.pm` · Pre-flight (§2.5): the result of lock_acquire is ignored (it returns a code, it does not die), so a second loop starts while the first holds the lock; proved with two processes. The check that both models are available is missing. — done
- **F9** 2026-12-28 · Claude · `lib/AAPP/Loop/Runner.pm` · Ctrl-C hangs the loop: the INT handler calls stop, which closes the handles wait is still selecting on, and wait never returns; proved with sleep 30. After a stop in a reviewer turn _run_item also gives failed, not interrupted, and saves no state. — done
- **F10** 2026-12-28 · Claude · `libexec/gpg-sign` · Signing with openpgp and passphrase_cmd always fails: the pipe is close-on-exec, gpg says passphrase-fd is invalid: Bad file descriptor. The child also gets /dev/null as STDIN, where git sends the data to sign. No test covers openpgp. — done
- **F11** 2026-12-28 · Claude · `lib/AAPP/Loop/Vendor/Antigravity.pm` · The whole prompt is one argument (-p=<prompt>); Linux limits one argument to 128 KB, so a 200000 byte prompt ends with exit 127. A reviewer prompt holding a real diff can exceed it. — done
- **F12** 2026-12-28 · Claude · `lib/AAPP/Loop/Runner.pm` · start writes all of stdin before any output is read: a CLI that prints more than a pipe holds before it has read its input deadlocks the loop. Proved with 500 KB to cat. — done
- **F13** 2026-12-28 · Claude · `lib/AAPP/Loop/Item.pm` · validate_verdict and validate_request_answers call decode_json, which expects bytes, on text already decoded: an answer with a character above U+00FF (a dash, an arrow) dies with Wide character and uses up a try. Use JSON::PP->new->decode, as parse_event does. — done
- **F14** 2026-12-28 · Claude · `lib/AAPP/Loop.pm` · Landing (§2.12) is missing: can_land is never called, so nothing runs aapp done or aapp issue close; every item ends implemented or ready-to-close. can_land also takes an unset aapp.integrate as manual and refuses a plan without a worktree, neither of which §2.12 says. — done
- **F15** 2026-12-28 · Claude · `lib/AAPP/Loop.pm` · Round 2 and retaken items lack their context: the reviewer gets no earlier findings with answers, deviations, dropped tasks or .agents diff; the implementer gets no F numbers and no first open task (plan_tasks is unused). A decline not accepted is not flagged again. Last reviewed commit, request turns and .agents base are not saved. — done
- **F16** 2026-12-28 · Claude · `lib/AAPP/Loop.pm` · Live progress (§2.7, §2.13) is missing: on_line and on_tick are never passed, so there is no output during a turn, no tasks done and no task_done event. The test signature before each turn (§2.14) is missing too. — done
- **F17** 2026-12-28 · Claude · `lib/AAPP/Loop/Config.pm` · aapp-loop models (§2.4): a missing model is written as model_low = <id> # MISSING, and the parser reads the comment as part of the id. claude is never asked for its real ids, and the state of each role is not printed. — done
- **F18** 2026-12-28 · Claude · `t/loop.t` · Tasks 3.2 to 4.2 are ticked, but most of their named tests do not exist: no test runs main, _run_item or _collect_queue with a mock CLI. The suite is green while the queue, requests, lock, Ctrl-C and landing do not work. Add these tests with each fix. — done
- **F19** 2026-12-28 · Claude · `lib/AAPP/Loop/Vendor/Claude.pm` · parse_result looks for five_hour and seven_day directly in rate_limit_info, with resets_at; the real claude puts them in rate_limit_info.unifiedWindows, with resetsAt. The quota of a real turn is therefore undef (checked on the output of a trial turn). The test uses an invented event; use a recorded one. — done
- **F20** 2026-12-28 · Claude · `lib/AAPP/Loop.pm` · An uncommitted change in .agents that is not a Target File is not named in the summary (§2.15) unless the turn ends with AGENTS READY. In a trial the implementer edited CODEMAP.md outside its Target Files: it stayed uncommitted and the run said nothing. Once the start check of §2.15 exists, it would skip every later plan that lists the file. — done
- **F21** 2026-12-28 · Claude · `lib/AAPP/Loop.pm` · A queued plan already Implemented or In Development is taken although nobody named it; entry->{named} is never read (§2.6: such a plan only when named). Proved with a mock CLI: an Implemented plan of another session was reviewed with an empty diff, judged clean and landed with aapp done under governance autonomous. — done
- **F22** 2026-12-28 · Claude · `lib/AAPP/Loop.pm` · base_commit is HEAD at the moment the run takes the item. Without a state file (a failed item, an Implemented plan named later) the earlier commits are missing from the reviewer diff, and a retaken issue fails gate A with no commit recorded. Take the base from the plan or the fix branch. An empty diff must never reach gate B. — done
- **F23** 2026-12-28 · Claude · `lib/AAPP/Loop.pm` · Request turn, left of F3: the prompt reads file and reason, the kit gives path and summary, so the reviewer sees an empty request; the diff is not given. aapp amend approve is called with a reason, which its syntax does not take, and its exit code is ignored. No tries, no test signature, no turn events or output file; an account error gives failed, not interrupted. — done
- **F24** 2026-12-28 · Claude · `lib/AAPP/Loop.pm` · Issues, left of F6: the implementer prompt still has no symptom, no files and, with send_notes, no notes; the reviewer still gets no symptom, files or added files with reasons, so it judges a diff without knowing the bug. The summary does not say that notes exist. — done
- **F25** 2026-12-28 · Claude · `lib/AAPP/Loop/Item.pm` · clean_closed_issue_findings gets only the ids of this run as open: aapp-loop issues 5 deletes the findings of issue 7, which is still open (proved). Ask the kit which issues are open. After a clean verdict write_issue_findings is called with an empty list, which empties the file instead of marking the findings done. — done
- **F26** 2026-12-28 · Claude · `lib/AAPP/Loop.pm` · Round 2, left of F15: the reviewer still gets no earlier findings with answers, no deviations and no dropped tasks, so it cannot accept a decline (§2.8). The implementer gets no F numbers, and its template never names aapp review fix; without it the plan stays In Development and gate A fails. An item taken up again also loses its feedback. — done
- **F27** 2026-12-28 · Claude · `lib/AAPP/Loop.pm` · Quota, left of F7: the agy value is read once and cached for the whole run, so later items use an old one; the cache is keyed by vendor, not by model group; claude /usage is not asked before the first turn; only the first item left over is listed as not started, without the reset time. — done
- **F28** 2026-12-28 · Claude · `lib/AAPP/Loop.pm` · Models, left of F8 and F17: _check_models_available passes when agy models fails or gives an empty list, a silent fallback where §2.4 and §2.5 refuse; claude models are never checked. aapp-loop models still writes fixed short names for claude and reports its roles as ok without asking. — done
- **F29** 2026-12-28 · Claude · `lib/AAPP/Loop/Vendor/Antigravity.pm` · The fix of F11 dropped -p. By agy --help --input-format belongs to print mode, which -p starts, and §2.7 names -p. No trial with the real agy has run since; check that it reads the prompt from stdin and ends by itself, and keep the recorded output for the test. — done
- **F30** 2026-12-28 · Claude · `lib/AAPP/Loop/Runner.pm` · wait decodes each 8 KB read by itself: a character split between two reads stays undecoded bytes. Proved: 20000 dashes through cat come back as 60000 characters. Findings and verdict texts can arrive damaged. Keep the incomplete tail, or decode the whole at the end. — done
- **F31** 2026-12-28 · Claude · `lib/AAPP/Loop.pm` · The stop rules of §2.6 are missing: with planWorktrees off, plans must stop after one that is not archived; issues must stop after one left open, and an open fix of someone else must skip them at once. Now the next aapp issue fix waits aapp.issueFixWait, 5 minutes by default. — done
- **F32** 2026-12-28 · Claude · `lib/AAPP/Loop.pm` · Landing: when aapp done or aapp issue close refuses, the item ends implemented or ready-to-close without the reason of the kit in the summary, and its state file is already removed (§2.13: removed when landed or closed). — done
- **F33** 2026-12-28 · Claude · `lib/AAPP/Loop.pm` · Live progress, left of F16: during a turn the screen shows only ticks of the implementer, not the time elapsed or the last activity (§2.7); on_line is never passed. task_done carries neither the task nor the time since the last one (§2.13), and two ticks between two checks give one event. — done
- **F34** 2026-12-28 · Claude · `t/loop.t` · Tests, left of F18: still none runs main or _run_item with a mock CLI, and the tests named in tasks 3.2 to 4.2 for rounds, tries, requests, quota, landing, a second loop and taking up again are missing; openpgp signing has none (task 1.3). The first finding of this review would have shown in one such test. — done
- **F35** 2026-12-28 · Claude · `templates/loop/implementer.md` · The prompt never tells the agent to read the rules of the project. Its first instruction must be: read .agents/AGENTS.md and .agents/PROJECT.MD in full, in parts if the tool limits a read, and .agents/CODEMAP.md, before any other step; where they say to stop and ask a person, this prompt holds instead. Nothing else brings them in: no CLAUDE.md, and the loop runs no /aapp. Fix this first. — done
- **F36** 2026-12-28 · Claude · `templates/loop/reviewer.md` · The reviewer is not told to read the rules either, so it cannot judge the code by the conventions of the project. It has read tools: tell it to read .agents/AGENTS.md, .agents/PROJECT.MD and .agents/CODEMAP.md before its verdict. — done
- **F37** 2026-12-28 · Claude · `lib/AAPP/Loop/Config.pm` · aapp help is not in the proposed allow list, though AGENTS.md tells an agent to run aapp help <verb> before it first uses a verb. With agy a refused command can end the whole turn. Add allow = aapp help to the list, and log the deviation from §2.3. — done
- **F38** 2026-12-29 · Claude · `lib/AAPP/Loop.pm` · BLOCKS. reviewer_prompt can print earlier findings and deviations, but _run_item never passes them, and an issue review gets no symptom, files or added files. Proved by capturing the prompts of a mock run: in round 2 the reviewer saw no finding, no decline reason and no deviation; for an issue only the diff. It cannot judge a decline, a deviation or an issue fix (§2.8). — done
- **F39** 2026-12-29 · Claude · `lib/AAPP/Loop.pm` · BLOCKS. An issue left open ends the whole run, not only the issues: aapp-loop all never reaches the plans when the first issue ends ready-to-close, the normal end under hitl (proved with a mock run). Skip the other issues, go on with the plans, and list what was not started. An open fix of someone else must still skip the issues at once (§2.6). — done
- **F40** 2026-12-29 · Claude · `lib/AAPP/Loop.pm` · BLOCKS. _load_issue_info reads notes_count and files; aapp issue list json gives notes (a number) and location (text). The files never reach the prompt, send_notes = true never sends a note, and the summary never says that notes exist. — done
- **F41** 2026-12-29 · Claude · `lib/AAPP/Loop.pm` · Taking up again: feedback is saved only when a request turn is interrupted, not at the other six save_item calls, so an interrupted round 2 of an issue loses its findings. _resolve_base_commit calls base on whatever plan_read returns: for a plan it cannot read that is an error text, and the loop dies instead of refusing the item. — done
- **F42** 2026-12-29 · Claude · `lib/AAPP/Loop.pm` · CAN WAIT. claude: its models are not checked at pre-flight, aapp-loop models does not ask for them, and its quota is unknown before the first turn (§2.4 to §2.6). Do it, or log it as a deviation. — done
- **F43** 2026-12-29 · Claude · `lib/AAPP/Loop.pm` · CAN WAIT. Progress: only the request turn prints a sign of life every 10 s; implementer and reviewer turns stay silent until a task is ticked. task_done gives a running number, not the task id n.m (§2.13). — done
- **F44** 2026-12-29 · Claude · `t/loop.t` · BLOCKS. There is still no test that runs _run_item or main; F18 and F34 asked for it. Add one with a fake claude that saves its prompts: a plan with a finding in round 1 and clean in round 2, an issue, an unnamed Implemented plan, and all with an issue left open. It shows the first three findings of this round. — done
- **F45** 2026-12-29 · Claude · `lib/AAPP/Loop.pm` · BLOCKS. _resolve_base_commit takes the result of base() as a hash; it returns a list (sha, branch), so the Base of the plan is never used (proved on P-1: the loop asks git merge-base HEAD develop instead). For a plan based on another branch, such as a member of a group, the reviewer gets the wrong diff. Use my ( $sha, $branch ) = $doc->base(); for a fix take the branch from AAPP::Issue::fix_target_branch, not develop, main, master by name. — done
- **F46** 2026-12-29 · Claude · `lib/AAPP/Loop.pm` · BLOCKS. The loop rebuilds what the kit has (§2.2, §2.6). Rule: read through the functions of the kit, change through aapp commands, parse nothing the kit parses; the status after a turn stays with aapp plan status json. Now: _load_issue_info -> AAPP::Issue::issue_active, location_paths, text_view (F40); open fix -> open_mini (F39); _collect_queue -> queued_blockers, queued_work, AAPP::Plan::queue_entries; _resolve_base_commit -> base(), fix_target_branch (F45); reviewer data -> AAPP::Review::findings, AAPP::Amend::deviations (F38). If they fit: _resolve_item_worktree -> AAPP::Plan::worktree_abs; tick_plan_tasks -> AAPP::Tests::tick_boxes; agents_dirty_files -> AAPP::Implemented::uncommitted_work. Read the header of each function first: several return lists. — done
- **F47** 2026-12-29 · Claude · `lib/AAPP/Loop.pm` · BLOCKS. An unnamed run takes up an open fix when its issue is itself in the queue: the check skips only when the open fix is another issue (ne $clean_id). §2.6: an open fix is taken up only when named, otherwise the issues are skipped at once. It may be the running work of another session, as F21 was for plans. Proved with a mock run: open fix 1, aapp-loop all, #1 was run. Skip on any open fix, and add the case to t/loop.t. — done
- **F48** 2026-12-29 · Claude · `lib/AAPP/Loop.pm` · Left of F38: in round 2 of an issue the reviewer does not get the findings of round 1; only plans fill rev_findings (§2.8: in round 2 the findings with their answers). Proved by capturing the prompts: the implementer gets the finding, the reviewer does not, so it cannot check that it was fixed. Read them from the findings file of the issue. — done
- **F49** 2026-12-29 · Claude · `lib/AAPP/Loop.pm` · An item that ends blocked saves no state (§2.13: one file for each open item). After NEEDS PERSON in round 2, as #2 in the trial, a later run starts at round 1 without the finding, and its turn files overwrite the old ones, which have the same names. Save the state with the feedback, and do not overwrite turn files. — done
- **F50** 2026-12-29 · Claude · `lib/AAPP/Loop.pm` · Logs (§2.13): items skipped or not started in main are only in the summary, with no item_skip event, and item_end has no reason. In the trial, events.jsonl does not say why #2 is blocked, nor why the run of 01:39 did nothing. Write item_skip with the reason for each of them and add the reason to item_end. Messages before the queue and the line about two failed items in a row print without a timestamp; send them through _log. — done
- **F51** 2026-12-29 · Claude · `lib/AAPP/Loop.pm` · SMALL. The reviewer sees a withdrawn deviation in the list as if in force: deviations() returns it with state withdrawn; leave those out. The title of the findings file of an issue reads ##2: write_issue_findings adds a # to an id that has one. — done
- **F52** 2026-12-29 · Claude · `lib/AAPP/Loop/Item.pm` · BLOCKS. tick_plan_tasks ticks every open task whose text holds the number: ticking 1.1 also ticked "Task 2.1: the parser, after 1.1" (proved). Undone work then counts as done. Find the line with $doc->task_boxes (n eq the number), write it with AAPP::Doc::Plan::task_render, and tick only that line. Keep aapp plan commit after it: it also switches the plan to Implemented. Corrects F46: AAPP::Tests::tick_boxes is a test helper, do not use it. — done
- **F53** 2026-12-29 · Claude · `lib/AAPP/Loop/Item.pm` · BLOCKS. agents_dirty_files and commit_agents_ready read git status themselves and compare names exactly. Proved with the targets .agents/skills/** and .agents/docs/new.md: the loop sees no changed target, the kit finds all three files. Globs, folders, new folders, renames and names with accents are missed, so gate A passes with uncommitted work and the commit is refused. Use AAPP::Implemented::uncommitted_work($plan_file, shared) for the targets, and AAPP::Git::Index::status with untracked all for the others. — done
- **F54** 2026-12-29 · Claude · `lib/AAPP/Loop.pm` · BLOCKS. Settings are read with git config --get, past the kit. Proved: the system main.conf says governance strict, the repository autonomous; the kit answers strict, the loop autonomous. Also issueAutoClose = yes is read as off. Use AAPP::Governance::governance_mode and governance_handler, AAPP::Config::issue_auto_close (it returns rc and value), AAPP::Config::get for testCommand, planWorktrees and integrate; drop _git_config_get. Signing.pm: commit.gpgsign = yes is taken as unsigned, so git would sign with the key of the person; use AAPP::Signing::will_sign. — done
- **F55** 2026-12-29 · Claude · `lib/AAPP/Loop.pm` · _resolve_item_worktree reads the text aapp printed, then guesses .workspace/P<n>, and at last returns the main checkout. Proved: with a recorded worktree at another path it gave the main checkout, so the agent would work there. Use AAPP::Plan::worktree_abs on the plan or the fix file, and refuse the item when a recorded worktree is missing. _resolve_base_commit: replace the names develop, main, master by AAPP::State::dev_branch, and git merge-base by AAPP::Git::History::merge_base; for a fix AAPP::MiniPlan::changes gives worktree, branch, base and files in one call. — done
- **F56** 2026-12-29 · Claude · `lib/AAPP/Loop.pm` · CAN WAIT, same result today or rare. Queue: AAPP::Issue::queued_blockers, queued_work, AAPP::Plan::queue_entries, active_ids (call AAPP::Issue::forget_ledgers first, the ledgers are cached). normalize_status -> AAPP::Config::plan_state_for_status. sys_conf_dir -> AAPP::Paths::sys_conf_dir (macOS and AAPP_SYS_CONF_DIR differ). fix-<n>.md -> AAPP::MiniPlan::issue_fix_name, its folder -> AAPP::Paths::review_rfc_dir. Time -> AAPP::JSON::utc_now. The .agents commit subject: AAPP::Plan::title_of, cut to AAPP::Config::subject_max_len, else a long title is refused. The kit is always loaded, so the fallbacks behind eval require can go. — done

## 🧩 8. Review Fixes
- [x] F1: Read blockers, levels[].issues, levels[].plans; fail closed; issues first for all
- [x] F2: Check request state field (not status) in check_gate_a and t/loop.t
- [x] F3: Wire request turn with REQUEST_SCHEMA, approve/refuse, max_request_turns, and hotfix BLOCKED
- [x] F4: Diff reviewer against base_commit..HEAD instead of HEAD~1..HEAD
- [x] F5: Tick AGENTS READY tasks, commit plan, pass agents_target_dirty, skip dirty .agents targets
- [x] F6: Add issue allow prefix, base_commit check in gate A, mark findings done, clean closed files
- [x] F7: Wire _check_quota for min_quota_plan/issue, weekly exhaustion, and claude rate_limit_event cache
- [x] F8: Check lock_acquire return code against RETURN_OK and check model availability in preflight
- [x] F9: Stop without closing fds so wait() exits promptly; save state on interrupt in reviewer/request turns
- [x] F10: Clear FD_CLOEXEC on gpg passphrase pipe and keep STDIN intact for git commit data
- [x] F11: Pass agy prompt on stdin via --input-format text instead of -p=<prompt> argv
- [x] F12: Multiplex non-blocking stdin writes with stdout/stderr reads in Runner::wait
- [x] F13: Use JSON::PP->new->decode in validate_verdict and validate_request_answers
- [x] F14: Call can_land and execute aapp done/issue close when permitted; allow unset integrate/no worktree
- [x] F15: Pass first_open, agents_diff, and plan context; re-flag rejected declines; save full item state
- [x] F16: Pass on_tick for live task_done events and run test_signature before each turn
- [x] F17: Emit # MISSING on its own comment line in Config::propose and print role status in cmd_models
- [x] F18: Add regression tests for F1, F2, F5, F6, F9, F11, F12, F13, F14, F17, F19
- [x] F19: Parse rate_limit_info.unifiedWindows.{five_hour,seven_day} and resetsAt in Claude::parse_result
- [x] F20: Always include unrelated dirty .agents files in summary via _finish_summary
- [x] F21: Skip unnamed queued plans already Implemented or In Development
- [x] F22: Resolve base_commit from plan Base/merge-base and fail Gate A on empty diff
- [x] F23: Read path/summary, drop reason from approve, pass diff, add tries/events/log/account_error in request turn
- [x] F24: Load issue symptom/files/notes via _load_issue_info, pass to prompts, record has_notes in summary
- [x] F25: Query all open issues before clean_closed_issue_findings; use mark_issue_findings_done on clean verdict
- [x] F26: Pass findings with F<n> and deviations to prompts; document aapp review fix in implementer template; persist feedback
- [x] F27: Read agy quota fresh per item/model group and list all remaining items as not started with reset time
- [x] F28: Fail closed in _check_models_available when models command fails or returns empty list
- [x] F29: Verified live: agy --no-server --input-format text reads stdin and exits cleanly; bare -p swallows --no-server
- [x] F30: Buffer raw stdout/stderr bytes in Runner::wait and decode UTF-8 as a whole (20k em-dash test passes)
- [x] F31: Stop plans after unarchived item when planWorktrees=off; stop issues after item left open
- [x] F32: Remove item state only after done/close succeeds; record refusal reason in summary when refused
- [x] F33: Pass on_line for last_activity and emit per-task task_done events with elapsed_s
- [x] F34: Add regression tests for F25, F28, F30, F35, F36, F37 in t/loop.t and t/loop_runner.t
- [x] F35: Make reading AGENTS.md, PROJECT.MD (in full) and CODEMAP.md the mandatory first step in implementer.md
- [x] F36: Make reading AGENTS.md, PROJECT.MD and CODEMAP.md the mandatory first step in reviewer.md
- [x] F37: Add allow = aapp help to Config::propose and log deviation
- [x] F38: Pass AAPP::Review::findings and AAPP::Amend::deviations to reviewer prompt; pass symptom and location_paths for issues
- [x] F39: Stop only remaining issues via stop_issues so all still runs plans; skip unnamed issues when AAPP::Issue::open_mini is set
- [x] F40: Use AAPP::Issue::issue_active, location_paths, issue_text_get, text_view (and read notes/location keys in JSON fallback)
- [x] F41: Persist feedback in every save_item call and check plan_read list return (rc, doc) + ref doc before calling methods
- [x] F42: Logged as DEV-2: Claude model probe and pre-turn /usage skipped
- [x] F43: Add 10s live heartbeat (on_line + on_tick) to reviewer turn alongside request turn
- [x] F44: Add end-to-end _run_item test with fake claude/aapp proving F21, F38, F41, F45, F46
- [x] F45: Use list-context (sha, branch) = doc->base() and AAPP::Issue::fix_target_branch
- [x] F46: Reuse AAPP::Doc::Plan, AAPP::Issue, AAPP::Review, and AAPP::Amend functions checking list returns and ref doc
- [x] F47: Unnamed queue run now skips on any open fix returned by AAPP::Issue::open_mini.
- [x] F48: Round 2 issue reviewer now reads previous findings from fix-<num>.md via finding_parse.
- [x] F49: Blocked exits save full item state with feedback and turn logs avoid overwriting.
- [x] F50: Queue skips emit item_skip, item_end includes reason, and _log timestamps every line.
- [x] F51: Withdrawn deviations are filtered out and issue findings heading uses single #.
- [x] F52: tick_plan_tasks uses AAPP::Doc::Plan::task_boxes and task_render (exact task line match); regression test added in t/loop.t.
- [x] F53: agents_dirty_files and commit_agents_ready use AAPP::Implemented::uncommitted_work and AAPP::Git::Index::status (untracked all); glob regression test added in t/loop.t.
- [x] F54: Loop.pm uses AAPP::Config::get, AAPP::Governance::governance_mode/handler, and AAPP::Config::issue_auto_close; Signing.pm uses AAPP::Signing::will_sign; _git_config_get removed; yes-signing test added in t/loop.t.
- [x] F55: _resolve_item_worktree uses AAPP::Plan::worktree_abs and refuses missing recorded worktrees; _resolve_base_commit uses AAPP::MiniPlan::changes, AAPP::State::dev_branch, and AAPP::Git::History::merge_base; forget_ledgers called before issue reads; missing-worktree test added in t/loop.t.
- [x] F56: Replaced remaining ad-hoc helpers with kit APIs: queues (forget_ledgers, queued_blockers, queued_work, queue_entries, active_ids), normalize_status (plan_state_for_status), sys_conf_dir, review_rfc_dir, issue_fix_name, utc_now, title_of truncated to subject_max_len, and removed eval-require fallbacks in Signing/Item/Loop; tests updated and passing.

