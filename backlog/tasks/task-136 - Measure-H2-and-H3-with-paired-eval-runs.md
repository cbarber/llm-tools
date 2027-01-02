---
id: TASK-136
title: Measure H2 and H3 with paired eval runs
status: To Do
assignee: []
created_date: '2026-12-30 22:35'
labels: []
dependencies:
  - TASK-131
  - TASK-132
references:
  - docs/workflow/round-two-spec.md
  - docs/workflow/evaluations/token-spend-2026-12-16.md
ordinal: 126000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Judge H2 (role agents with preloaded skills and Skill blocked) and H3 (implementer long tail) from paired eval runs on fixed tasks, old setup against new, several runs each. H3's arms are maxTurns with re-dispatch and an implementer autoCompactWindow, each against today's uncapped setup. The result is a dated evaluation doc beside the token-spend evaluation, judged by each hypothesis's Confirmed if and Refuted if lines. See the spec's Measurement decision.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A dated evaluation doc records each arm's pass rate and weighted cost per task over repeated runs, with the method. Proof: the doc plus the run outputs it cites; real-code execution; catches single-run noise taken as a result.
- [ ] #2 H2 and H3 each get a verdict against their Confirmed if and Refuted if lines, or are marked undecided with the reason. Proof: source reference to the doc; catches a verdict without its criteria.
<!-- AC:END -->
