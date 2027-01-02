import type { AgentInfo, On, PromptOrigin } from 'claude-code'
import type { Engine } from 'claude-code/testing'
import { expect, mock, test } from 'claude-code/testing'

type World = {
  check: string
  coordinator?: string
  revision: number
  handoff: string[]
  next_action?: string
  current_ticket?: string
  // work-record exit codes by command; 0 when absent.
  exits?: Record<string, number>
  // compact-resume's renewed marker, or undefined when it is absent.
  renewed?: string
  agents?: Pick<AgentInfo, 'id' | 'status'>[]
}

// Answers work-record from `world` (each handoff query takes the next answer,
// the last one repeating) and records the commands the mod runs, the prompts
// it submits and the lines it logs.
function stage(on: On, world: World, env: Record<string, string> = {}) {
  const commands: string[] = []
  const prompts: string[] = []
  const logs: string[] = []
  const live = { tokens: 0 }
  const clock = mock.clock(on)
  mock.env(on, env)
  on('session.id', () => ({ value: 's1' }))
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('session.measure', (_, e) => ({ changed: e.changed }))
  on('session.state', (_, e) => ({ status: e.status }))
  on('session.stop', (_, e) => ({ isTurnRunning: e.isTurnRunning }))
  on('session.usage', () => ({ value: { startedAt: 0, context: { tokens: live.tokens, window: 1_000_000 }, rateLimits: [] } }))
  on('agent.list', () => ({ value: (world.agents ?? []) as AgentInfo[] }))
  on('fs.read', (_, e) => {
    if (e.path !== '/store/c/renewed' || world.renewed === undefined) throw new Error(`ENOENT: ${e.path}`)
    return { value: `${world.renewed}\n` }
  })
  on('turn.complete', (_, e) => ({ text: e.answer }))
  on('tool.call', (_, e) =>
    e.tool === 'TaskStop'
      ? { result: { message: 'stopped', task_id: e.task_id, task_type: 'local_workflow' } }
      : { result: { status: 'async_launched', taskId: 'w1', workflowName: 'ticket' } },
  )
  on('process.run', (_, e) => {
    const command = e.argv[1]!
    const stdout =
      command === 'check'
        ? world.check
        : command === 'read'
          ? JSON.stringify({
              coordinator: world.coordinator === undefined ? null : { session_id: world.coordinator },
              revision: world.revision,
              next_action: world.next_action ?? 'implement TASK-1',
              current_ticket: world.current_ticket ?? null,
              artifacts: { handoff: { record: 'h1' } },
            })
          : command === 'path'
            ? '/store/c/work.json'
            : world.handoff.length > 1
              ? world.handoff.shift()!
              : world.handoff[0]!
    const exitCode = world.exits?.[command] ?? 0
    return {
      value: {
        exitCode,
        stdout: exitCode === 0 ? `${stdout}\n` : '',
        stderr: exitCode === 0 ? '' : `work-record: simulated ${command} failure\n`,
        isStdoutTruncated: false,
        isStderrTruncated: false,
      },
    }
  })
  on('command.run', (_, e) => {
    commands.push(e.command)
    return {}
  })
  on('prompt.submit', (_, e) => {
    if (e.origin.kind === 'plugin') prompts.push(e.text)
    return { text: e.text, origin: e.origin }
  })
  on('ui.log', (_, e) => {
    logs.push(e.text)
    return { value: undefined }
  })
  return { commands, prompts, logs, clock, live }
}

type Staged = ReturnType<typeof stage>

// One main-loop turn ending at `tokens` of context, then idle unless a worker
// keeps the session busy, as the engine orders them.
async function turn($: Engine, { clock, live }: Staged, tokens: number, { aborted = false, idle = true } = {}) {
  await $.session.state({ status: 'busy' })
  live.tokens = tokens
  await $.turn.complete({
    answer: '',
    durationMs: 1,
    isAborted: aborted,
    reason: aborted ? 'aborted' : 'answer',
    turnId: 't',
  })
  await $.session.measure({ context: { tokens, window: 1_000_000 }, rateLimits: [], changed: ['context'] })
  if (idle) await $.session.state({ status: 'idle' })
  await clock.advance(0)
}

async function says($: Engine, text: string, kind: PromptOrigin['kind']) {
  await $.prompt.submit({ text, wait: false, origin: { kind } as PromptOrigin })
}

const continuing = (): World => ({ check: 'continue', coordinator: 's1', revision: 3, handoff: ['missing', 'current'] })

async function started($: Engine, on: On, world: World, env: Record<string, string> = { CLAUDE_RENEWAL_TOKENS: '1000' }) {
  const staged = stage(on, world, env)
  await $.session.start({ cwd: '/w', surface: null, isInteractive: true })
  return staged
}

test("past the threshold at the coordinator's turn end: handoff, then compaction after the handoff turn, then resume", async ($, on) => {
  const staged = await started($, on, continuing())
  const { commands } = staged

  await $.session.state({ status: 'busy' })
  await $.session.measure({ context: { tokens: 1500, window: 1_000_000 }, rateLimits: [], changed: ['context'] })
  await $.session.state({ status: 'idle' })
  await staged.clock.advance(0)
  expect(commands).toEqual([])

  await turn($, staged, 1500)
  expect(commands).toEqual(['mojo-handoff'])

  await turn($, staged, 1600)
  expect(commands).toEqual(['mojo-handoff', 'compact', 'mojo-resume'])
  expect(staged.prompts).toEqual([])
})

test('the threshold defaults to 150k', async ($, on) => {
  const staged = await started($, on, { ...continuing(), handoff: ['missing'] }, {})
  await turn($, staged, 149_999)
  expect(staged.commands).toEqual([])
  await turn($, staged, 150_000)
  expect(staged.commands).toEqual(['mojo-handoff'])
})

test('below the threshold, gated, or another session coordinating: nothing runs', async ($, on) => {
  const world = continuing()
  const staged = await started($, on, world)
  await turn($, staged, 999)
  world.check = 'wait-for-human'
  await turn($, staged, 5000)
  world.check = 'continue'
  world.coordinator = 's2'
  await turn($, staged, 5000)
  expect(staged.commands).toEqual([])
})

test('without a current handoff after /mojo-handoff it never compacts, nor asks again until the record changes', async ($, on) => {
  const world = { ...continuing(), handoff: ['missing'] }
  const staged = await started($, on, world)
  await turn($, staged, 5000)
  await turn($, staged, 5000)
  expect(staged.commands).toEqual(['mojo-handoff'])
  await turn($, staged, 5000)
  expect(staged.commands).toEqual(['mojo-handoff'])

  world.revision = 4
  await turn($, staged, 5000)
  expect(staged.commands).toEqual(['mojo-handoff', 'mojo-handoff'])
})

test('a handoff already current is compacted and resumed without another', async ($, on) => {
  const staged = await started($, on, { ...continuing(), handoff: ['current'] })
  await turn($, staged, 5000)
  expect(staged.commands).toEqual(['compact', 'mojo-resume'])
})

test('after a renewal that brings the context below the threshold, it renews again past it', async ($, on) => {
  const staged = await started($, on, { ...continuing(), handoff: ['current'] })
  await turn($, staged, 5000)
  await turn($, staged, 500)
  await turn($, staged, 5000)
  expect(staged.commands).toEqual(['compact', 'mojo-resume', 'compact', 'mojo-resume'])
})

test('a renewal that leaves the context past the threshold turns renewal off for the session', async ($, on) => {
  const staged = await started($, on, { ...continuing(), handoff: ['current'] })
  await turn($, staged, 5000)
  await turn($, staged, 1200)
  await turn($, staged, 5000)
  expect(staged.commands).toEqual(['compact', 'mojo-resume'])
})

test('renewal runs while a workflow keeps the session busy', async ($, on) => {
  const staged = await started($, on, continuing())
  await $.tool.call({ tool: 'Workflow', name: 'ticket', tool_use_id: 'toolu_w' })
  await turn($, staged, 5000, { idle: false })
  expect(staged.commands).toEqual(['mojo-handoff'])
  await turn($, staged, 5100, { idle: false })
  expect(staged.commands).toEqual(['mojo-handoff', 'compact', 'mojo-resume'])
})

test("the coordinator's main turn end continues from the record", async ($, on) => {
  const world = { ...continuing(), handoff: ['missing'], next_action: 'review TASK-1 round 0', current_ticket: 'TASK-1' }
  const staged = await started($, on, world)
  await turn($, staged, 500)
  expect(staged.prompts).toHaveLength(1)
  const text = staged.prompts[0]!
  expect(text).toContain('The coordinator-renewal mod continues approved work.')
  expect(text).toContain('Continue from the work record (/store/c/work.json): next action: review TASK-1 round 0 (current ticket TASK-1).')
  expect(text).toContain('wait for or reconcile it; do not dispatch another')
  expect(text).toContain('If a human decision is needed, record a human_gate and stop.')
  expect(text).not.toContain('mojo-resume')

  // A subagent's turn end is not the coordinator's.
  await $.turn.complete({ answer: '', durationMs: 1, isAborted: false, reason: 'answer', turnId: 'a', agentId: 'a1' })
  await staged.clock.advance(0)
  expect(staged.prompts).toHaveLength(1)
})

test('a bounded change without a ticket continues without naming one', async ($, on) => {
  const staged = await started($, on, { ...continuing(), handoff: ['missing'], next_action: 'verify' })
  await turn($, staged, 500)
  expect(staged.prompts[0]).toContain('next action: verify. ')
  expect(staged.prompts[0]).not.toContain('current ticket')
})

test('a gate, finished work, no record, or another coordinator: no continuation and nothing said', async ($, on) => {
  const world: World = { ...continuing(), handoff: ['missing'] }
  const staged = await started($, on, world)
  for (const check of ['wait-for-human', 'complete']) {
    world.check = check
    await turn($, staged, 500)
  }
  world.check = 'continue'
  world.exits = { check: 3 }
  await turn($, staged, 500)
  world.exits = {}
  world.coordinator = 's2'
  await turn($, staged, 500)
  expect(staged.prompts).toEqual([])
  expect(staged.logs).toEqual([])

  world.coordinator = 's1'
  await turn($, staged, 500)
  expect(staged.prompts).toHaveLength(1)
})

test('an inconsistent record, no coordinator, or a work-record failure is said, never silent', async ($, on) => {
  const world: World = { ...continuing(), handoff: ['missing'] }
  const staged = await started($, on, world)
  world.exits = { check: 4 }
  await turn($, staged, 500)
  expect(staged.logs.at(-1)).toContain('work record is inconsistent')
  world.exits = { check: 127 }
  await turn($, staged, 500)
  expect(staged.logs.at(-1)).toContain('`work-record check` exited 127: work-record: simulated check failure')
  world.exits = { read: 5 }
  await turn($, staged, 500)
  expect(staged.logs.at(-1)).toContain('`work-record read` exited 5')
  world.exits = {}
  world.coordinator = undefined
  await turn($, staged, 500)
  expect(staged.logs.at(-1)).toContain('names no coordinator session')
  expect(staged.prompts).toEqual([])
})

test('a running background agent is waited for, a finished one is not', async ($, on) => {
  const world: World = { ...continuing(), handoff: ['missing'], agents: [{ id: 'a1', status: 'running' }] }
  const staged = await started($, on, world)
  await turn($, staged, 500)
  expect(staged.prompts).toEqual([])
  world.agents = [{ id: 'a1', status: 'completed' }]
  await says($, '<task-notification><tool-use-id>toolu_a</tool-use-id></task-notification>', 'task-notification')
  await turn($, staged, 500)
  expect(staged.prompts).toHaveLength(1)
})

test('a launched workflow is waited for until its notification', async ($, on) => {
  const staged = await started($, on, { ...continuing(), handoff: ['missing'] })
  await $.tool.call({ tool: 'Workflow', name: 'ticket', tool_use_id: 'toolu_w' })
  await turn($, staged, 500)
  await says($, '<task-notification><tool-use-id>toolu_other</tool-use-id></task-notification>', 'task-notification')
  await turn($, staged, 500)
  expect(staged.prompts).toEqual([])

  await says($, '<task-notification><tool-use-id>toolu_w</tool-use-id></task-notification>', 'task-notification')
  await turn($, staged, 500)
  expect(staged.prompts).toHaveLength(1)
})

test('a workflow stopped with TaskStop no longer holds continuation', async ($, on) => {
  const staged = await started($, on, { ...continuing(), handoff: ['missing'] })
  await $.tool.call({ tool: 'Workflow', name: 'ticket', tool_use_id: 'toolu_w' })
  await $.tool.call({ tool: 'TaskStop', task_id: 'other', tool_use_id: 'toolu_s1' })
  await turn($, staged, 500)
  expect(staged.prompts).toEqual([])

  await $.tool.call({ tool: 'TaskStop', task_id: 'w1', tool_use_id: 'toolu_s2' })
  await turn($, staged, 500)
  expect(staged.prompts).toHaveLength(1)
})

test("a human's prompt releases a workflow that was never notified", async ($, on) => {
  const staged = await started($, on, { ...continuing(), handoff: ['missing'] })
  await $.tool.call({ tool: 'Workflow', name: 'ticket', tool_use_id: 'toolu_w' })
  await turn($, staged, 500)
  expect(staged.prompts).toEqual([])

  await says($, 'go on', 'composer')
  await turn($, staged, 500)
  expect(staged.prompts).toHaveLength(1)
})

test('a workflow holding continuation is said once per hold', async ($, on) => {
  const staged = await started($, on, { ...continuing(), handoff: ['missing'] })
  await $.tool.call({ tool: 'Workflow', name: 'ticket', tool_use_id: 'toolu_w' })
  await turn($, staged, 500)
  await turn($, staged, 500)
  expect(staged.logs.filter(line => line.includes('workflow ticket (task w1)'))).toHaveLength(1)
})

test("a human's stop holds continuation until the human prompts", async ($, on) => {
  const staged = await started($, on, { ...continuing(), handoff: ['missing'] })
  await turn($, staged, 500, { aborted: true })
  await says($, '<task-notification><tool-use-id>toolu_a</tool-use-id></task-notification>', 'task-notification')
  await turn($, staged, 500)
  expect(staged.prompts).toEqual([])

  await says($, 'carry on', 'composer')
  await turn($, staged, 500)
  expect(staged.prompts).toHaveLength(1)

  // Esc between turns stops no turn, yet holds continuation as well.
  await $.session.stop({ isTurnRunning: false, source: 'user', via: 'terminal' })
  await turn($, staged, 500)
  expect(staged.prompts).toHaveLength(1)
  await says($, 'carry on', 'composer')
  await turn($, staged, 500)
  expect(staged.prompts).toHaveLength(2)
})

test('three continuations without record progress, then stop; progress or a human prompt renews the count', async ($, on) => {
  const world = { ...continuing(), handoff: ['missing'] }
  const staged = await started($, on, world)
  for (let i = 0; i < 5; i++) await turn($, staged, 500)
  expect(staged.prompts).toHaveLength(3)
  expect(staged.logs).toEqual(['stopped after 3 continuations without work-record progress (/store/c/work.json)'])

  world.revision = 4
  await turn($, staged, 500)
  expect(staged.prompts).toHaveLength(4)
  for (let i = 0; i < 3; i++) await turn($, staged, 500)
  expect(staged.prompts).toHaveLength(6)

  await says($, 'go on', 'composer')
  await turn($, staged, 500)
  expect(staged.prompts).toHaveLength(7)
  await says($, '<task-notification><tool-use-id>toolu_a</tool-use-id></task-notification>', 'task-notification')
  await turn($, staged, 500)
  expect(staged.prompts).toHaveLength(8)
})

test('a current handoff waits for renewal; once renewed from it, continuation asks for mojo-resume', async ($, on) => {
  const world: World = { ...continuing(), handoff: ['current'] }
  const staged = await started($, on, world)
  await turn($, staged, 500)
  expect(staged.prompts).toEqual([])
  expect(staged.logs.at(-1)).toContain('renew from it with /compact, then /mojo-resume')

  world.renewed = 'h1'
  await turn($, staged, 500)
  expect(staged.prompts).toHaveLength(1)
  expect(staged.prompts[0]).toContain('it was not consumed: invoke the mojo-resume skill')
  expect(staged.prompts[0]).toContain('next action: implement TASK-1')
})

test('past the threshold the turn end is not continued and renewal runs instead', async ($, on) => {
  const staged = await started($, on, continuing())
  await turn($, staged, 1500)
  expect(staged.prompts).toEqual([])
  expect(staged.commands).toEqual(['mojo-handoff'])
  // The handoff turn is renewal's, not continued either.
  await turn($, staged, 1600)
  expect(staged.prompts).toEqual([])
  expect(staged.commands).toEqual(['mojo-handoff', 'compact', 'mojo-resume'])
})
