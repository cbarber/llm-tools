import type { EngineInterface, Register } from 'claude-code'

// Far below the coordinator's window: session.measure reports only at turn
// end, so one long turn can overshoot the threshold.
const DEFAULT_THRESHOLD = 150_000

// Continuations allowed while the record stays unchanged; a human prompt or a
// worker's notification starts a new count.
const MAX_NUDGES = 3

type Phase = 'watching' | 'starting' | 'handing-off' | 'renewing' | 'resuming' | 'off'

type Renewal = {
  threshold: number
  tokens: number
  phase: Phase
  // The record revision a handoff was asked for and not written at; renewal
  // waits for the record to change rather than ask again.
  unanswered?: number
}

type Continuation = {
  // Set by a human's stop; only the human's next prompt lifts it.
  held: boolean
  nudges: number
  // The record as the last continuation read it: any write is progress.
  fingerprint?: string
  // Workflow runs not yet notified, by their Workflow call's tool_use_id:
  // `$.agent.list()` does not list a workflow's agents.
  workflows: Map<string, Workflow>
}

// A killed run sends no notification (Claude Code 2.1.358 probe), so a run
// is also released by a TaskStop of its task or by a human prompt.
type Workflow = { taskId?: string; name?: string; logged: boolean }

type Outcome = { exitCode: number; out: string }

async function workRecord($: EngineInterface, command: string) {
  const { exitCode, stdout } = await $.process.run(['work-record', command])
  return exitCode === 0 ? stdout.trim() : undefined
}

// Renewal is the recorded coordinator's alone, and only while the record says
// continue: a gate or finished work is left as it is.
async function coordinatorRevision($: EngineInterface) {
  if ((await workRecord($, 'check')) !== 'continue') return undefined
  const record = JSON.parse((await workRecord($, 'read')) ?? '{}')
  if (record.coordinator?.session_id !== (await $.session.id())) return undefined
  return typeof record.revision === 'number' ? record.revision : 0
}

function halt($: EngineInterface, renewal: Renewal, why: string) {
  $.ui.log(`coordinator-renewal: ${why}`)
  renewal.phase = 'watching'
}

async function start($: EngineInterface, renewal: Renewal) {
  const revision = await coordinatorRevision($)
  if (revision === undefined || revision === renewal.unanswered) {
    renewal.phase = 'watching'
    return
  }
  if ((await workRecord($, 'handoff')) === 'current') return renew($, renewal)
  $.ui.log(`coordinator-renewal: context holds ${renewal.tokens} tokens (threshold ${renewal.threshold}); handing off`)
  renewal.phase = 'handing-off'
  await $.command.run({ command: 'mojo-handoff' })
}

// A skill command resolves on submission and compaction on completion, so the
// handoff ends at the next main-loop turn end and the resume entry follows
// the compaction directly.
async function renew($: EngineInterface, renewal: Renewal) {
  renewal.phase = 'renewing'
  await $.command.run({ command: 'compact' })
  await $.command.run({ command: 'mojo-resume' })
  renewal.tokens = 0
  renewal.phase = 'resuming'
}

// A renewal that leaves the context past the threshold would only repeat
// without any work in between.
function resumed($: EngineInterface, renewal: Renewal) {
  if (renewal.tokens < renewal.threshold) {
    renewal.phase = 'watching'
    return
  }
  renewal.phase = 'off'
  $.ui.log(`coordinator-renewal: context holds ${renewal.tokens} tokens after renewal (threshold ${renewal.threshold}); renewal is off for this session: raise CLAUDE_RENEWAL_TOKENS, or renew by hand`)
}

async function afterHandoff($: EngineInterface, renewal: Renewal) {
  renewal.phase = 'renewing'
  if ((await workRecord($, 'handoff')) === 'current') return renew($, renewal)
  renewal.unanswered = await coordinatorRevision($)
  halt($, renewal, 'no current handoff after /mojo-handoff, so the session was not compacted; renew by hand: /mojo-handoff, /compact, then /mojo-resume')
}

function later($: EngineInterface, renewal: Renewal, step: 'start' | 'afterHandoff') {
  $.clock.after(0, () => {
    ;(step === 'start' ? start($, renewal) : afterHandoff($, renewal)).catch((error: unknown) =>
      halt($, renewal, `renewal failed: ${String(error)}`),
    )
  })
}

async function consult($: EngineInterface, command: string): Promise<Outcome> {
  try {
    const { exitCode, stdout, stderr } = await $.process.run(['work-record', command])
    return { exitCode, out: (exitCode === 0 ? stdout : `${stderr}${stdout}`).trim() }
  } catch (error) {
    return { exitCode: -1, out: String(error) }
  }
}

// The engine names the plugin before each line it logs.
function note($: EngineInterface, why: string) {
  $.ui.log(why)
  return undefined
}

function unconsulted($: EngineInterface, command: string, { exitCode, out }: Outcome) {
  return note($, `could not consult the work record, so the session was not continued: \`work-record ${command}\` exited ${exitCode}: ${out}`)
}

async function workerRunning($: EngineInterface, continuation: Continuation) {
  if (continuation.workflows.size > 0) {
    for (const run of continuation.workflows.values()) {
      if (run.logged) continue
      run.logged = true
      note($, `continuation waits for workflow ${run.name} (task ${run.taskId}) until it notifies, is stopped with TaskStop, or a human prompts`)
    }
    return true
  }
  const agents = await $.agent.list()
  return agents.some(agent => agent.status === 'pending' || agent.status === 'running' || agent.status === 'waiting')
}

// What continues the recorded coordinator's approved work, or undefined when
// this session should stop: a gate, finished work, another coordinator, a
// handoff awaiting renewal, a running worker, or no progress since the cap.
async function continuation($: EngineInterface, state: Continuation) {
  const check = await consult($, 'check')
  if (check.exitCode === 3) return undefined
  if (check.exitCode === 4) return note($, 'the work record is inconsistent, so the session was not continued; run `work-record read` and reconcile it')
  if (check.exitCode !== 0) return unconsulted($, 'check', check)
  if (check.out !== 'continue') return undefined

  const read = await consult($, 'read')
  if (read.exitCode !== 0) return unconsulted($, 'read', read)
  const record = JSON.parse(read.out)
  const coordinator = record.coordinator?.session_id
  if (!coordinator) return note($, 'the work record names no coordinator session, so no session is continued; invoke mojo-implement in the coordinating session')
  if (coordinator !== (await $.session.id())) return undefined

  const path = await consult($, 'path')
  if (path.exitCode !== 0) return unconsulted($, 'path', path)
  // Once compact-resume marks the current handoff renewed, the context was
  // renewed from it, and a stop before mojo-resume consumed it is premature.
  let renewed = false
  if ((await consult($, 'handoff')).out === 'current') {
    const marker = `${path.out.slice(0, path.out.lastIndexOf('/'))}/renewed`
    const mark = await $.fs.read(marker).catch(() => '')
    renewed = mark.trim() === String(record.artifacts?.handoff?.record)
    if (!renewed) return note($, 'a reasoned handoff is current: renew from it with /compact, then /mojo-resume')
  }

  if (await workerRunning($, state)) return undefined

  state.nudges = read.out === state.fingerprint ? state.nudges + 1 : 1
  state.fingerprint = read.out
  if (state.nudges === MAX_NUDGES + 1) note($, `stopped after ${MAX_NUDGES} continuations without work-record progress (${path.out})`)
  if (state.nudges > MAX_NUDGES) return undefined

  return (
    'The coordinator-renewal mod continues approved work. ' +
    (renewed ? 'Context was renewed from the reasoned handoff, but it was not consumed: invoke the mojo-resume skill and follow it before anything else. ' : '') +
    `Approved work in this checkout is unfinished. Continue from the work record (${path.out}): next action: ${record.next_action}` +
    (record.current_ticket ? ` (current ticket ${record.current_ticket})` : '') +
    '. If a worker you dispatched is still running or its report is unreconciled, wait for or reconcile it; do not dispatch another. If a human decision is needed, record a human_gate and stop.'
  )
}

// Decided at the main loop's turn end, where a submitted prompt also carries
// a headless run on. Renewal runs here rather than at idle: a running
// workflow keeps the session busy until it notifies, and /compact completes
// mid-workflow with its notification still arriving after (Claude Code
// 2.1.358 probe). Past the threshold, renewal runs instead of a continuation.
async function afterTurn($: EngineInterface, renewal: Renewal, state: Continuation, aborted: boolean) {
  if (aborted) state.held = true
  if (renewal.phase === 'handing-off') return later($, renewal, 'afterHandoff')
  if (state.held) return
  if (renewal.phase !== 'watching' && renewal.phase !== 'resuming' && renewal.phase !== 'off') return
  const { context } = await $.session.usage()
  const over = (context.tokens ?? 0) >= renewal.threshold
  if (over && renewal.phase === 'watching') {
    renewal.tokens = context.tokens ?? 0
    renewal.phase = 'starting'
    return later($, renewal, 'start')
  }
  if (over && renewal.phase !== 'off') return
  const text = await continuation($, state)
  if (text === undefined) return
  $.clock.after(0, () => {
    $.prompt.submit({ text }).catch((error: unknown) => note($, `continuation failed: ${String(error)}`))
  })
}

export const register: Register = on => {
  const renewal: Renewal = { threshold: DEFAULT_THRESHOLD, tokens: 0, phase: 'watching' }
  const state: Continuation = { held: false, nudges: 0, workflows: new Map() }

  on('session.start', async ($, e, next) => {
    const set = Number(await $.env.get('CLAUDE_RENEWAL_TOKENS'))
    renewal.threshold = Number.isInteger(set) && set > 0 ? set : DEFAULT_THRESHOLD
    return next(e)
  })

  on('session.measure', ($, e, next) => {
    renewal.tokens = e.context.tokens ?? 0
    if (renewal.phase === 'resuming') resumed($, renewal)
    return next(e)
  })

  on('turn.complete', async ($, e, next) => {
    if (e.agentId === undefined) {
      await afterTurn($, renewal, state, e.isAborted).catch((error: unknown) => note($, `continuation failed: ${String(error)}`))
    }
    return next(e)
  })

  on('session.stop', ($, e, next) => {
    if (e.source === 'user') state.held = true
    return next(e)
  })

  on('prompt.submit', ($, e, next) => {
    const kind = e.origin?.kind
    if (kind === undefined || kind === 'composer' || kind === 'bridge' || kind === 'sdk') {
      state.held = false
      state.workflows.clear()
    }
    if (kind === undefined || kind === 'composer' || kind === 'bridge' || kind === 'sdk' || kind === 'task-notification') {
      state.nudges = 0
      state.fingerprint = undefined
    }
    if (kind === 'task-notification') {
      for (const id of state.workflows.keys()) if (e.text.includes(`<tool-use-id>${id}</tool-use-id>`)) state.workflows.delete(id)
    }
    return next(e)
  })

  on('tool.call', async ($, e, next) => {
    const called = await next(e)
    if (e.agentId !== undefined) return called
    const result = called.result as { status?: string; taskId?: string; workflowName?: string; task_id?: string } | undefined
    const status = result?.status
    if (e.tool === 'Workflow' && e.tool_use_id && (status === 'async_launched' || status === 'remote_launched')) {
      state.workflows.set(e.tool_use_id, { taskId: result?.taskId, name: result?.workflowName, logged: false })
    }
    if (e.tool === 'TaskStop' && result?.task_id) {
      for (const [id, run] of state.workflows) if (run.taskId === result.task_id) state.workflows.delete(id)
    }
    return called
  })
}
