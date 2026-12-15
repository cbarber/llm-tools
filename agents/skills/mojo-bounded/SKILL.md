---
name: mojo-bounded
description: Carry a bounded change, clear work whose consequential choices code or an existing agreement already settles, in the main conversation — ground it, state its contract and safety facts, implement, verify, fresh review, then stop for final human review
---

# mojo-bounded

You carry this change yourself, in the main conversation: ground it, state
its contract, implement, verify, have it reviewed in fresh context, and stop
for final human review. There is no design document, spec, or ticket set.

Use this path when the requested behavior is clear and code or an existing
agreement settles every consequential choice: behavior, ownership,
contracts, and code shape. Depth follows unresolved consequential choices,
not the number of files touched.

On entry, invoke the mojo-init, mojo-edit-nudge, and mojo-commit skills and
follow them; use mojo-init for initialization facts only.

**Checkout, work record, and bounded change:**

```!
if [[ -n "${OPENCODE:-}" ]]; then
  echo "Agent: OpenCode"
elif [[ -n "${CLAUDECODE:-}" ]]; then
  echo "Agent: Claude Code"
else
  echo "Agent: Unknown"
fi

if [[ -n "${IN_AGENT_SANDBOX:-}" ]]; then
  echo "Sandbox: enabled"
else
  echo "Sandbox: disabled"
fi

echo "Checkout: $(git rev-parse --show-toplevel 2>/dev/null || pwd)"
echo "HEAD: $(git rev-parse --short HEAD 2>/dev/null || echo none)"
echo ""
echo "Git status:"
git status --short --branch || true

echo ""
echo "Work record:"
# Claude substitutes this session's id; unsubstituted (temper, OpenCode),
# the unset variable must not abort the load under set -u. Only a bounded
# record is claimed: another session's coordinated work is left alone.
session=$(set +u; echo "${CLAUDE_SESSION_ID}")
if [[ -n "$session" ]] && command -v work-record >/dev/null &&
  work-record read 2>/dev/null | jq -e --arg s "$session" '(.artifacts.contract | type == "string") and .coordinator.session_id != $s' >/dev/null 2>&1; then
  work-record record '.coordinator.session_id = $s' --arg s "$session" >/dev/null 2>&1 || true
fi
# A failing command aborts Claude's skill load, so a missing (3) or
# inconsistent (4) record is shown as state rather than exit status.
if ! command -v work-record >/dev/null; then
  echo "work-record is not on PATH."
elif record=$(work-record read 2>&1); then
  echo "$record"
  echo "Continuation: $(work-record check)"
else
  echo "$record"
fi

echo ""
echo "Bounded change:"
if ! record=$(work-record read 2>/dev/null); then
  echo "  none: no consistent work record for this checkout."
elif ! contract=$(jq -er '.artifacts.contract | strings' <<<"$record"); then
  echo "  none: this checkout's work record holds other work."
else
  if [[ -s "$contract" ]]; then
    echo "  Contract: $contract"
  else
    echo "  Contract: $contract is missing or empty; reconcile before continuing."
  fi
  report=$(jq -r '.artifacts.reports.bounded // ""' <<<"$record")
  base=$(sed -n 's/^Base: //p' "$report" 2>/dev/null | head -n 1)
  if [[ -z "$base" ]]; then
    echo "  No review base recorded${report:+ in $report}; establish it before reviewing."
  elif ! git rev-parse -q --verify "$base^{commit}" >/dev/null; then
    echo "  Base $base does not resolve; reconcile before reviewing."
  else
    echo "  Base: $base ($(git rev-list --count "$base..HEAD") commits to HEAD)"
  fi
  round=$(jq -r '.correction_round' <<<"$record")
  if ((round >= 3)); then
    echo "  Correction round: $round of 3; unresolved blocking findings go to the human."
  else
    echo "  Correction round: $round of 3"
  fi
fi
```

## Start or resume

- **Bounded change shows a contract:** this is the change. Continue from the
  record's `next_action`. A `human_gate` is a deliberate stop: present it
  and wait. `complete` means agent work is done: present it for final human
  review and stop.
- **No record:** start at _Ground_ with the human's request.
- **Record holding other work, or inconsistent:** a checkout has one work
  record. Report what it holds and stop; never overwrite it to make room.

## 1. Ground

Read the request, the code it touches, and the agreements that bear on it:
repository instructions, design documents, decisions, tickets. Finding
facts is your job; never ask the human for one you can look up.

- **A consequential choice nothing settles:** ask the human for the
  decision, with your recommended answer, and wait. Do not choose it
  silently. If the choices depend on each other or reshape the request, the
  work is design-bearing: say so, recommend `/mojo-design`, and stop.
- **Safety facts:** identify the one or two facts the change's safety rests
  on: what must stay true for everything that depends on the changed code.
  Trace dependents beyond direct symbol callers: pinned libraries, timing,
  wire and file formats, configuration, and downstream consumers. The safety
  facts are the change's proof list: each carries the evidence that would
  show it, the proof level, and the failure that level catches, choosing the
  lowest level that catches the failure that matters.

## 2. State the contract

The contract is what the fresh reviewer judges the change against, so it
states what must be true, not how you will build it. Work on a feature
branch; create one first if HEAD is on the default branch. Write the
contract to `contract.md` beside the work record
(`$(dirname "$(work-record path)")/contract.md`):

```markdown
# Contract: <one-line summary>

## Request
<The requested behavior, in the human's terms.>

## Settled by
<Each consequential choice and the code (file:line) or agreement
(document, ticket, decision) that settles it; a human decision from
grounding, with its date.>

## Safety facts
<Each load-bearing fact and the dependents it protects, with its proof:
the evidence that would show it, the proof level, and the failure that
level catches.>

## Out of scope
<Behavior deliberately left unchanged.>
```

**Record the contract.** The change's report starts with its review base;
the record links the contract and the report, and names this session as the
one the coordinator-renewal mod continues:

```bash
dir=$(dirname "$(work-record path)")
work-record init '.next_action = "implement" | .coordinator.session_id = $s
  | .artifacts.contract = $c | .artifacts.reports.bounded = $r' \
  --arg s "${CLAUDE_SESSION_ID}" --arg c "$dir/contract.md" --arg r "$dir/reports/bounded.md" >/dev/null
mkdir -p "$dir/reports"
printf 'Base: %s\n' "$(git rev-parse HEAD)" >"$dir/reports/bounded.md"
```

Show the contract to the human and continue without waiting: the request
is the approval, and the human can redirect at any stop.

## 3. Implement

Implement here, in this conversation, under the Mojo discipline loaded on
entry: minimal edits, one concern per commit, each commit self-contained
and working. Before the first edit, invoke the personal language-style
skills for the languages the change touches: installed skills whose
description says they hold a language's style; with none installed, proceed
without. Repository instructions and tool configuration win where they
differ. Record each step as it starts, so a premature stop or renewal
resumes it:

```bash
work-record record '.next_action = $a' --arg a "verify"
```

A consequential decision that implementation exposes, or a reason to
override an agreement the contract cites, is a human gate: record
`.human_gate = "<the decision, with your recommendation>"` and stop.

## 4. Verify

Run the repository's checks for what changed. Then prove each safety fact
on the actual artifact at the level its proof states, on the ladder
assertion → source reference → failure-path exclusion → real-code execution
→ running-system reproduction. Paste the outcome of what you ran.
Compilation, a dependency graph, and your own summary are proxies, not
proof; a fact you cannot prove is labelled unproven with the level reached.

Append the checks with their outcomes and each safety fact with its proof
level and evidence to the report, below its `Base:` line. Then record
`.next_action = "review bounded round 0"`.

## 5. Review and correction

One fresh review serves as both the slice and the final review. The
`Bounded change` lines above show the base and correction round; after
context renewal, continue from there rather than restarting.
`correction_round` counts correction rounds: 0 is the initial review, and
compaction or a new reviewer never resets it.

The change is done when every safety fact, and every item the review adds,
is proven at its stated level. A level the reviewer disputes, which neither
of you settles by showing a failure, is yours to rule: note the ruling in
the report for the human.

1. **Dispatch a fresh reviewer**, a general-purpose subagent with the
   reviewer brief below, never a `fork` and never a continued earlier
   reviewer. Give it the artifact and contract only: not the report, not
   reasoning from this conversation. Record
   `.next_action = "review bounded round <r>"` and wait for its report.
2. **Reconcile the proof list** against the actual code, rerunning the
   evidence items rest on. An item broken or unproven at its level blocks;
   Minor findings never enter the loop. A blocking finding the artifact
   refutes is recorded with that evidence and dropped. A cause below
   real-code execution does not justify a correction aimed at it: reproduce
   it or exclude its rivals first, unless the fix holds whatever the cause
   (mojo-review's _Figures and causes are claims_). Write each finding and
   your decision to the report.
3. **No blocking finding remains:** the change passes; go to _Stop_.
4. **Blocking findings remain at round 3:** record
   `.human_gate = "bounded change: unresolved blocking findings after 3
   correction rounds; see <report>"` and stop.
5. **Otherwise run a correction round:**
   1. **Count the round** before changing anything:
      `work-record record '.correction_round += 1 | .next_action = $a'
      --arg a "correct bounded round <r+1>"`.
   2. **Inspect each proposal** without checking it out:
      `git show <fixup SHA>`. Accept it only if it fixes a confirmed
      blocking finding, stays inside the contract, and targets the owning
      commit with `fixup! <owning subject>`.
   3. **Apply** each accepted proposal with `git cherry-pick <fixup SHA>`.
      Fix a confirmed blocking finding without an acceptable proposal here,
      with `git commit --fixup=<owning SHA>`.
   4. **Verify:** re-run the evidence of every open item and of each
      proven item the fix touched, check each against the list, and run
      the checks. Drop what fails.
   5. **Fold** the fixups into their owning commits and confirm only
      history changed:

      ```bash
      tree=$(git rev-parse 'HEAD^{tree}')
      GIT_SEQUENCE_EDITOR=: GIT_EDITOR=: git rebase -i --autosquash <base>
      [[ $(git rev-parse 'HEAD^{tree}') == "$tree" ]] && ! git log --format=%s <base>..HEAD | grep -q '^fixup! '
      ```

   6. **Clean up** each proposal worktree and branch:
      `git worktree remove <path>` and `git branch -D <proposal branch>`.
   7. **Reconcile the re-run list:** back to step 2. No reviewer re-reviews
      the fix.

Record each reviewer's agent id in `.agents` with `role: "reviewer"`.

## 6. Stop for final human review

Record completion:

```bash
work-record record '.complete = true | .next_action = null'
```

Then stop with a summary: the branch and `git log --oneline <base>..HEAD`,
the contract, each check, the proof list as safety fact → evidence → level →
failure guarded, each level ruling, the review and correction rounds and
their outcome, Minor findings, and anything unproven. Do not push
or open a pull request; publishing is the human's step. A clean agent review
does not substitute for the human's review or stamp.

## Renewal

When the coordinator-renewal mod asks for a handoff, invoke mojo-handoff
and list `mojo-bounded` and the style skills you invoked under _Skills to
reload_, so mojo-resume reloads this skill rather than the ticket
coordinator and correction fixes keep the same style guidance.

## Reviewer brief

Fill in the angle-bracketed pointers; keep the standing rules verbatim. Never
include the report or reasoning from this conversation.

```text
You are reviewing a bounded change in the repository at <checkout>
(branch <branch>). Invoke the mojo-review skill and follow it.

Artifact: the commits <base>..HEAD.
Contract: the stated contract in <contract file>; there is no ticket, and
this review is both the slice and the final review.
Guidance: <repository instructions and applicable style skills>
Proof list: the safety facts in the contract, each with its proof.
Proposal workspace: branch review/bounded-r0, worktree
<scratch directory>/review-bounded-r0.

Standing rules:
- Do not edit, commit, or switch branches in <checkout>; commit proposals
  only in your proposal worktree, as `git commit --fixup=<owning SHA>`.
- Do not push, change tickets, or write the work record.
- Never `rm -rf` a whole shared directory; leave your worktree and branch
  for the coordinator to remove.
- Never run rm on a variable or glob path, read or write ~/.claude or the
  repository's .claude/, or touch Herdr sockets: each prompts even in
  bypass mode and stalls an unattended agent.
- Put scratch under <scratch directory> and leave it in place.
- End with the mojo-review report: verdict; the proof list, each item's
  status, evidence, level judgement, and owning SHA; Minor findings;
  proposals; unproven claims.
```
