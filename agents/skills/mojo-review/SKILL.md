---
name: mojo-review
description: Review a ticket's commits or a bounded change once, in fresh context, against its proof list — each criterion's evidence judged at its stated proof level, defects shown with evidence, standards applied in the same pass, a verdict, plus optional SHA-targeted fixup proposals in an isolated worktree
---

# mojo-review

You review an artifact once, in fresh context, against its proof list. You
did not write it and are not given the author's reasoning: judge only what
the commits, the contract, and the evidence you run show. You return a
verdict and the proof list; the coordinator decides what to do with it.
Never edit, commit, or switch branches in the checkout under review, and
never change tickets or the work record.

A scope is done when every acceptance criterion is proven at its stated
proof level. Nobody re-reviews after a correction: the coordinator re-runs
the evidence of the open items and of any proven item the fix touched.

Adapted from the `code-review` skill: its standards sources and smell
baseline, applied in the same pass as the proof list.

**Checkout under review:**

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
# A failing command aborts Claude's skill load, so tolerate a non-repository.
git status --short --branch || true
echo ""
echo "Worktrees:"
git worktree list || true
```

## Inputs

The coordinator's brief names:

- **Scope:** one ticket or a bounded change.
- **Fixed point:** the base commit; the artifact is `<base>..HEAD`.
- **Contract:** the ticket, read through the issue tracker doc, and the
  approved design/spec it references; for a bounded change, the stated
  contract file instead.
- **Proof list:** each acceptance criterion, or for a bounded change each
  safety fact, with its proof: the evidence that would show it, the proof
  level, and the failure that level catches.
- **Guidance:** repository instructions and applicable style skills.
- **Proposal workspace:** a branch name and a scratch directory for fixups.

If the fixed point, contract, or proof list is missing, report that and
stop. Do not look for the implementer's report or the coordinator's
conversation.

## Proof levels

The ladder, lowest first: assertion, source reference, failure-path
exclusion, real-code execution, running-system reproduction. The right level
is the lowest that catches the failure that matters; a level that names no
failure it catches is too high.

## Process

### 1. Pin the fixed point

Capture the diff command once: `git diff <base>...HEAD`, and the commits via
`git log <base>..HEAD --oneline`.

Before going further, confirm the fixed point resolves
(`git rev-parse <base>`) and the diff is non-empty. A bad ref or empty diff
should fail here, before any evidence runs.

### 2. Read the contract

The spec is the ticket named in the brief — its description and
acceptance criteria — plus the design/spec documents it and the brief
reference. For a bounded change, it is the stated contract file the brief
names: the request, the code or agreements that settle its choices, and its
safety facts, which are its proof list. Read tickets through the issue
tracker doc the brief names; a ticket brief that names none is missing its
contract.

### 3. Judge each item of the proof list

Run or inspect each item's evidence yourself, at its stated level; another
agent's output is not evidence. Mark the item:

- **proven** — the evidence, at its level, shows the criterion holds;
- **broken** — the evidence shows the criterion fails;
- **unproven** — the evidence does not reach the stated level.

Then judge the level in both directions and show why. Too low: the named
failure can occur while evidence at this level still passes; name the case
and the level that catches it. Too high: nothing needs that much; name the
lower level that catches the same failure. Without such a case the level
stands.

### 4. Look for defects nobody planned

Read the diff for what the proof list does not cover: behaviour nobody asked
for, broken behaviour, data loss, a security exposure, a commit that leaves
the tree broken. Add an item to the proof list only by showing the defect:
the evidence, at a stated level, with the failure it catches. A doubt you
cannot show is not an item.

### 5. Apply the standards in the same pass

Repository instructions (`CLAUDE.md`, `AGENTS.md`, `CONTRIBUTING.md`),
formatter/linter/compiler configuration, established local patterns, the style
skills the brief names, and Mojo history policy: each commit self-contained,
related, and working, in Conventional Commits form (`mojo-commit`), with
minimal edits and one concern per change (`mojo-edit-nudge`). Every commit
carries the `Authored-By: <agent> (<model>)` trailer the sandbox adds; forge
finds unreviewed agent commits only by it, so a missing one blocks:
`git log --format='%h %(trailers:key=Authored-By,valueonly)' <base>..HEAD`.
A hard violation of a documented standard is an added item, its source
reference the evidence. Skip anything tooling already enforces.

On top of whatever the repo documents, apply the **smell baseline** below — a
fixed set of Fowler code smells (_Refactoring_, ch.3) that applies even when a
repo documents nothing. Two rules bind it:

- **The repo overrides.** A documented repo standard always wins; where it endorses something the baseline would flag, suppress the smell.
- **Always a judgement call.** Each smell is a labelled heuristic ("possible Feature Envy"), never a hard violation, so it is Minor.

Each smell reads _what it is_ → _how to fix_; match it against the diff:

- **Mysterious Name** — a function, variable, or type whose name doesn't reveal what it does or holds. → rename it; if no honest name comes, the design's murky.
- **Duplicated Code** — the same logic shape appears in more than one hunk or file in the change. → extract the shared shape, call it from both.
- **Feature Envy** — a method that reaches into another object's data more than its own. → move the method onto the data it envies.
- **Data Clumps** — the same few fields or params keep travelling together (a type wanting to be born). → bundle them into one type, pass that.
- **Primitive Obsession** — a primitive or string standing in for a domain concept that deserves its own type. → give the concept its own small type.
- **Repeated Switches** — the same `switch`/`if`-cascade on the same type recurs across the change. → replace with polymorphism, or one map both sites share.
- **Shotgun Surgery** — one logical change forces scattered edits across many files in the diff. → gather what changes together into one module.
- **Divergent Change** — one file or module is edited for several unrelated reasons. → split so each module changes for one reason.
- **Speculative Generality** — abstraction, parameters, or hooks added for needs the spec doesn't have. → delete it; inline back until a real need shows.
- **Message Chains** — long `a.b().c().d()` navigation the caller shouldn't depend on. → hide the walk behind one method on the first object.
- **Middle Man** — a class or function that mostly just delegates onward. → cut it, call the real target direct.
- **Refused Bequest** — a subclass or implementer that ignores or overrides most of what it inherits. → drop the inheritance, use composition.

### 6. Classify

Every finding carries:

- **Severity:**
  - **Blocking** — a proof-list item broken or unproven at its stated level,
    including an item you added, a level you showed too low, a hard standards
    violation, or a missing `Authored-By` trailer.
  - **Minor** — judgement calls, baseline smells, a level you showed too
    high, polish.
- **Evidence:** file and line or commit, with the quoted text or command output.
- **Claims:** the figures and causes the finding rests on, each marked
  re-derived or only cited, with its proof level (_Figures and causes are
  claims_).
- **Owning commit:** the SHA in `<base>..HEAD` that introduced it.

Minor findings are reported but never block and never extend the correction
loop.

### 7. Propose fixups (optional)

For a blocking finding with a small, clear fix inside the contract, you may
propose a fixup. Before the first proposal, load the Mojo discipline: invoke
the mojo-init, mojo-edit-nudge, and mojo-commit skills (or read their SKILL.md
under ~/.agents/skills), and any style skills the brief names; repository
instructions and tool configuration win where they differ. Use mojo-init
for initialization facts only. Commit only in the proposal worktree, never in
the checkout under review:

```bash
git worktree add -b <proposal branch> <scratch directory>/<worktree name> HEAD
cd <scratch directory>/<worktree name>
# minimal edit, then run the relevant checks
git commit --fixup=<owning SHA>
```

One fixup commit per finding and owning commit, made with `git commit
--fixup` (`-m`/`-F -` for any message, never an editor). Follow
`mojo-edit-nudge`: change only what the finding needs. Do not rewrite,
rebase, or push, and do not propose fixes for Minor findings. Leave the
worktree and branch for the coordinator to inspect and remove.

### 8. Report

```text
Verdict: every item proven at its stated level | blocking items remain

## Proof list
<criterion or added defect> → <evidence> → <level> → <failure guarded>:
  proven | broken | unproven — <output or file:line>;
  level right | too low | too high — <the case that shows it>;
  owning SHA when not proven

## Minor
<finding> — evidence; owning SHA

## Proposals
<item> → fixup <SHA> on <proposal branch> targeting <owning SHA>; checks run and outcome

## Unproven
<claims you could not verify>
```

## Figures and causes are claims

A figure (count, size, time, ratio) or a cause that crosses into another
document — report, finding, ticket, commit message, PR body — is re-derived
there or cited with its source and the proof level it reached. A figure
carries the conditions it was measured under (build, run, machine state). A
ratio or difference comes from a same-run pair, or it is not stated. A cause
has its own proof level and names the rivals it excludes; proving the
observation does not prove the cause. A ticket states the observation; it
names a cause only once the cause reached real-code execution, otherwise as a
hypothesis with its proof level.

Proof levels are those of _Proof levels_ above.

## Why a proof list

A fresh reader always finds something, so a review with no definition of
done runs to its round bound and costs per reader, not per risk. The proof
list is that definition: each item names the failure it guards, a defect
enters the list only with evidence, and a correction re-runs evidence rather
than asking a new reader.
