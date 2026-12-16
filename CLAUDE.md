# PwrAgent - module directives

This file is the entrypoint. Always-on rules live in `AGENT-core.md` (the only
directive text resident in every request); everything else lives in `skills/`,
loaded on demand. Each skill announces its own triggers, so no topic→skill map
lives here.

## Adding a directive here

Put it in `AGENT-core.md` only if it is needed on essentially every request.
Anything else belongs in a skill: core text costs tokens in every message, while
a skill costs only its `description:` until it is loaded.

A skill's `description:` is the whole routing mechanism - all that stays
resident - so it must say *when* to read the skill, what it covers, and what it
is not for.

## Keep work out of this file

See the personal/work rule in the parent `CLAUDE.md`. Use a personal module
(PwrBuild, PwrHass, PwrPrusa, PwrSearch) or a neutral placeholder in examples.

---
*Last garbage-collected: 2026-10-18*
