---
name: mojo-design
description: Run the design phase for design-bearing work, settling product, system, and program design in question-frontier rounds, each stage approved by the human and recorded in a design document that /to-spec builds on.
disable-model-invocation: true
---

# Mojo Design

Adapted from Matt Pocock's [`grilling`](https://github.com/mattpocock/skills/tree/main/skills/productivity/grilling)
skill for this repository's workflow, with Dex Horthy's product-first, system, and program design stages.

Use this for design-bearing work: implementation would otherwise choose consequential behavior, ownership, contracts, or code shape. Ground the problem and the codebase first. If grounding shows that code or an existing agreement already settles the consequential choices, the work is bounded: say so, point the user to `/mojo-bounded`, and stop rather than produce a design document.

## Stages

Work three stages in order, each closed by its own human approval: product review, system design approval, then program design approval. Each settles only the decisions still unresolved at its level, so a stage with little unresolved stays short.

1. **Product.** Settle what and why; defer how to the later stages. Agree the problem and the evidence that will show it solved before discussing the solution. Then agree the solution from the user's perspective. Out of scope means specific alternatives ruled out, each with its reason.
2. **System.** Settle the architecture: which component owns each responsibility, how components interact, and the contracts between them.
3. **Program.** Settle the code shape: module and file responsibilities, interface contracts and signatures, call trees through the change, and the testing seams. Prefer existing seams, the highest seam possible, and as few as possible.

Make each decision reviewable with only the views it needs: mockups, contracts, component or call trees, signatures, pseudocode, or file responsibilities. Do not specify every implementation detail or freeze illustrative sketches; implementers fill in details left open. Do not write a structure outline or phase plan: `/to-spec` and `/to-tickets` decompose the approved design.

## Design document

Record the design in one Markdown document with Product, System, and Program sections. Agree its path in the first round; recommend `docs/design/<topic>/design.md` unless the repository keeps design documents elsewhere. Patch a section only once its decision is resolved. Keep the document coherent: rewrite the affected section instead of appending a decision log or transcript. Note the details deliberately left open to implementation.

## Rounds

Within each stage, interview the user relentlessly until you reach a shared understanding. Map this as a **design tree**: every decision branches into the decisions that hang off it.

Work the tree in **rounds**. The **frontier** is every decision whose prerequisites are already settled: the questions you can ask _now_ without guessing at answers you haven't heard yet. Ask the whole frontier in one round: number each question and give your recommended answer. Then wait for the user's answers before the next round.

Format a round like so:

<!-- markdownlint-disable-next-line MD040 -->
```
❓ **Q1** - **<question title>**: <question body, might be multiple paragraphs, including multiple choices>

➡️ <your recommended answer>

---

❓ **Q2** - **<question title>**: <question body, might be multiple paragraphs, including multiple choices>

➡️ <your recommended answer>
```

Word each question so "yes" accepts your recommended answer.

Each round the user answers reshapes the tree: settled decisions push the frontier outward and unblock questions that depended on them. Recompute the frontier and ask the next round. A question whose answer depends on another question still open in this round belongs to a _later_ round, not this one.

Finding _facts_ is your job, never the user's. When a frontier question needs a fact from the environment (filesystem, tools, etc.), dispatch a sub-agent with a fresh context window to find it; don't ask the user for anything you could look up yourself. Don't block on it: a running exploration is an unsettled prerequisite, so only the questions downstream of it wait for the sub-agent to report; ask the rest of the frontier now. The _decisions_ are the user's: put each to them and wait. Keep a question open until the user clearly decides it.

A stage is done when its frontier is empty: every branch of its design tree visited, nothing left silently assumed. Then ask for the stage's approval.

## Approval gates

When a stage's frontier is empty, present its section of the design document and ask the user to approve it. Then stop and wait for the answer. Answers to questions are not approval, and neither is silence or a context renewal: only the user's explicit approval of that section is. If they ask for changes, revise the section and ask again. Do not open the next stage before its predecessor is approved.

On approval, write the approval at the top of the section: `Approved by <user> on <date>.`, with any conditions attached. Commit the design document with the recorded approval.

A later change to an approved section, from new facts or the user's request, reopens that section and any later section that rests on the changed decision: replace each one's approval line with `Reopened on <date>: <reason>.` before changing it. Present the changed decision and its consequences, review the whole section when its relationships change, and obtain approval again before writing a new approval line. Unaffected approvals remain valid.

## Hand off to the spec

When the program design is approved, give the user the design document's path and stop. The user invokes `/to-spec` next; it builds the spec on the approved design and writes it beside the document. Do not invoke `/to-spec` yourself or start implementing.
