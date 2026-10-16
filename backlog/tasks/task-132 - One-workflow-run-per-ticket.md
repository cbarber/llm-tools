---
id: TASK-132
title: One workflow run per ticket
status: To Do
assignee: []
created_date: '2026-12-30 22:35'
labels: []
dependencies:
  - TASK-131
references:
  - docs/workflow/round-two-spec.md
ordinal: 122000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Each ticket runs as one dynamic workflow run (implementer, one fresh review, bounded correction rounds) built from the role agents. A human gate or the ticket's completion ends the run and returns to the coordinator, which records the outcome; the work record stays the cursor between tickets. A repository can extend the run with saved project workflows, nested scripts, args, or its own agents and skills. The workflow docs say dynamic workflows are the execution mechanism and extension point. See the spec's Execution, Extension and Docs decisions.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A ticket's workflow run dispatches the implementer and reviewer role agents and returns their reports to the coordinator. Proof: headless Claude Code run of the workflow on a probe ticket; running-system reproduction; catches the script not using the role agents or losing reports.
- [ ] #2 An empty implementer result (the cap) dispatches a fresh implementer pointed at Git and the earlier report. Proof: probe run with a tiny maxTurns; running-system reproduction; catches a capped ticket ending as done.
- [ ] #3 A human gate or finished ticket ends the run and the coordinator records it. Proof: probe run producing a gate; running-system reproduction; catches the run continuing past a gate.
- [ ] #4 A repository-provided extra step runs in the ticket's workflow. Proof: probe run with a saved project workflow step; running-system reproduction; catches the extension point not being called.
- [ ] #5 The program design and decisions name dynamic workflows as the execution mechanism and extension point and no longer rule out a workflow framework. Proof: source reference; catches the docs contradicting the design.
<!-- AC:END -->
