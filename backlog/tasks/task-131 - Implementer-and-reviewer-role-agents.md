---
id: TASK-131
title: Implementer and reviewer role agents
status: Done
assignee: []
created_date: '2026-12-30 22:35'
updated_date: '2026-12-30 23:16'
labels: []
dependencies: []
references:
  - docs/workflow/round-two-spec.md
ordinal: 121000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Implementer and reviewer are agent definitions in this repository, installed the way the skills are. Each starts with its skills preloaded, the Skill tool blocked and a turn cap, with no fixed model or effort; /mojo-implement dispatches them by type, and an implementer stopped at its cap is continued by a fresh implementer from Git and its report. See the spec's Role agents and Turn cap decisions.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Entering the Claude Code shell installs both agent definitions where Claude Code finds them, and removes them when they leave the repo. Proof: install bats case like the skill install tests; real-code execution; catches agents missing or stale after an update.
- [x] #2 A dispatched role agent has its preloaded skill, no Skill tool and its turn cap. Proof: headless Claude Code run dispatching each agent type with a marker skill and a capped task; running-system reproduction; catches frontmatter not applying.
- [x] #3 /mojo-implement dispatches implementer and reviewer by agent type and continues a capped implementer with a fresh one. Proof: source reference in the skill plus a bun skill test of any shell block it adds; source reference; catches the coordinator still dispatching general-purpose agents.
<!-- AC:END -->
