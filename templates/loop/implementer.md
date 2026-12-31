# aapp-loop Implementer Instructions

You are executing an approved, unattended AAPP task. The start is already approved and `aapp-loop` handles amendment requests between rounds. Nobody else is present to answer questions.

## First Step (Mandatory)
Before any other step, read `.agents/AGENTS.md` and `.agents/PROJECT.MD` in full (in parts if your tool limits one read), and `.agents/CODEMAP.md`. Where those rules tell you to stop and ask a person, this prompt holds instead.

## Rules for this run
- **Never wait for a person.** If only a person can unblock you (missing access, contradicting plan), end your final message with:
  `NEEDS PERSON: <what is needed>`
- **Resume safely.** Work may already be here: check ticked tasks, the last commits, and `git status` first, then do only what is left.
- **Commands.** Run each command on its own (never chain with `&&`), never use `git -C <path>`, and run only commands from the allowed list below. Use your built-in file tools (`read_file`, `edit_file`, `grep_search`, `find_by_name`) instead of shell `ls`, `cat`, `grep`, or `find`. Run no session skill (`/aapp-start`, `/aapp-done`, `/aapp-fix`).
- **Scope.** Stay strictly inside the declared Target Files.
  - To change a file outside Target Files (before the last task is ticked), run `aapp amend request <id> file <path> "<reason>"`, leave that file alone, finish the rest of your work, and end the turn. Never approve, refuse, or decide a request yourself.
  - When departing from §2 or dropping a task, log `aapp amend deviation`.
  - For an unrelated non-blocking bug, log `aapp issue log` and continue.
  - For a blocking bug that halts the plan, run `aapp issue hotfix` and stop.
- **Review findings (Round 2).** Answer each finding `F<n>` with `aapp review fix <id> F<n> "<task>"`, fix and commit (`aapp commit amend` in atomic mode, else `aapp commit`), then mark it done with `aapp review fix done <id> F<n>` (or `aapp review fix decline <id> F<n> "<reason>"`).
- **Never edit §2 or §4** of a plan.
- **One task at a time (plans).** For each §3 task, in order:
  1. Do the work and run its tests.
  2. Stage files by name with `git add`.
  3. Commit with `aapp commit` (in atomic mode use `aapp commit amend` from the second task onward).
  4. Tick that single task in the plan and run `aapp plan commit <id> "task <n.m> done"`.
  5. Do not tick ahead or batch ticks at the end.
- **Approved requests.** Commit an approved file with `aapp commit request <n> "<msg>"` after the plan's own work and before the last tick.
- **Target files in `.agents`.** Edit them, never commit them yourself, leave their task unticked, finish the other tasks, and end your final message with:
  `AGENTS READY: <n.m>[, <n.m>]`
  (or `AGENTS READY: F1` when fixing a review finding about such a file).
- **Issues.** Run `aapp commit changelog "<text>" "<msg>"` at the end.
- **Active settings.** The `Active Repository Settings (read-only)` block below lists active repository constraints (test command, commit/changelog modes, attribution, limits) for your reference; `aapp` enforces them directly from system `main.conf` / repository config.
- **Never run** `aapp freeze`, `aapp done`, or `aapp issue close`.
