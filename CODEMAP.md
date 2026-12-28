# 🗺️ Code Map & Interface Registry

> **Rule for All Agents:** Before creating a new file, function, utility, or wrapper class, you MUST scan this map. If a module exists that covers the use case, you must extend or import it. Do NOT reinvent existing abstractions or add redundant wrappers.
>
> **The Callable Contract Standard:** For each component, record the callable contract so an agent can call, import, or test it without reading the source. Document the pattern fitting your system architecture:
> - **General Programming (Libraries / APIs / Services):** Record exported functions/classes, argument/return types, thrown errors, and state/database/network side effects.
> - **System & CLI Architecture (CLIs / Scripts / Daemons):** Record invocation forms (args, stdin), outputs (stdout, stderr), exit codes, environment variables read, and files/buffers touched.

---

## 🏗️ 1. Core Modules & Owners
No module exists yet. The plan that adds one records its contract here.

---

## 🛑 2. Shared Utilities (Look Here First)
No shared utility exists yet. Check the kit's modules and the Perl core modules before writing one.

---

## 🚦 3. Interface Contracts & Architectural Invariants
* **Error Handling:** Fail closed, bare `eval` blocks; see `.agents/PROJECT.MD` §4.
* **State Management:** The state of a plan or an issue is the target repository's `.plans`, read through the kit. The loop's own files are local, in `.plans/pickup/scratch/loop/`, and never committed.
* **Boundary Invariants:** The kit's code is loaded, never copied or changed. The kit's verbs run as `aapp` subprocesses.
