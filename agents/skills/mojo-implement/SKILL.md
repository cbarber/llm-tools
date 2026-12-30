---
name: mojo-implement
description: Coordinate an approved ticket breakdown — one ticket at a time, each as one workflow run of a fresh implementer and one fresh review, done when every criterion is proven at its stated proof level, reconciled and recorded
---

# mojo-implement

You coordinate the approved tickets for this checkout. You do not implement
them yourself: each ticket runs as one dynamic workflow run, in which a fresh
implementer does the work and a fresh reviewer reviews it; you reconcile the
run's reports against Git and the issue tracker, record the outcome, and only
then advance. One ticket reaches its reviewed result
before the next begins, and the combined proof list is re-run at the
integrated result before you stop.

Coordination begins only after the human approved the ticket breakdown.
`/to-spec` and `/to-tickets` are user-invoked; never run them to manufacture a
ticket set.

On entry, invoke the mojo-init skill for initialization facts.

**Checkout, work record, and approved tickets:**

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
# Claude substitutes this session's id, which compaction keeps; recording
# it only when it differs keeps a reload from staling a current handoff.
# Unsubstituted (temper, OpenCode), the unset variable must not abort
# the load under set -u.
session=$(set +u; echo "${CLAUDE_SESSION_ID}")
if [[ -n "$session" ]] && command -v work-record >/dev/null &&
  work-record read 2>/dev/null | jq -e --arg s "$session" '.coordinator.session_id != $s' >/dev/null 2>&1; then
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
echo "Approved tickets, in approved order:"
if ! record=$(work-record read 2>/dev/null); then
  echo "No approved ticket set: the work record is missing or inconsistent."
else
  jq -r '(.artifacts.tickets // []) | if length == 0 then "No approved ticket set recorded (artifacts.tickets is empty)." else .[] | "  \(.)" end' <<<"$record" ||
    echo "Approved tickets unreadable; inspect the work record."
fi

echo ""
echo "Review scope:"
# The base lives in the scope's report, not the record, so it survives
# context renewal without the record holding a commit range.
if ! record=$(work-record read 2>/dev/null); then
  echo "  none: the work record is missing or inconsistent."
elif ! scope=$(jq -r '
    if .current_ticket then [.current_ticket, (.artifacts.reports[.current_ticket] // "")]
    elif .artifacts.reports.integrated then ["integrated", .artifacts.reports.integrated]
    else empty end | @tsv' <<<"$record") || [[ -z "$scope" ]]; then
  echo "  none"
else
  IFS=$'\t' read -r name report <<<"$scope"
  round=$(jq -r '.correction_round' <<<"$record")
  base=$(work-record base "$report" 2>/dev/null || true)
  if [[ -z "$base" ]]; then
    echo "  $name: no review base recorded${report:+ in $report}; establish it before reviewing."
  elif ! git rev-parse -q --verify "$base^{commit}" >/dev/null; then
    echo "  $name: base $base does not resolve; reconcile before reviewing."
  else
    echo "  $name: base $base ($(git rev-list --count "$base..HEAD") commits to HEAD)"
  fi
  # The round counts when it starts, so only the bound's gate shows its
  # evidence re-run is done.
  if ((round >= 3)) && jq -e '.human_gate // "" | contains("after 3 correction rounds")' <<<"$record" >/dev/null; then
    echo "  Correction round: $round of 3, bound reached; unresolved blocking findings go to the human."
  elif ((round >= 3)); then
    echo "  Correction round: $round of 3, the last; items its re-run leaves open go to the human."
  else
    echo "  Correction round: $round of 3"
  fi
fi
```

## Start or resume

- **Record present:** continue from its `next_action`. A `human_gate` is a
  deliberate stop: present it and wait. `complete` means agent work is done:
  present it for final human review and stop.
- **No record for this checkout:** if you were given the approved tickets (and
  any spec/design references), create the record, then invoke this skill again
  to load the selection and record this session as the coordinator's:

  ```bash
  work-record init '.next_action = "select next ticket" | .artifacts.tickets = $t | .artifacts.spec = $s' \
    --argjson t '["TASK-1","TASK-2"]' --arg s "<spec or design reference>"
  ```

  List tickets in the approved order, blockers first. Without an approved
  ticket set, ask the human for it and stop.
- **Inconsistent record:** report the problems and stop for the human to
  reconcile. Never overwrite it to make progress.
- **No issue tracker:** the issue tracker should have been provided to you,
  as a tracker doc with the "Implementation operations" this skill names.
  If it was not, or the doc lacks one of them, ask the human for it and
  stop, recording a `human_gate` when a record exists; never guess a
  tracker.

## Run one ticket

1. **Select.** Run the tracker doc's "List a ticket set's status and
   blockers" operation on the approved tickets, in approved order. That
   order lists blockers first, so its first open unblocked ticket is next.
   A current ticket comes first: an open one is next, while one that is
   unapproved, not found, or already closed is reconciled before
   advancing. A tracker requirement the operation reports unmet is a
   `human_gate`. For a current ticket, inspect
   `git log` and `git status` for an earlier implementer's work first; if its
   workflow run is still running, wait for it rather than starting another.
2. **Record the dispatch.** The ticket's report, beside the record, starts
   with its review base; the record links the report, never the base. Both
   commands keep an existing base and correction round, so a new run for
   unfinished work on the same ticket neither moves the base nor resets the
   round:

   ```bash
   report="$(dirname "$(work-record path)")/reports/TASK-N.md"
   work-record base "$report" HEAD >/dev/null
   work-record record '.correction_round = (if .current_ticket == $t then .correction_round else 0 end)
     | .current_ticket = $t | .next_action = $a | .artifacts.reports[$t] = $r' \
     --arg t TASK-N --arg a "reconcile TASK-N workflow run" --arg r "$report"
   ```

3. **Choose pointers.** The ticket's references, spec/design links from the
   record, repository instructions (`CLAUDE.md`, `AGENTS.md`, formatter and
   linter configuration), and the personal language-style skills for the
   languages this ticket touches: installed skills whose description says
   they hold a language's style. Select only what applies; with none
   installed, there are none to name.
4. **Run the ticket's workflow** with the Workflow tool: `scriptPath` is
   `ticket.js` in this skill's base directory, and `args` an object of:
   - `ticket`, `report` (the ticket's report path) and `round` (the
     record's `correction_round`);
   - `implementerBrief`, `reviewerBrief` and `fixBrief`: the briefs below,
     filled in. The script cannot read files, so each is the full text; a
     brief is the only channel guaranteed to reach its agent before its
     first edit, so it carries the standing rules itself and points at
     everything else;
   - `findings`, only to continue correction: the confirmed blocking
     findings and accepted proposals, which skips implementation and review;
   - `steps`, the saved workflows the repository's instructions name for
     the run, if any;
   - `implementerType` and `reviewerType` as `general-purpose` where the
     role agents are not installed.

   The run dispatches the `implementer` role agent; an empty result is an
   implementer stopped at its turn cap, which the run never continues but
   replaces with a fresh one pointed at Git and the ticket's report. It
   then runs the repository's steps (its `mojo-ticket-step` saved workflow
   and those in `steps`), dispatches one fresh `reviewer`, and runs
   correction rounds up to the bound, each with a fix implementer. It ends
   at a human gate, at the ticket's completion, or where it cannot decide,
   and returns `status` (`done`, `gate` or `reconcile`), `reason`, `round`,
   each role agent's report and each step's result. Wait for it; do not
   edit the checkout or dispatch other work meanwhile, and never use a
   `fork`, which would inherit this conversation.
5. **Reconcile** the run's reports against actual state; do not trust them
   alone. First append every report to the ticket's report below its
   `Base:` line and record the run's round:
   `work-record record '.correction_round = $r' --argjson r <round>`.
   - `gate`: record `.human_gate` as its reason and stop.
   - `git log --oneline <base>..HEAD` matches the reported commits, and
     `git status --short` shows no leftover changes from the implementer.
   - The ticket is closed with the satisfied criteria checked, and the one
     commit that closed it completes the work. The tracker doc's "Verify
     the close sits in the completing commit" operation prints that commit
     and fails for a ticket closed in a separate bookkeeping commit, which
     is a blocking finding.
   - The commits keep the brief's standing rules. Every new commit carries
     the `Authored-By` trailer, has a Conventional Commits subject, and a
     `fixup!` subject names a commit on this branch; nothing was pushed:

     ```bash
     git log --format='%h %s%n  Authored-By: %(trailers:key=Authored-By,valueonly,separator=%x2C )' <base>..HEAD
     git branch -r --contains "$(git rev-list --reverse <base>..HEAD | head -n 1)"
     ```

     A missing trailer or broken rule is a blocking finding: write it to the
     ticket's report for _Review and correction_.
   - Each criterion has its proof: from the ticket or, where the ticket
     has none, written into the report before the first edit; it does not
     wait for human review. Evidence counts at the level the proof states.
   - Each criterion has evidence; rerun a claimed check when the evidence is
     thin or surprising. Unproven items and concerns are weighed, not skipped.
   - A figure or cause in the report that you did not re-derive counts only
     as cited, at the proof level it states (mojo-review's _Figures and
     causes are claims_).
   - Ordinary unfinished work within the ticket's scope, including a run
     whose implementers all stopped at their turn cap: start a new run with
     the brief plus a pointer to the ticket's report and the gap, recorded
     with step 2's commands. A needed decision outside the approved scope:
     record a `human_gate` and stop.
6. **Review.** Append your reconciliation to the ticket's report, then
   reconcile the run's review and correction rounds with _Review and
   correction_ below, the ticket as its scope. Advance only once every
   item is proven at its level.
7. **Record the outcome and advance.** Reload this skill afterwards to
   select the next ticket:

   ```bash
   work-record record '.current_ticket = null | .next_action = "select next ticket"
     | .agents += [{role: "implementer", ticket: $t, id: $id}]' \
     --arg t TASK-N --arg id "<workflow run id>"
   ```

Continue through the approved tickets without asking permission to proceed.

## Review and correction

A scope is one ticket, named by its id, or the integrated result of the
approved set, named `integrated`; the name labels its report, its `Review
scope` line above, and its proposal branches. That line shows its base and
correction round; after context renewal, continue from there rather than
restarting. The scope's report holds the findings, proposal decisions, and
verification of every round.

- **Ticket:** base from its report's `Base:` line; contract is the ticket;
  its proof list is each criterion's proof, from the ticket or the
  implementer's report. Its workflow run dispatches the reviewer (step 1)
  and, each correction round, a fix implementer that does steps 5.2 to 5.4
  in the checkout; you do the rest from the run's result. A confirmed
  blocking finding the run leaves open below the bound goes to a new run
  with `findings`.
- **`integrated`:** base from its report's `Base:` line, copied from
  the first approved ticket's report on entry; contract is every approved
  ticket and the spec/design references; its proof list is every approved
  ticket's, with the items their reviews added, re-run at its HEAD, since a
  later ticket can break an earlier one. Where the repository's language
  has a diff-scoped mutation tool (cargo-mutants `--in-diff`, Stryker
  `--mutate` line ranges), a mutation run over the branch's diff is one
  more item, at real-code execution, catching tests that pass whatever the
  changed lines do; where none applies, no mutation item is added.

A criterion that cannot be decided is a `human_gate`; never rewrite a
criterion.

A missing or unresolvable base is re-established from Git (the parent of the
scope's first commit) and written as the report's `Base:` line with
`work-record base <report> <commit>`, the one command that reads and writes
it; when Git does not settle it, record a `human_gate`.

`correction_round` counts correction rounds in the current scope: 0 is the
initial review. It changes only when a correction round or a new scope
begins; compaction, re-dispatch, and a new reviewer never reset it.

A scope is done when every item of its proof list is proven at its stated
level. A level the reviewer and the proof's author dispute, which neither
settles by showing a failure, is yours to rule: note the ruling in the
scope's report for the human.

1. **Dispatch one fresh reviewer** for a ticket: its workflow run does,
   the `reviewer` agent type (a general-purpose subagent where none is
   installed) with the reviewer brief below, never a `fork` and never a
   continued earlier reviewer. Give it the artifact, contract, and proof
   list only: no rest of the implementer report, no reasoning from this
   conversation. A reviewer stopped at its turn cap gave no verdict: the
   run ends at a gate naming it; record the `human_gate` and stop. `integrated` has no reviewer: re-run each
   item's evidence yourself and mark it proven, broken, or unproven.
2. **Reconcile the proof list** against the actual code, rerunning the
   evidence items rest on. An item broken or unproven at its level blocks; Minor
   findings never enter the loop. A blocking finding the artifact refutes is
   recorded with that evidence and dropped. A cause below real-code
   execution does not justify a correction aimed at it: reproduce it or
   exclude its rivals first, unless the fix holds whatever the cause. Write
   each finding and your decision to the scope's report.
3. **No blocking finding remains:** the scope passes. Clean up its
   proposals (step 5.6), then create one follow-up ticket per Minor finding
   worth keeping, in one bulk commit (the tracker doc's "Create follow-up
   tickets" operation), then return to where the scope came from. Never
   file a ticket against a cause below real-code execution: file the
   observation, naming any such cause as a hypothesis with its proof level.
4. **Blocking findings remain at round 3:** the bound is reached. Clean up
   its proposals (step 5.6), record `.human_gate = "<scope>: unresolved
   blocking findings after 3 correction rounds; see <report>"`, and stop.
5. **Otherwise run a correction round:**
   1. **Count the round** before changing anything, so renewal mid-round
      resumes it rather than repeating it uncounted (a ticket's run counts
      its own rounds, recorded when it returns):
      `work-record record '.correction_round += 1 | .next_action = $a'
      --arg a "correct <scope> round <r+1>"`.
   2. **Inspect each proposal** without checking it out:
      `git show <fixup SHA>`. Accept it only if it fixes a confirmed blocking
      finding, stays inside the contract, and targets the owning commit with
      `fixup! <owning subject>`. A rejected proposal is never applied: the
      active checkout is untouched.
   3. **Apply** each accepted proposal in the active checkout with
      `git cherry-pick <fixup SHA>`. A confirmed blocking finding without
      an acceptable proposal goes to a fresh implementer with the fix brief
      below.
   4. **Verify:** re-run the evidence of every open item and of each
      proven item the fix touched, yourself, by the fix implementer, or by
      a script, and check each against the list; run the tests. Drop a
      fixup that fails verification; this removes only that commit (later
      ones get new SHAs), and its finding stays blocking:

      ```bash
      git rebase --onto '<fixup SHA>^' '<fixup SHA>'
      ```

   5. **Fold** the fixups into their owning commits and confirm only history
      changed:

      ```bash
      tree=$(git rev-parse 'HEAD^{tree}')
      GIT_SEQUENCE_EDITOR=: GIT_EDITOR=: git rebase -i --autosquash <base>
      [[ $(git rev-parse 'HEAD^{tree}') == "$tree" ]] && ! git log --format=%s <base>..HEAD | grep -q '^fixup! '
      ```

   6. **Clean up** the scope's proposal worktrees and branches, every
      round's:

      ```bash
      for branch in $(git for-each-ref --format='%(refname:short)' 'refs/heads/review/<scope>-r*'); do
        worktree=$(git worktree list --porcelain | awk -v b="branch refs/heads/$branch" '/^worktree /{w=substr($0, 10)} $0 == b {print w}')
        [[ -z $worktree ]] || git worktree remove --force "$worktree"
        git branch -D "$branch"
      done
      ```

   7. **Reconcile the re-run list:** back to step 2. No reviewer re-reviews
      the fix.

Record each reviewer's agent id in `.agents` with `role: "reviewer"`.

## Stop

- **All approved tickets closed:** re-run the combined proof list at the
  integrated result before completing. Entering the scope links its report
  and starts its own round count; re-entering it after renewal keeps both:

  ```bash
  report="$(dirname "$(work-record path)")/reports/integrated.md"
  first=$(work-record read | jq -r '.artifacts.reports[.artifacts.tickets[0] // "" | ascii_upcase] // ""')
  base=$(work-record base "$first" 2>/dev/null) && work-record base "$report" "$base" >/dev/null || true
  work-record record '.correction_round = (if .artifacts.reports.integrated then .correction_round else 0 end)
    | .artifacts.reports.integrated = $r | .next_action = "re-run integrated proof list"' --arg r "$report"
  ```

  Run _Review and correction_ with the integrated result as its scope. Once
  every item is proven, publish the branch for final human review as a
  draft pull request, which also starts the forge's agent reviews:

  1. **Fold before publishing:** fold accepted fixups into their owning
     commits from the integrated base; no `fixup!` or `amend!` commit may
     remain and the tree must not change. Record
     `.next_action = "publish"` first, so renewal resumes publishing rather
     than repeating the review:

     ```bash
     tree=$(git rev-parse 'HEAD^{tree}')
     GIT_SEQUENCE_EDITOR=: GIT_EDITOR=: git rebase -i --autosquash <base>
     [[ $(git rev-parse 'HEAD^{tree}') == "$tree" ]] && ! git log --format=%s <base>..HEAD | grep -Eq '^(fixup|amend)! '
     ```

  2. **Gate:** run the repository's quality gates (the relevant tests) on
     the folded result. A failure is corrected as in step 4.
  3. **Push and open or update the PR.** The fold rewrote history, so push
     with lease; an open PR for the branch takes the push. Inside the sandbox
     `gh` needs a writable cache. The body directs the reviewer's focus, in
     this order:
     1. **Attention:** one line per decision or claim the human should
        check, each pointing at its commit SHA; "No flags" when there is
        none.
     2. **Call tree:** a call-tree diff you draw in a `diff` block, `+` and
        `-` on the calls and seams that changed, trimmed to them; no
        call-graph tool.
     3. **Proof list:** per folded commit, its door (one-way or two-way),
        blast radius (what breaks if it is wrong), and the one safety fact
        it rests on with its proof level from the ladder (mojo-review's
        _Proof levels_); then the combined proof list, each item as
        criterion → evidence → level → failure guarded.
     4. Each level ruling and open concern.

     No risk tiers and no fixed count of lines. Record the PR:

     ```bash
     export XDG_CACHE_HOME=$(mktemp -d)
     git push --force-with-lease -u origin "$(git branch --show-current)"
     forge pr view >/dev/null 2>&1 || forge pr create --draft --title "<summary>" --body "<summary body>"
     work-record record '.artifacts.pull_request = $u' --arg u "<PR URL>"
     ```

  4. **Wait for CI** with `forge pr ci`; read a failure with
     `forge pr logs`. A failure the branch caused is corrected before the
     stop: a fresh implementer with the fix brief (the failure as its
     finding) commits `git commit --fixup=<owning SHA>`; verify it and
     re-run the evidence as a correction round of the `integrated` scope
     (_Review and correction_ step 5, its bound applies), then back to
     step 1. A failure the branch did not cause, or one needing a human
     decision, is a `human_gate` naming the check; stop.
  5. **Answer the agent reviews** once CI passes. Wait up to 15 minutes
     for the requested reviewers to post, then read every review and
     comment. One run waits at most 4 minutes, within a tool call's
     timeout; rerun it while a reviewer is still requested:

     ```bash
     work-record record '.next_action = "answer agent reviews"'
     pr=$(work-record read | jq -r '.artifacts.pull_request | sub(".*/"; "")')
     timeout 240 bash -c 'until forge pr view "$0" --json reviewRequests | jq -e "(.reviewRequests // []) == []" >/dev/null; do sleep 30; done' "$pr" \
       || forge pr view "$pr" --json reviewRequests
     forge pr reviews
     forge pr comments
     ```

     Reconcile each finding against the code and evidence as a reviewer's
     (_Review and correction_ step 2); an accepted one is corrected as in
     step 4. Answer each finding that has no reply yet: a rejected one with
     the reason, an accepted one after its fix is pushed, naming the
     commit. Answer an inline comment with
     `forge pr review-reply <comment-id> "<answer>"`, a review or general
     comment with `forge pr comment "<answer>"`. A finding needing a human
     decision is a `human_gate`; stop. Name a reviewer still requested
     after the wait in the stop summary.
  6. **Record completion** once the agent reviews are answered:

     ```bash
     work-record record '.complete = true | .current_ticket = null | .next_action = null'
     ```

  Stop for final human review with the PR link and the same summary. A push
  or PR failure is a `human_gate`, not a retry.

- **Remaining tickets blocked or missing:** record a `human_gate` naming them
  and stop.

## Implementer brief

Fill in the angle-bracketed pointers; keep the standing rules verbatim. Point
at artifacts; never paste this conversation.

```text
You are the implementer for ticket <TASK-N> in the repository at
<checkout> (branch <branch>, base commit <base>).

Ticket: <TASK-N>, read through the issue tracker doc <tracker doc>; its
acceptance criteria are the contract your work is reconciled against. Each
criterion carries its proof: the evidence that would show it, the proof level
(assertion, source reference, failure-path exclusion, real-code execution,
running-system reproduction), and the failure that level catches. For a
criterion without one, write it into your report before your first edit,
drafted in <scratch directory>/proofs.md: the lowest level that catches the
failure that matters.
Design and spec: <references>
Earlier work: <reports or commits this ticket builds on, if any>
Guidance: <repository instructions and applicable style skills>

Before your first edit, load the Mojo discipline: the mojo-init,
mojo-edit-nudge, and mojo-commit skills unless already preloaded, and any
style skills Guidance names (invoke them or read their SKILL.md under
~/.agents/skills), and follow them; repository instructions and tool
configuration win where they differ. Use mojo-init for initialization facts
only; this ticket is your work. Minimal edits, one concern per commit, each
commit self-contained and working, prefactors as their own earlier commit.

Standing rules:
- Work only in this checkout. Do not push or open a PR.
- Never `rm -rf` a whole shared directory (a skills directory, a record
  store) to change some of its contents; remove only what you created.
- Never run rm on a variable or glob path, read or write ~/.claude or the
  repository's .claude/, or touch Herdr sockets: each prompts even in
  bypass mode and stalls an unattended agent.
- Put scratch under <scratch directory> and leave it in place.
- Change tickets only through the tracker doc's operations, never by
  editing ticket files.
- Commits: Conventional Commits subject (`<type>(<scope>): <imperative
  summary>`), one concern per commit. A change to text a branch commit
  introduced is `git commit --fixup=<owning SHA>` on that commit; text
  already on the default branch changes in a new commit. Do not rebase or
  fold.
- The sandbox adds the `Authored-By: <agent> (<model>)` trailer; do not
  write it by hand. Forge finds unreviewed agent commits only by it, so a
  commit without it is a finding.
- Close the ticket in the commit that completes its work, checking each
  satisfied criterion, with the tracker doc's "Close a ticket in its
  completing commit" operation. Leave an unmet criterion unchecked and the
  ticket open, and say why.
- Figures and causes are claims (mojo-review's section of that name): a
  figure or cause in a commit message or your report is re-derived or
  cited with its source and proof level.
- Do not write the coordinator's work record.
- End with a report: commits (SHA and subject, and for fixups the owning
  SHA) and what each changes;
  verification commands with their actual outcomes; each acceptance
  criterion with its proof and the evidence it reached; anything unproven;
  decisions you made where the ticket left details open; concerns. Its
  last line is `Status: done`, or `Status: gate: <the decision needed>`
  when the ticket needs a decision outside its approved scope.
```

## Fix brief

A fix implementer corrects confirmed findings in a scope whose tickets are
already closed: in a ticket's workflow run, the open findings and proposals
the run appends to the brief; otherwise one finding. Its brief is the
implementer brief with its first two paragraphs replaced by the text below and its rule to close the ticket
replaced by the fix rule; every other standing rule stays verbatim.

```text
You are the fix implementer for <the ticket TASK-N | the integrated
result of the approved tickets> in the repository at <checkout> (branch
<branch>, base commit <base>).

Finding: <finding with its evidence | failing check with its log>; owning
commit <owning SHA> | the open findings and proposals below.
Re-run: <open items and proven items the fix may touch, each with its
evidence and level | the open items below and the proven items the fixes
touch>; report each one's outcome.
Contract: <each ticket in the scope>, read through the issue tracker doc
<tracker doc>; design and spec: <references>.
Guidance: <repository instructions and applicable style skills>
```

The fix rule:

```text
- Fix only these findings, each as `git commit --fixup=<owning SHA>`. Its
  tickets are already closed: leave them unchanged.
- Inspect each proposal with `git show <fixup SHA>` and apply it with
  `git cherry-pick <fixup SHA>` only if it fixes a confirmed blocking
  finding, stays inside the contract and targets its owning commit as
  `fixup! <owning subject>`; record a finding the artifact refutes with
  that evidence. The report's last line is `Status: proven` when every
  re-run item is proven, `Status: blocking` when one is not, or
  `Status: gate: <the decision needed>`.
```

## Reviewer brief

Fill in the angle-bracketed pointers; keep the standing rules verbatim. Never
include the implementer's report beyond its proof list, or reasoning from
this conversation.

```text
You are reviewing the ticket <TASK-N> in the repository at <checkout>
(branch <branch>).
Follow the mojo-review skill, invoking it unless already preloaded.

Artifact: the commits <base>..HEAD.
Contract: <TASK-N>, read through the issue tracker doc <tracker doc>;
design and spec: <references>.
Proof list: <each criterion → evidence → level → failure it catches; in a
workflow run, for a criterion without one, the proof the implementer drafts
in <implementer's scratch directory>/proofs.md>
Guidance: <repository instructions and applicable style skills>
Proposal workspace: branch review/<TASK-N>-r0, worktree
<scratch directory>/review-<TASK-N>-r0.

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
