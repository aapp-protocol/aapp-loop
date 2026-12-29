# 📥 Pickup & Brainstorming
*Dump your raw ideas, mobile notes, or late-night thoughts here. One entry per idea.*

<!-- AAPP-PROTOCOL:START v0.9.0 -->
<!-- DO NOT EDIT THIS BLOCK DIRECTLY - IT IS MANAGED BY AAPP INIT. PLACE CUSTOMIZATIONS OUTSIDE. -->
> **This is a queue, not a batch.** Nothing here is acted on until you name it: `/digest <idea>` takes **one** entry and works it into a new blueprint or an amendment to an existing plan. Bare `/digest` lists what is waiting and asks which one you want. Only the entry actually digested is removed — the rest stay put.
>
> **One line per idea:** `- [ ] <Date> : <Title> : <file> : <description>`. Title is at most `aapp.pickupTitleMax` characters (default 72); date is `YYYY-MM-DD`; optional file resolves under `.plans/pickup/` (or `sort/<category>/`); `aapp pickup commit` validates all 4 fields before committing.
<!-- AAPP-PROTOCOL:END -->

## 🆕 New Ideas / Prompt Inputs
- [ ] 2026-12-29 : Dedicated OS user and agent isolation :  : Run agents as a separate unprivileged user so signing keys, askpass helpers, and loop state/config cannot be read or modified by agents.
- [ ] 2026-12-29 : Installer and packaging script :  : Add an install script or Makefile target to place aapp-loop on PATH, install /etc/aapp/loop.conf root-owned (0644), and create /var/log/aapp-loop/.
- [ ] 2026-12-29 : Log rotation and retention :  : Rotate and prune events.jsonl and turns/*.log under <log-root>/<repo-id>/ while keeping state/<item-id>.json untouched for open resume cursors.
