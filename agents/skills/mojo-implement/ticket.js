export const meta = {
  name: 'mojo-ticket',
  description: 'Run one approved ticket: implementer, one fresh review, bounded correction rounds',
  whenToUse: 'Started by /mojo-implement with the ticket and its briefs in args',
  phases: [
    { title: 'Implement', detail: 'implementer role agent; a capped one is replaced by a fresh one' },
    { title: 'Steps', detail: "the repository's saved mojo-ticket-step workflows" },
    { title: 'Review', detail: 'one fresh reviewer role agent' },
    { title: 'Correct', detail: 'fix implementer per correction round, up to the bound' },
  ],
}

// args: ticket, report (the ticket's report path), implementerBrief,
// reviewerBrief, fixBrief, round (the record's correction_round), and
// optionally findings (confirmed findings to correct), steps (saved workflow
// names), maxRounds, caps, implementerType and reviewerType. The script cannot read files, so the coordinator passes
// every brief filled in.
const ticket = args.ticket
const maxRounds = args.maxRounds ?? 3
const caps = args.caps ?? 3
const implementerType = args.implementerType ?? 'implementer'
const reviewerType = args.reviewerType ?? 'reviewer'
let round = args.round ?? 0
const reports = []
const steps = []

// The run ends at a human gate, at the ticket's completion, or wherever the
// script cannot decide, which the coordinator reconciles.
const end = (status, reason) => ({ ticket, status, reason, round, reports, steps })

// Inside a workflow an agent stopped at its turn cap returns "", so each
// capped implementer is replaced by a fresh one pointed at Git and the
// ticket's report instead of being continued.
async function implement(role, brief) {
  for (let capped = 0; capped < caps; capped++) {
    const prompt = capped === 0 ? brief : `${brief}

${capped} earlier ${role} run(s) of this round stopped at the turn cap before reporting. Continue their work from Git: the commits since the base and any uncommitted changes in the checkout; earlier reports are in ${args.report}. Do not redo committed work.`
    const report = await agent(prompt, { agentType: implementerType, label: `${role} ${ticket} r${round}` })
    reports.push({ role, round, report: report ?? null })
    if (report === null) return { end: end('reconcile', `${role} returned no result (skipped or failed)`) }
    if (report !== '') return { report }
    log(`${role} for ${ticket} stopped at its turn cap; dispatching a fresh one`)
  }
  return { end: end('reconcile', `${role} stopped at its turn cap ${caps} times`) }
}

// The last status line of an implementer report decides how the run goes on.
function status(report) {
  const lines = report.match(/^Status: .*$/gm)
  return lines ? lines[lines.length - 1].slice('Status: '.length).trim() : ''
}

// Without findings the run implements, runs the steps and reviews once;
// with the coordinator's confirmed findings it goes straight to correction.
async function implementAndReview() {
  phase('Implement')
  const implemented = await implement('implementer', args.implementerBrief)
  if (implemented.end) return implemented
  const done = status(implemented.report)
  if (done.startsWith('gate')) return { end: end('gate', done.replace(/^gate:?\s*/, '')) }
  if (done !== 'done') return { end: end('reconcile', `implementer status "${done}"`) }

  // A repository extends the run with saved workflows: mojo-ticket-step
  // when it has one, and any named in args.steps. A step's result with a
  // gate ends the run.
  phase('Steps')
  for (const name of [...(args.steps ?? []), 'mojo-ticket-step']) {
    try {
      const result = await workflow(name, { ticket, report: implemented.report })
      steps.push({ name, result: result ?? null })
      if (result && result.gate) return { end: end('gate', `${name}: ${result.gate}`) }
    } catch (e) {
      if (name === 'mojo-ticket-step' && /no workflow with that name/.test(e.message)) continue
      steps.push({ name, error: e.message })
      return { end: end('reconcile', `step ${name} failed: ${e.message}`) }
    }
  }

  phase('Review')
  const review = await agent(args.reviewerBrief, { agentType: reviewerType, label: `reviewer ${ticket} r${round}` })
  reports.push({ role: 'reviewer', round, report: review ?? null })
  if (!review) return { end: end('gate', `${ticket}: the reviewer gave no verdict (turn cap or failure)`) }
  if (/^Verdict: every item proven/m.test(review)) return { end: end('done', 'every item proven') }
  if (!/^Verdict: blocking items remain/m.test(review)) return { end: end('reconcile', 'reviewer verdict unreadable') }
  return { findings: review }
}

let findings = args.findings
if (!findings) {
  const first = await implementAndReview()
  if (first.end) return first.end
  findings = first.findings
}

// No reviewer re-reviews a fix: each round's fix implementer reconciles the
// open findings, applies or writes fixups, re-runs the evidence and reports.
phase('Correct')
while (true) {
  if (round >= maxRounds) {
    return end('gate', `${ticket}: unresolved blocking findings after ${maxRounds} correction rounds; see ${args.report}`)
  }
  round++
  const fixed = await implement('fix implementer', `${args.fixBrief}

Correction round ${round} of ${maxRounds}. Open findings and proposals:

${findings}`)
  if (fixed.end) return fixed.end
  const outcome = status(fixed.report)
  if (outcome === 'proven') return end('done', `every item proven after correction round ${round}`)
  if (outcome.startsWith('gate')) return end('gate', outcome.replace(/^gate:?\s*/, ''))
  if (outcome !== 'blocking') return end('reconcile', `fix implementer status "${outcome}"`)
  findings = fixed.report
}
