/**
 * test-mojo-ticket-workflow.test.ts
 *
 * The per-ticket workflow script mojo-implement runs: it dispatches the
 * implementer and reviewer role agents and returns their reports, replaces
 * an implementer stopped at its turn cap with a fresh one, ends at a gate
 * or the ticket's completion, runs the repository's saved steps, and
 * bounds correction rounds. Claude Code's workflow hooks are stubbed; the
 * running-system proof is a headless Claude Code run of the same script.
 */

import { describe, expect, it } from "bun:test";
import { join } from "node:path";

const script = await Bun.file(join(import.meta.dir, "..", "agents", "skills", "mojo-implement", "ticket.js")).text();
const AsyncFunction = Object.getPrototypeOf(async () => {}).constructor;
const body = new AsyncFunction("args", "agent", "workflow", "log", "phase", script.replace("export const meta", "const meta"));

type Call = { prompt: string; agentType?: string };
type Step = { name: string; args: unknown };

// Runs the script with each agent type answering from its queue of replies
// and saved workflows answering from `saved`; an unknown name throws as
// Claude Code's workflow() does.
async function run(
  args: Record<string, unknown>,
  replies: Record<string, string[]>,
  saved: Record<string, unknown> = {},
) {
  const calls: Call[] = [];
  const steps: Step[] = [];
  const agent = async (prompt: string, opts: { agentType?: string } = {}) => {
    calls.push({ prompt, agentType: opts.agentType });
    const queue = replies[opts.agentType ?? ""];
    if (!queue?.length) throw new Error(`no reply left for ${opts.agentType}`);
    return queue.shift();
  };
  const workflow = async (name: string, stepArgs: unknown) => {
    steps.push({ name, args: stepArgs });
    if (!(name in saved)) throw new Error(`workflow('${name}'): no workflow with that name. Available: deep-research`);
    return saved[name];
  };
  const result = await body(
    { ticket: "TASK-1", report: "/reports/TASK-1.md", round: 0, implementerBrief: "IMPLEMENT", reviewerBrief: "REVIEW", fixBrief: "FIX", ...args },
    agent,
    workflow,
    () => {},
    () => {},
  );
  return { result, calls, steps };
}

const pass = "Verdict: every item proven at its stated level";
const blocking = "Verdict: blocking items remain\nFinding: x";

describe("ticket workflow", () => {
  it("dispatches the role agents and returns their reports", async () => {
    const { result, calls } = await run({}, { implementer: ["did it\nStatus: done"], reviewer: [pass] });
    expect(calls.map((c) => c.agentType)).toEqual(["implementer", "reviewer"]);
    expect(calls.map((c) => c.prompt)).toEqual(["IMPLEMENT", "REVIEW"]);
    expect(result).toMatchObject({ status: "done", round: 0 });
    expect(result.reports).toEqual([
      { role: "implementer", round: 0, report: "did it\nStatus: done" },
      { role: "reviewer", round: 0, report: pass },
    ]);
  });

  it("replaces a capped implementer with a fresh one pointed at Git and the report", async () => {
    const { result, calls } = await run({}, { implementer: ["", "Status: done"], reviewer: [pass] });
    expect(calls.map((c) => c.agentType)).toEqual(["implementer", "implementer", "reviewer"]);
    expect(calls[1].prompt).toStartWith("IMPLEMENT\n\n1 earlier implementer run(s)");
    expect(calls[1].prompt).toContain("Continue their work from Git");
    expect(calls[1].prompt).toContain("/reports/TASK-1.md");
    expect(result.status).toBe("done");
  });

  it("returns to the coordinator rather than finishing when every implementer is capped", async () => {
    const { result, calls } = await run({ caps: 2 }, { implementer: ["", ""] });
    expect(calls).toHaveLength(2);
    expect(result).toMatchObject({ status: "reconcile", reason: "implementer stopped at its turn cap 2 times" });
  });

  it("ends at an implementer's gate without steps or review", async () => {
    const { result, calls, steps } = await run({}, { implementer: ["Status: gate: pick a license"] }, { "mojo-ticket-step": {} });
    expect(calls).toHaveLength(1);
    expect(steps).toEqual([]);
    expect(result).toMatchObject({ status: "gate", reason: "pick a license" });
  });

  it("returns an unreadable implementer status to the coordinator", async () => {
    const { result, calls } = await run({}, { implementer: ["no status line"] });
    expect(calls).toHaveLength(1);
    expect(result.status).toBe("reconcile");
  });

  it("runs the named steps and the repository's mojo-ticket-step before review", async () => {
    const { result, steps } = await run(
      { steps: ["record-demo"] },
      { implementer: ["Status: done"], reviewer: [pass] },
      { "record-demo": { demo: "d.gif" }, "mojo-ticket-step": { evidence: true } },
    );
    expect(steps).toEqual([
      { name: "record-demo", args: { ticket: "TASK-1", report: "Status: done" } },
      { name: "mojo-ticket-step", args: { ticket: "TASK-1", report: "Status: done" } },
    ]);
    expect(result.steps).toEqual([
      { name: "record-demo", result: { demo: "d.gif" } },
      { name: "mojo-ticket-step", result: { evidence: true } },
    ]);
  });

  it("skips a missing mojo-ticket-step but not a missing named step", async () => {
    const skipped = await run({}, { implementer: ["Status: done"], reviewer: [pass] });
    expect(skipped.result).toMatchObject({ status: "done", steps: [] });

    const missing = await run({ steps: ["nope"] }, { implementer: ["Status: done"] });
    expect(missing.result.status).toBe("reconcile");
    expect(missing.calls).toHaveLength(1);
  });

  it("ends at a step's gate before review", async () => {
    const { result, calls } = await run({}, { implementer: ["Status: done"] }, { "mojo-ticket-step": { gate: "demo failed" } });
    expect(calls).toHaveLength(1);
    expect(result).toMatchObject({ status: "gate", reason: "mojo-ticket-step: demo failed" });
  });

  it("ends at a gate when the reviewer gives no verdict", async () => {
    const { result } = await run({}, { implementer: ["Status: done"], reviewer: [""] });
    expect(result).toMatchObject({ status: "gate", reason: "TASK-1: the reviewer gave no verdict (turn cap or failure)" });
  });

  it("corrects blocking findings with a fix implementer and no re-review", async () => {
    const { result, calls } = await run({}, { implementer: ["Status: done", "Status: proven"], reviewer: [blocking] });
    expect(calls.map((c) => c.agentType)).toEqual(["implementer", "reviewer", "implementer"]);
    expect(calls[2].prompt).toBe(`FIX\n\nCorrection round 1 of 3. Open findings and proposals:\n\n${blocking}`);
    expect(result).toMatchObject({ status: "done", round: 1 });
  });

  it("stops at the bound with a gate after the last correction round", async () => {
    const { result, calls } = await run(
      { round: 1 },
      { implementer: ["Status: done", "Status: blocking\nleft: a", "Status: blocking\nleft: b"], reviewer: [blocking] },
    );
    expect(calls).toHaveLength(4);
    expect(calls[3].prompt).toContain("Correction round 3 of 3. Open findings and proposals:\n\nStatus: blocking\nleft: a");
    expect(result).toMatchObject({
      status: "gate",
      round: 3,
      reason: "TASK-1: unresolved blocking findings after 3 correction rounds; see /reports/TASK-1.md",
    });
  });

  it("goes straight to correction with the coordinator's findings", async () => {
    const { result, calls } = await run({ round: 1, findings: "confirmed: y" }, { implementer: ["Status: proven"] });
    expect(calls).toHaveLength(1);
    expect(calls[0].prompt).toContain("Correction round 2 of 3. Open findings and proposals:\n\nconfirmed: y");
    expect(result).toMatchObject({ status: "done", round: 2 });
  });

  it("dispatches general-purpose agents where the role agents are not installed", async () => {
    const { calls } = await run(
      { implementerType: "general-purpose", reviewerType: "general-purpose" },
      { "general-purpose": ["Status: done", pass] },
    );
    expect(calls.map((c) => c.agentType)).toEqual(["general-purpose", "general-purpose"]);
  });
});
