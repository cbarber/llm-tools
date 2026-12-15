---
name: to-tickets
description: Break a plan, spec, or the current conversation into a set of tracer-bullet tickets, each declaring its blocking edges, published to the configured tracker with their blocking edges.
disable-model-invocation: true
---

# To Tickets

Adapted from Matt Pocock's [`to-tickets`](https://github.com/mattpocock/skills/tree/main/skills/engineering/to-tickets)
skill for this repository's workflow.

Break a plan, spec, or conversation into a set of **tickets**: tracer-bullet vertical slices, each declaring the tickets that **block** it.

The issue tracker should have been provided to you. If not, ask the user for it and stop.

## Process

### 1. Gather context

Work from whatever is already in the conversation context. If the user passes a reference (a spec or design path, or an issue ID) as an argument, read it in full; fetch an issue with the tracker doc's operation.

### 2. Explore the codebase (optional)

If you have not already explored the codebase, do so to understand the current state of the code. Ticket titles and descriptions should use the project's domain glossary vocabulary, and respect ADRs in the area you're touching.

Look for opportunities to prefactor the code to make the implementation easier. "Make the change easy, then make the easy change."

### 3. Draft vertical slices

Break the work into **tracer bullet** tickets.

<vertical-slice-rules>

- Each slice cuts a narrow but COMPLETE path through every layer (schema, API, UI, tests): vertical, NOT a horizontal slice of one layer
- A completed slice is demoable or verifiable on its own
- Each slice is sized to fit in a single fresh context window
- Any prefactoring should be done first

</vertical-slice-rules>

Give each ticket its **blocking edges**: the other tickets that must complete before it can start. A ticket with no blockers can start immediately.

**Wide refactors are the exception to vertical slicing.** A **wide refactor** is one mechanical change (rename a column, retype a shared symbol) whose **blast radius** fans across the whole codebase, so a single edit breaks thousands of call sites at once and no vertical slice can land green. Don't force it into a tracer bullet; sequence it as **expand–contract**. First expand: add the new form beside the old so nothing breaks. Then migrate the call sites over in batches sized by blast radius (per package, per directory), each batch its own ticket blocked by the expand, keeping CI green batch to batch because the old form still exists. Finally contract: delete the old form once no caller remains, in a ticket blocked by every migrate batch. When even the batches can't stay green alone, keep the sequence but let them share an integration branch that all block a final integrate-and-verify ticket; green is promised only there.

### 4. Quiz the user

Present the proposed breakdown as a numbered list in the order the tickets will run, blockers first. For each ticket, show:

- **Title**: short descriptive name
- **Blocked by**: which other tickets (if any) must complete first
- **What it delivers**: the end-to-end behaviour this ticket makes work

Ask the user:

- Does the granularity feel right? (too coarse / too fine)
- Are the blocking edges correct: does each ticket only depend on tickets that genuinely gate it?
- Should any tickets be merged or split further?

Iterate until the user approves the breakdown.

### 5. Publish the tickets to the configured tracker

Publish the approved tickets with the tracker doc's operations, one issue per ticket, in dependency order (blockers first) so each ticket's blocking edges can reference real identifiers.

- **Title**: the ticket title.
- **Description**: what to build, the end-to-end behaviour this ticket makes work from the user's perspective, not layer-by-layer implementation. It states the observation; a cause below real-code execution appears only as a labelled hypothesis with its proof level (mojo-review's _Figures and causes are claims_).
- **Acceptance criteria**: each criterion, as the tracker records them.
- **Proof**: with each criterion, the evidence that would show it, the proof level (assertion, source reference, failure-path exclusion, real-code execution, running-system reproduction), and the failure that level catches, in the criterion's text where the tracker has no field for it. Choose the lowest level that catches the failure that matters.
- **Blocked by**: each blocking ticket, through the tracker's native blocking relationship where it has one, otherwise in the ticket's "Blocked by"; omit for a ticket that can start immediately.
- **References**: the spec and the approved design, so the ticket points to them instead of restating them.
- **Parent**: if the source was an existing issue, make each ticket its sub-issue (tracker doc's operation).

Tickets run **sequentially** in the approved order, not as a concurrent frontier: one ticket reaches its reviewed result before the next begins, and the next is the first in that order whose blockers are all done.

Do NOT close or modify any parent issue.

When the tracker keeps tickets in the repository, commit the new tickets together in one commit, as the tracker doc says.

In the description and criteria, avoid specific file paths or code snippets: they go stale fast. Exception: if a prototype produced a snippet that encodes a decision more precisely than prose can (state machine, reducer, schema, type shape), inline it and note briefly that it came from a prototype. Trim to the decision-rich parts, not a working demo, just the important bits.

### 6. Hand the approved tickets to the coordinator

Invoke the `mojo-implement` skill, giving it the published ticket IDs in the approved order and the spec and approved design paths. The coordinator records them as the approved ticket set and runs them; do not write its work record or start implementing yourself.
