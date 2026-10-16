---
id: TASK-135
title: The PR body directs the reviewer's focus
status: Done
assignee: []
created_date: '2026-12-30 22:35'
updated_date: '2026-12-31 00:44'
labels: []
dependencies: []
references:
  - docs/workflow/round-two-spec.md
ordinal: 125000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
The published PR opens with an Attention section (one line per decision or claim to check, pointing at its commit; No flags allowed) and a call-tree diff the agent draws, trimmed to the seams that changed. Each commit in the proof list carries door, blast radius and its safety fact. A diff-scoped mutation run is a proof item where the repository's language has a tool. See the spec's PR body and Mutation decisions.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 /mojo-implement's publish step writes the PR body in that order with those parts. Proof: source reference in the skill; catches the publish step keeping the old body.
- [x] #2 The reviewer or coordinator states door, blast radius and safety fact per commit, with the fact on the proof-level ladder. Proof: source reference in mojo-review or mojo-implement; catches commits without a safety fact.
- [x] #3 Mutation runs are named as a proof item only for languages with a diff-scoped tool. Proof: source reference; catches mutation being required where no tool applies.
<!-- AC:END -->
