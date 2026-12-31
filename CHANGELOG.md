# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [Unreleased]

### Added
- Add idempotent installer script for users, sudoers, loop.conf, binary, and log dir (`P-5`)
- Isolate agent CLI turns under a dedicated OS user with a narrow local signing helper (`P-4`)
- Add reusable live-trial setup and cleanup helper script (`P-2`)
- `aapp-loop`, which works through frozen plans and queued issues unattended: an implementer agent, then an implementation review by a second agent, at most two rounds each (`P-1`)
- Initial project architecture and foundation.

### Changed
- Split README.md into a concise landing page and layered docs under docs/guides/ and docs/reference/ (`P-7`)
- Verify .git/config SHA-256 across agent turns, run Gate A tests as agent_user, snapshot kit settings at run start, and surface active settings in the implementer prompt (`P-6`)
- Move runtime logs outside the repo and support 3-tier loop.conf lookup (`P-3`)

### Fixed
- A run stopped early by low quota or a pause exits 75 instead of 0, and run_end records the reason (`P-8`)
- sign-client and SignProxy ignore SIGPIPE and sign-client reads proxy error responses after EPIPE on small-buffer Unix sockets (`#4`)
- Runner::wait() and stop() return 128 + signal instead of 0 when a child is terminated by a signal (`#5`)
- scripts/install reports existing aapp group membership so dry-run and t/installer.t pass on already-installed hosts (`#3`)
- scripts/install calls AAPP::Loop::OS::detect() to eliminate the Perl used-only-once warning (`#2`)
- README.md adds a per-repo loop.conf example documenting [commands].allow_extra and partial overrides (`#1`)

### Deprecated

### Removed

### Security
