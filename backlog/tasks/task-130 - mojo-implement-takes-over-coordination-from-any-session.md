---
id: TASK-130
title: /mojo-implement takes over coordination from any session
status: Done
assignee: []
created_date: '2026-12-30 22:35'
updated_date: '2026-12-30 23:03'
labels: []
dependencies: []
references:
  - docs/workflow/round-two-spec.md
ordinal: 120000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The human can run /mojo-implement in any session and that session becomes the checkout's coordinator; the previous coordinator stops being continued. /mojo-resume invoked when no renewal happened hands over to /mojo-implement instead of continuing nothing. See the spec's Entry decision.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Invoking /mojo-implement records the invoking session as coordinator for an existing record. Proof: bun skill test running the skill's shell blocks against a record naming another session; real-code execution; catches the old session staying coordinator.
- [x] #2 After takeover the Stop hook continues the new session and lets the old one stop. Proof: stop-continue bats cases for both session ids; real-code execution; catches two sessions driving one record.
- [x] #3 /mojo-resume without a renewal hands over to /mojo-implement. Proof: bun skill test of mojo-resume's shell blocks with a record and no renewal marker; real-code execution; catches resume continuing silently or pausing.
<!-- AC:END -->
