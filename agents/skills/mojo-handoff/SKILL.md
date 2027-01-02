---
name: mojo-handoff
description: Write a reasoned handoff for the current work and link it from the work record, so renewed context resumes it with mojo-resume
---

# mojo-handoff

Context is about to be renewed (compacted). Write the reasoning a fresh
context needs to continue this checkout's work and link it from the work
record. The handoff explains; the record, reports, tickets, and Git remain
the facts. Without a current handoff, renewal pauses for the human.

**Checkout, work record, and handoff:**

```!
echo "Checkout: $(git rev-parse --show-toplevel 2>/dev/null || pwd)"
echo "HEAD: $(git rev-parse HEAD 2>/dev/null || echo none)"
echo ""
echo "Git status:"
git status --short --branch || true

echo ""
echo "Work record:"
# A failing command aborts Claude's skill load, so a missing (3) or
# inconsistent (4) record is shown as state rather than exit status.
if ! command -v work-record >/dev/null; then
  echo "work-record is not on PATH."
elif record=$(work-record read 2>&1); then
  echo "$record"
  echo "Continuation: $(work-record check)"
  echo "Handoff: $(work-record handoff)"
  dir="$(dirname "$(work-record path)")/handoffs"
  last=$(ls "$dir" 2>/dev/null | grep -E '^[0-9]+\.md$' | sort -n | tail -n 1 || true)
  echo "Previous handoff: ${last:+$dir/}${last:-none}"
  last=${last%.md}
  echo "Handoff file: $dir/$(printf '%03d' $((10#${last:-0} + 1))).md"
else
  echo "$record"
fi
```

## Write the handoff

- **No record:** there is no coordinated work to hand off. Say so and stop.
- **Inconsistent record:** report the problems and stop; renewal must wait
  for the human to reconcile it.
- **Record present:** first record any progress you have already reconciled
  (`work-record record ...`), so the record's `next_action` and
  `human_gate` are what a fresh context should act on. Never clear or
  reword a pending `human_gate` to make renewal easier.

Then write the `Handoff file` above as a new file (create its directory if
needed). Never edit or remove earlier handoffs: they keep the reasoning
behind past decisions. Point at artifacts instead of copying them, and keep
it short:

```markdown
# Handoff: <ticket or scope>

HEAD: <full SHA from above>

## Interrupted action
<What was in progress and how far it got: the skill and step, the report
or proposal awaiting reconciliation. How to pick it up without repeating it.>

## Running workers
<Each background worker still running, one per line: agent or workflow
run id, ticket, role (ticket workflow run, implementer, reviewer, fixup),
and the report it will return. Or
"none". Workers keep running through compaction and report afterwards, so
renewal does not wait for them; the resumed context must not dispatch
them again.>

## Next action
<The record's next_action, and why it is next.>

## Human gate
<The pending gate verbatim, or "none".>

## Rulings
<The Rulings list of the `Previous handoff` above, copied in full, then
any new ones: each human decision or standing approval a fresh context
must not reopen, one per line with the handoff that first recorded it.
Never drop one; a ruling the human withdraws stays, marked withdrawn.>

## Decisions and reasoning
<Choices made in this context that no artifact records yet, with why.>

## Skills to reload
<The workflow skills to invoke on resume, e.g. mojo-implement.>

## References
<Record path, ticket ids, reports, design/spec, relevant commits.>

## Concerns
<Open doubts, or "none".>
```

## Link it

Link the newest handoff to the record as it now stands, and confirm it is
current:

```bash
dir="$(dirname "$(work-record path)")/handoffs"
file="$dir/$(ls "$dir" 2>/dev/null | grep -E '^[0-9]+\.md$' | sort -n | tail -n 1 || true)"
if [[ "$file" == "$dir/" || "$file" == "$(work-record read | jq -r '.artifacts.handoff.path // empty')" ]]; then
  echo "no new handoff in $dir" >&2
  exit 1
fi
work-record handoff "$file" >/dev/null
work-record handoff
```

Linking binds the handoff to this record state: any later record update
makes it stale, and a stale handoff pauses the resumed context. So link
last, then stop: reply `Handoff ready: <file>` and take no further action
until context is renewed. If linking fails or does not print `current`,
say so and stop; renewal must not proceed on a failed handoff.
