# Spec: workflow round two

Builds on the [architecture](architecture.md), [decisions](decisions.md),
[program design](program-design.md) and the
[token-spend evaluation](evaluations/token-spend-2026-12-16.md). The
decisions below were settled with the human in a grilling session on
2026-12-27..30, after probing each Claude Code behaviour they rely on in
Claude Code 2.1.358.

## Problem Statement

The workflow works but costs too much and stalls in ways the human has to
notice. Implementers run hundreds of turns with contexts far past what they
need. Renewal depends on a Herdr socket transport and a PreCompact block
that can leave a session stuck at the context limit. A session the human
started outside `/mojo-implement` cannot pick up coordinated work: issuing
`/mojo-resume` there keeps it running instead of taking over. The human
reviews large PRs commit by commit with no indication of where to look.
And Claude Code has since added native mechanisms (agent definitions,
dynamic workflows, mods, auto-compaction controls) that replace parts of
the custom glue.

## Solution

Coordinated work runs as one dynamic workflow per ticket, built from role
agents defined in the repository, so each agent starts small and stops at
a known turn budget. A mod replaces the Herdr renewal transport: it
watches the coordinator's context and, once past a threshold and idle,
runs the handoff, compaction and resume itself, with Claude Code's own
automatic compaction turned off for the coordinator. `/mojo-implement`
started in any session takes the work over. The published PR opens with
an Attention section and a call-tree diff of the seams that changed, so
the human knows where to focus. Permission prompts that would stall
unattended work become denials. The evaluation's hypotheses H2-H6 are
measured against these changes.

## User Stories

1. As the human, I want `/mojo-implement` run in any session to take over the checkout's coordinated work, so that I am not tied to the session that started it.
2. As the human, I want the session that previously coordinated to stop being continued once another session takes over, so that two sessions never drive the same record.
3. As the human, I want `/mojo-resume` invoked outside a renewal to hand over to `/mojo-implement`, so that typing it in a running session does something sensible instead of nothing.
4. As the human, I want each ticket to run as one workflow run (implement, review, correction rounds), so that the coordinator's own context stays small across tickets.
5. As the human, I want a human gate or a finished ticket to end the run and return to the coordinator, so that gates stay deliberate stops.
6. As the human, I want the work record to remain the cursor between tickets, so that renewal and takeover resume from recorded state.
7. As the human, I want the per-ticket workflow to be extensible by a repository (for example an extra evidence or demo-recording step), so that other repositories can add steps without forking the workflow.
8. As the human, I want implementer and reviewer agents defined in this repository and installed like the skills, so that every repository using these tools gets the same roles.
9. As the human, I want role agents to preload the skills they need and have the Skill tool blocked, so that each agent starts without the full skill listing.
10. As the human, I want each role agent to carry a turn cap, so that a runaway implementer stops instead of running hundreds of turns.
11. As the human, I want an implementer stopped at its cap to be continued by a fresh implementer from Git and its report, so that the ticket still finishes.
12. As the human, I want no fixed model or effort on role agents, so that the session's choice applies.
13. As the human, I want a mod to detect when the coordinator's context passes a threshold, so that renewal needs no Herdr socket.
14. As the human, I want the mod to wait for the coordinator to be idle, then run the handoff, the compaction and the resume entry in that order, so that renewal never interrupts a turn.
15. As the human, I want the threshold to be one configurable value with a default of 150k tokens, so that one long turn's overshoot cannot reach the model's window.
16. As the human, I want Claude Code's automatic compaction off for the coordinator, so that only the mod compacts it and always after a handoff.
17. As the human, I want a compaction the mod did not start to proceed and leave `/mojo-resume` pausing on the missing handoff, so that no block can leave the session stuck at the context limit.
18. As the human, I want the mod also to continue the work while the record says continue, so that renewal and continuation have one owner.
19. As the human, I want the Herdr renewal transport and the PreCompact handoff block removed, so that the superseded mechanisms do not linger.
20. As the human, I want commands that would prompt for permission to be denied instead, so that an unattended agent never stalls on a prompt.
21. As the human reviewing a PR, I want it to open with an Attention section listing each decision or claim to check, pointing at its commit, so that I know where to focus.
22. As the human reviewing a PR, I want "No flags" to be a valid Attention section, so that the agent does not invent items to fill it.
23. As the human reviewing a PR, I want a call-tree diff, drawn by the agent and trimmed to the seams that changed, so that I see where new code joins existing code.
24. As the human reviewing a PR, I want each commit in the proof list to carry its door (one-way or two-way), blast radius and the one proven safety fact, so that I can read two-way doors with proven facts quickly.
25. As the human, I want a diff-scoped mutation run to be a proof item where the repository's language has a tool, so that tests are checked against changed lines deterministically.
26. As the human, I want H2 and H3 judged by paired eval runs (old setup against new, several runs each) on fixed tasks, so that a change's effect is separated from noise.
27. As the human, I want H3 to compare a turn cap with re-dispatch against an implementer auto-compact window, each against today's uncapped setup, so that the better stop is chosen on evidence.
28. As the human, I want H4-H6 re-measured from transcripts with the existing scripts, each in a dated evaluation doc whose criteria are the hypotheses' "Confirmed if" and "Refuted if" lines, so that the theory of the system keeps building.
29. As the human, I want the workflow docs to say dynamic workflows are the execution mechanism and the extension point, so that the docs no longer rule out a workflow framework.

## Implementation Decisions

- **Entry.** `/mojo-implement` records the invoking session as the coordinator whether or not it started the work; the mod continues only the recorded coordinator session. `/mojo-resume` is the post-renewal entry only; invoked when no renewal happened, it hands over to `/mojo-implement`.
- **Execution.** One dynamic workflow run per ticket: implementer, single fresh review, correction rounds bounded as today. A human gate or the ticket's completion ends the run; the coordinator reconciles the result, records it and starts the next ticket's run. Probed: `agent()` takes `agentType` from the same registry as the Agent tool, and the agent's `skills`, `disallowedTools`, `maxTurns` and `model` apply inside the workflow; a workflow survives the coordinator's `/compact`; resume works only in the same session.
- **Extension.** Repositories extend the per-ticket workflow through Claude Code's own mechanisms, probed to work: saved project workflows, nested workflow scripts, steps passed in `args`, and project agents and skills. The workflow script itself cannot read files.
- **Role agents.** Implementer and reviewer agent definitions live in this repository and install the way the skills do. Each preloads its skills, blocks the Skill tool and sets `maxTurns`; none fixes model or effort. Probed: preloaded skills' shell blocks run in bypass mode; frontmatter hooks cannot stop a subagent (PostToolUse block is feedback only), so the turn cap is the stop.
- **Turn cap.** Through the Agent tool, a capped agent returns a partial-result notice and can be continued; inside a workflow, `agent()` returns an empty string at the cap. The workflow treats an empty implementer result as capped and dispatches a fresh implementer pointed at Git and the earlier report.
- **Renewal.** A mod replaces the Herdr renewal transport. It reads the coordinator's context size from `session.measure`, which fires once per turn at turn end. Past the threshold (default 150k, configurable) it waits for the session to be idle, then runs `/mojo-handoff`, compaction and `/mojo-resume` with `$.command.run`, waiting for idle between them (a skill command resolves on submission, compaction on completion). It runs inside the agent sandbox and needs no Herdr socket. Probed end to end with automatic compaction off.
- **Compaction.** Automatic compaction is off for the coordinator (`autoCompactEnabled: false`); manual and mod-driven compaction still work. The PreCompact handoff block and its once-per-state bookkeeping are removed, as is the margin below Claude Code's own threshold. A compaction the mod did not start proceeds, and `/mojo-resume` pauses on the missing handoff as it does today.
- **Continuation.** The mod also continues approved work while the record says continue, so one place decides between renewal and continuation. The Stop hook that did so, with its renewal trigger and context-size reading, is removed.
- **Permissions.** `permissions.denyInsteadOfPrompting: true` in the Claude Code settings template, passed to each launch through `--settings` because Claude Code 2.1.358 ignores it in settings files. Probed: it turns a prompt into a denial in bypass mode.
- **PR body.** Opens with an Attention section (one line per decision or claim to check, pointing at its commit; "No flags" allowed), then a call-tree diff the agent draws in a `diff` block, trimmed to the seams that changed. Each commit in the proof list carries door, blast radius and its safety fact on the existing proof-level ladder. No risk tiers, no fixed count, no call-graph tool dependency.
- **Mutation.** A diff-scoped mutation run is a proof item only where the repository's language has a tool (cargo-mutants `--in-diff`, Stryker `--mutate` line ranges); none applies to this repository.
- **Measurement.** H2 and H3 by paired eval runs on fixed tasks; H3's arms are `maxTurns` with re-dispatch and an implementer `autoCompactWindow`, against today's uncapped setup. H4-H6 by the existing transcript scripts. Each measurement gets a dated evaluation doc beside the token-spend evaluation.
- **Docs.** The program design's statement ruling out an independent workflow framework, and the matching decisions, are rewritten to name dynamic workflows as the execution mechanism and extension point.
- **History.** Changes to text this branch introduced are fixups on the owning commit, per the implementer brief; at publish the branch is folded from its merge-base with main.

## Testing Decisions

- A good test drives the external behaviour a user or the coordinator sees (a skill's shell blocks, a hook's decision, a mod's commands in order), not internals.
- Seams, preferring existing ones:
  - Skills and the workflow script: the bun skill tests that run skills' shell blocks, as the existing mojo skill tests do.
  - Hooks and the settings template: the bats suites for the Claude Code scripts and settings merge.
  - The mod: an interactive Claude Code session in tmux with the mod loaded and a stand-in handoff skill, asserting the command order from hook dumps, as the probes did. Its proof level is running-system reproduction.
  - Role agents and the workflow: a headless Claude Code run of a probe workflow asserting agent type, preloaded skill, blocked tool and turn cap, as the probes did.
- Measurements are tested by their evaluation docs' criteria, not by CI.

## Out of Scope

- Tool-result clearing (not available in Claude Code 2.1.358).
- Risk tiers, auto-merge, and agent-injected fault testing as a general step.
- Changes to `/to-spec` and `/to-tickets`.
- OpenTelemetry export.
- Tracing or language-specific call-graph tools.

## Further Notes

- Whether idle compaction is off when automatic compaction is off was not probed; the mod path does not depend on it.
- `session.measure` reports at turn end, so a single long turn can overshoot the threshold; the default sits far below the coordinator's window for that reason.
