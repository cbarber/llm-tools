---
id: TASK-137
title: Re-measure H4 to H6 from transcripts
status: To Do
assignee: []
created_date: '2026-12-30 22:35'
labels: []
dependencies:
  - TASK-132
  - TASK-134
references:
  - docs/workflow/round-two-spec.md
  - docs/workflow/evaluations/token-spend-2026-12-16.md
ordinal: 127000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Re-run the token-spend scripts over transcripts produced after the round-two changes and judge H4 (one review per ticket), H5 (idle-orchestrator rebuilds) and H6 (shell file reads) in a dated evaluation doc beside the token-spend evaluation. See the spec's Measurement decision.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 A dated evaluation doc reports H4-H6's figures from the scripts, with the transcript window. Proof: the doc and a re-run of the scripts; real-code execution; catches figures not re-derivable.
- [ ] #2 H4, H5 and H6 each get a verdict against their Confirmed if and Refuted if lines, or are marked undecided with the reason. Proof: source reference to the doc; catches a verdict without its criteria.
<!-- AC:END -->
