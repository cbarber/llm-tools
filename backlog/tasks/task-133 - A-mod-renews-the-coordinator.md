---
id: TASK-133
title: A mod renews the coordinator
status: Done
assignee: []
created_date: '2026-12-30 22:35'
updated_date: '2026-12-31 00:00'
labels: []
dependencies: []
references:
  - docs/workflow/round-two-spec.md
ordinal: 123000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
A mod watches the coordinator's context; past a configurable threshold (default 150k) it waits for the session to be idle, then runs the handoff, compaction and resume entry in order, so renewal needs no Herdr socket. The Herdr renewal transport and the Stop hook's renewal trigger are removed; the Stop hook only continues approved work. See the spec's Renewal and Stop hook decisions.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Past the threshold and idle, the mod runs /mojo-handoff, then compaction, then /mojo-resume, each after the previous finishes. Proof: interactive tmux Claude Code session with the mod and stand-in skills, order from hook dumps; running-system reproduction; catches overlapping commands or compaction before the handoff.
- [x] #2 The threshold is configurable and defaults to 150k. Proof: same session with a lowered threshold; running-system reproduction; catches a hard-coded threshold.
- [x] #3 Below the threshold, or with the record not in continue, nothing is run. Proof: same session below the threshold and with a gated record; running-system reproduction; catches renewal of idle or gated work.
- [x] #4 Herdr renewal and the Stop hook's renewal path are gone and the Stop hook still continues approved work. Proof: stop-continue bats suite and the removal in source; real-code execution; catches continuation regressing with the removal.
<!-- AC:END -->
