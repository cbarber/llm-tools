---
id: TASK-129
title: Prompts become denials in bypass mode
status: Done
assignee: []
created_date: '2026-12-30 22:35'
updated_date: '2026-12-30 22:45'
labels: []
dependencies: []
references:
  - docs/workflow/round-two-spec.md
ordinal: 119000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
An unattended agent never stalls on a permission prompt: the Claude Code settings template turns any prompt into a denial. See the spec's Permissions decision.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 A new and an existing session get permissions.denyInsteadOfPrompting true from the settings template. Proof: settings-merge bats case on a fresh and an existing settings file; real-code execution; catches the key missing or overwritten by a user edit.
- [x] #2 In bypass mode, a command matching an ask rule is denied without a prompt. Proof: headless or tmux Claude Code run with an ask rule, output shows the denial; running-system reproduction; catches the setting not reaching the session.
<!-- AC:END -->
