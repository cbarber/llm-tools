---
id: TASK-134
title: Claude never auto-compacts the coordinator
status: Done
assignee: []
created_date: '2026-12-30 22:35'
updated_date: '2026-12-31 00:38'
labels: []
dependencies:
  - TASK-133
references:
  - docs/workflow/round-two-spec.md
ordinal: 124000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Only the mod compacts the coordinator, always after a handoff: automatic compaction is off for the coordinator, and the PreCompact handoff block and the margin below Claude Code's own threshold are removed. A compaction the mod did not start proceeds and /mojo-resume pauses on the missing handoff. See the spec's Compaction decision.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 The coordinator session runs with automatic compaction off and the mod's compaction still works. Proof: tmux session filled past autoCompactWindow, no auto compaction, then mod compaction; running-system reproduction; catches native compaction preempting the mod.
- [x] #2 The PreCompact handoff hook and its bookkeeping are removed, and a manual /compact proceeds unblocked. Proof: removal in source plus the settings bats suite; real-code execution; catches a lingering block that can stick the session at the limit.
- [x] #3 After a compaction without a current handoff, /mojo-resume pauses on the missing handoff. Proof: existing mojo-resume bun test; real-code execution; catches resume continuing blind.
<!-- AC:END -->
