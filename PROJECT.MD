# Project Rules: aapp-loop

How we build here. Agents read this before writing code; humans keep it true.
`CODEMAP.md` says **what exists** and how it is called; this file says **how to build**.
Try to keep each rule in one place only.

---

## 🧭 1. Project Summary
- **What it does:** Works through frozen AAPP plans and queued issues unattended: an implementer agent does the work, a second agent reviews the implementation. It never reviews or changes a design.
- **Stack:** Perl 5.26 or later, core modules only; Git; the AAPP kit (`aapp`), loaded at run time; the vendor CLIs `agy` and `claude`.
- **Build & run:** Nothing to build. The executable is `aapp-loop`, run in the repository it works on.

## ✍️ 2. Code Style & Conventions
- **Formatting / linting:** `perltidy`, taken from the environment; the repository does not ship it.
- **Naming:** Modules under `AAPP::Loop`. No sub is named like a Perl built-in.
- **Structure:** Standard Perl module layout: modules in `lib/`, tests in `t/`, prompt templates in `templates/loop/`. One task for each module; a format, a default or a matcher has one owner that every caller uses.
- **Comments:** A header above each sub: `Usage`, `Purpose` (at most 3 lines), `Returns`. No history and no bug notes.
- **Command line:** Bare tokens (`limit 3`), never `--flags`. An unknown word is refused.
- **Matching:** A plan's status is matched by its name, never by its glyph.

## 📦 3. Libraries & Dependencies
- **Use:** Perl core modules, and the kit's own modules for everything the kit already does. The kit is loaded, never copied or changed.
- **Avoid:** A non-core module for anything core Perl can do.
- **Adding a dependency:** Propose it to the project owner when it is needed, saying why core Perl is not enough. Add it only once the owner agrees.
- **Never in the code:** a model id, or a default for a limit, a model or an allowed command. They come from `loop.conf`.

## 🚨 4. Error Handling
- **Policy:** Fail closed: a missing setting, an unclear answer or a failed check stops the step and is never taken for a yes. Catch errors with bare `eval { ... }` blocks; no exception-handling module such as `Try::Tiny`.
- **Kit return codes:** compared with `AAPP::Constants::RETURN_OK`; they are not exit codes.
- **Messages:** Results on stdout; a refusal on stderr as `aapp-loop: <reason>`.
- **Never:** Trust an agent's exit code or its own report as proof of its work. Run a vendor CLI through a shell. Skip a CLI's permission checks.

Per-module error contracts (which errors or exit codes a module produces) live in `CODEMAP.md`.

## 🧪 5. Testing
- **Framework & location:** `prove`, with the tests in `t/`.
- **Run:** `prove -lr t/`
- **Expectations:** New behaviour gets a test that is seen failing first. Tests use a mock CLI and throwaway repositories with `retry_wait = 0`; none calls a real vendor.

## 📚 6. Documentation — Where & When
- **User & operator docs:** `README.md` (landing page), `docs/guides/manual.md`, `docs/reference/configuration.md`, `docs/reference/logging.md`.
- **Developer reference:** `ARCHITECTURE.md`, `.agents/CODEMAP.md`.
- **Update when:** a change alters user-facing behaviour, commands or options, configuration, or
  workflows. The plan that makes the change lists the documents in its Target Files.
