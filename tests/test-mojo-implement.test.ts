/**
 * test-mojo-implement.test.ts
 *
 * The mojo-implement entry skill's initialization lists the approved set
 * in the work record, reports a missing/inconsistent record without
 * failing the skill load, and records the session that loads it as the
 * coordinator's. This repository's tracker doc selects the next unblocked
 * approved ticket, reports completion once every approved ticket is Done,
 * and verifies a ticket closes in the commit that completes its work.
 */

import { afterAll, beforeAll, describe, expect, it, setDefaultTimeout } from "bun:test";
import { execFile } from "node:child_process";
import { cp, mkdir, mkdtemp, readFile, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { promisify } from "node:util";

const execFileAsync = promisify(execFile);

// Each scope's setup runs several Backlog.md CLI calls, which exceed the 5s default.
setDefaultTimeout(60_000);

const root = join(import.meta.dir, "..");

let dir: string;
let env: NodeJS.ProcessEnv;

async function sh(cwd: string, cmd: string, ...args: string[]): Promise<string> {
  return (await execFileAsync(cmd, args, { cwd, env })).stdout;
}

// Only the initialization output, which temper prints before the body.
// A session id stands for the one Claude substitutes for ${CLAUDE_SESSION_ID};
// without one the variable is unset, as under temper or OpenCode.
async function render(cwd: string, session?: string): Promise<string> {
  const { CLAUDE_SESSION_ID: _, ...rest } = env;
  const out = (
    await execFileAsync("bash", [join(root, "tools", "temper"), "mojo-implement"], {
      cwd,
      env: session === undefined ? rest : { ...rest, CLAUDE_SESSION_ID: session },
    })
  ).stdout;
  return out.slice(0, out.indexOf("# mojo-implement"));
}

async function repo(name: string, backlog = true): Promise<string> {
  const path = join(dir, name);
  await mkdir(path);
  await sh(path, "git", "init", "-q", "-b", "main");
  await sh(path, "git", "commit", "-q", "--allow-empty", "-m", "root");
  if (backlog) {
    await sh(path, "backlog", "init", name, "--defaults", "--agent-instructions", "none");
    await sh(path, "backlog", "config", "set", "remoteOperations", "false");
    await sh(path, "backlog", "config", "set", "checkActiveBranches", "false");
  }
  return path;
}

// Runs the bash block of one of this repository's tracker doc operations.
async function tracker(cwd: string, operation: string, values: Record<string, string>) {
  const doc = await Bun.file(join(root, "docs", "agents", "issue-tracker.md")).text();
  const at = doc.indexOf(`### ${operation}\n`);
  const block = at < 0 ? null : doc.slice(at).match(/```bash\n([\s\S]*?)```/);
  if (!block) throw new Error(`no commands for "${operation}" in the tracker doc`);
  const script = Object.entries(values).reduce((text, [key, value]) => text.replaceAll(key, value), block[1]);
  return sh(cwd, "bash", "-euo", "pipefail", "-c", script);
}

async function record(cwd: string, filter: string, ...args: string[]) {
  await sh(cwd, "work-record", "record", filter, ...args);
}

// Runs the skill's own "Record the dispatch" commands for a ticket.
async function dispatch(cwd: string, ticket: string) {
  const skill = await readFile(join(root, "agents", "skills", "mojo-implement", "SKILL.md"), "utf8");
  const block = skill.match(/\*\*Record the dispatch\.\*\*[\s\S]*?```bash\n([\s\S]*?)```/);
  if (!block) throw new Error("dispatch commands not found in SKILL.md");
  await sh(cwd, "bash", "-euo", "pipefail", "-c", block[1].replaceAll("TASK-N", ticket));
}

beforeAll(async () => {
  dir = await mkdtemp(join(tmpdir(), "mojo-implement-"));
  const home = join(dir, "home");
  const bin = join(dir, "bin");
  await mkdir(join(home, ".agents", "skills"), { recursive: true });
  await cp(join(root, "agents", "skills", "mojo-implement"), join(home, ".agents", "skills", "mojo-implement"), {
    recursive: true,
  });
  await mkdir(bin);
  await symlink(join(root, "tools", "work-record"), join(bin, "work-record"));
  env = {
    ...process.env,
    HOME: home,
    PATH: `${bin}:${process.env.PATH}`,
    WORK_RECORD_HOME: join(dir, "store"),
    GIT_AUTHOR_NAME: "t",
    GIT_AUTHOR_EMAIL: "t@example.com",
    GIT_COMMITTER_NAME: "t",
    GIT_COMMITTER_EMAIL: "t@example.com",
  };
});

afterAll(async () => {
  await rm(dir, { recursive: true, force: true }).catch(() => { });
});

describe("absent state", () => {
  it("reports a missing record", async () => {
    const out = await render(await repo("no-record"));
    expect(out).toContain("work-record: no record for");
    expect(out).toContain("No approved ticket set");
    expect(out).not.toContain("Command execution failed");
  });

  it("reports an inconsistent record", async () => {
    const path = await repo("inconsistent");
    const file = (await sh(path, "work-record", "path")).trim();
    await mkdir(join(file, ".."), { recursive: true });
    await writeFile(file, "{}\n");
    const out = await render(path);
    expect(out).toContain("inconsistent record");
    expect(out).toContain("No approved ticket set");
    expect(out).not.toContain("Command execution failed");
  });
});

describe("coordinator session", () => {
  let path: string;
  const read = async () => JSON.parse(await sh(path, "work-record", "read"));

  beforeAll(async () => {
    path = await repo("session");
  });

  it("records nothing without a record", async () => {
    const out = await render(path, "s1");
    expect(out).toContain("work-record: no record for");
    expect(out).not.toContain("Command execution failed");
  });

  it("records the session that loads it", async () => {
    await sh(path, "work-record", "init", '.next_action = "select next ticket"');
    const out = await render(path, "s1");
    expect(out).toContain('"session_id": "s1"');
    expect((await read()).coordinator).toEqual({ session_id: "s1" });
  });

  it("leaves the record unchanged when the session is already recorded", async () => {
    const before = (await read()).revision;
    await render(path, "s1");
    expect((await read()).revision).toBe(before);
  });

  it("records a new session in place of the old one", async () => {
    await render(path, "s2");
    expect((await read()).coordinator).toEqual({ session_id: "s2" });
  });

  it("records nothing when no session id is substituted", async () => {
    const before = await read();
    const out = await render(path);
    expect(out).not.toContain("Command execution failed");
    expect(await read()).toEqual(before);
  });
});

describe("approved ticket progression", () => {
  let path: string;
  const list = (ids = "task-2 TASK-3") => tracker(path, "List a ticket set's status and blockers", { "<ticket IDs, in order>": ids });

  beforeAll(async () => {
    path = await repo("progression");
    await sh(path, "backlog", "task", "create", "Unrelated ready work");
    await sh(path, "backlog", "task", "create", "Greeting");
    await sh(path, "backlog", "task", "create", "Farewell", "--dep", "task-2");
    await sh(path, "work-record", "init", '.next_action = "select next ticket" | .artifacts.tickets = $t', "--argjson", "t", '["task-2","TASK-3"]');
  });

  it("lists the approved tickets from the record in approved order", async () => {
    const out = await render(path);
    expect(out).toContain("Approved tickets, in approved order:\n  task-2\n  TASK-3\n");
    expect(out).not.toContain("Command execution failed");
  });

  it("selects the first unblocked approved ticket, ignoring other ready work", async () => {
    const out = await list();
    expect(out).toContain("TASK-2  To Do, unblocked  Greeting");
    expect(out).toContain("TASK-3  To Do, blocked  Farewell");
    expect(out).not.toContain("TASK-1");
    expect(out).toContain("Next unblocked ticket: TASK-2 - Greeting");
  });

  it("names an approved ticket the tracker does not know", async () => {
    expect(await list("task-2 TASK-3 TASK-9")).toContain("  TASK-9  not found");
  });

  it("advances to the ticket its completion unblocked", async () => {
    await sh(path, "backlog", "task", "edit", "2", "--status", "Done");
    const out = await list();
    expect(out).toContain("TASK-2  Done  Greeting");
    expect(out).toContain("Next unblocked ticket: TASK-3 - Farewell");
  });

  it("reports completion when every approved ticket is Done", async () => {
    await sh(path, "backlog", "task", "edit", "3", "--status", "Done");
    expect(await list()).toContain("Next unblocked ticket: none; all 2 tickets are Done.");
  });

  it("counts an approved ticket moved to the completed folder as Done", async () => {
    await sh(path, "backlog", "task", "complete", "2");
    const out = await list();
    expect(out).toContain("TASK-2  Done  Greeting");
    expect(out).toContain("Next unblocked ticket: none; all 2 tickets are Done.");
  });

  it("requires the ticket to close in the commit that completes its work", async () => {
    const closing = await repo("closing");
    await sh(closing, "backlog", "task", "create", "Greeting");
    await sh(closing, "git", "add", "-A");
    await sh(closing, "git", "commit", "-q", "-m", "add ticket");
    const base = (await sh(closing, "git", "rev-parse", "HEAD")).trim();
    const check = () => tracker(closing, "Verify the close sits in the completing commit", { "<id>": "TASK-1", "<base>": base });
    const commit = async (message: string, ...paths: string[]) => {
      await sh(closing, "git", "add", ...paths);
      await sh(closing, "git", "commit", "-q", "-m", message);
      return (await sh(closing, "git", "rev-parse", "HEAD")).trim();
    };

    await writeFile(join(closing, "greeting"), "hello\n");
    await commit("feat: greet", "greeting");
    await sh(closing, "backlog", "task", "edit", "1", "--status", "Done");
    await commit("chore: close TASK-1", "backlog");
    await expect(check()).rejects.toThrow();

    await sh(closing, "git", "reset", "-q", "--hard", base);
    await writeFile(join(closing, "greeting"), "hello\n");
    await sh(closing, "backlog", "task", "edit", "1", "--status", "Done");
    const work = await commit("feat: greet", "greeting", "backlog");
    expect((await check()).trim()).toBe(work);
  });

  it("selects no ticket while backlog commits ticket changes on its own", async () => {
    await sh(path, "backlog", "config", "set", "autoCommit", "true");
    const out = await list();
    await sh(path, "backlog", "config", "set", "autoCommit", "false");
    expect(out).toContain("backlog autoCommit is on");
    expect(out).not.toContain("Next unblocked ticket");
  });

  it("names approved tickets blocked outside the approved set", async () => {
    await sh(path, "backlog", "task", "create", "Waits on unrelated", "--dep", "task-1");
    expect(await list("task-2 TASK-3 TASK-4")).toContain("Next unblocked ticket: none; remaining tickets are blocked or missing: TASK-4");
  });
});

describe("review scope", () => {
  let path: string;
  let base: string;

  beforeAll(async () => {
    path = await repo("review-scope");
    await sh(path, "backlog", "task", "create", "Greeting");
    await sh(path, "work-record", "init", '.next_action = "select next ticket" | .artifacts.tickets = $t', "--argjson", "t", '["TASK-1"]');
    base = (await sh(path, "git", "rev-parse", "HEAD")).trim();
  });

  it("has none before a ticket is dispatched", async () => {
    expect(await render(path)).toContain("Review scope:\n  none\n");
  });

  it("starts the dispatched ticket at HEAD with no correction rounds", async () => {
    await dispatch(path, "TASK-1");
    const out = await render(path);
    expect(out).toContain(`TASK-1: base ${base} (0 commits to HEAD)`);
    expect(out).toContain("Correction round: 0");
  });

  it("keeps the base and round when the same ticket is re-dispatched", async () => {
    await sh(path, "git", "commit", "-q", "--allow-empty", "-m", "greeting");
    await record(path, ".correction_round = 2");
    await dispatch(path, "TASK-1");
    const out = await render(path);
    expect(out).toContain(`TASK-1: base ${base} (1 commits to HEAD)`);
    expect(out).toContain("Correction round: 2");
  });

  it("asks for a base the report does not record or Git cannot resolve", async () => {
    const report = JSON.parse(await sh(path, "work-record", "read")).artifacts.reports["TASK-1"];
    await writeFile(report, "implementer report\n");
    expect(await render(path)).toContain("TASK-1: no review base recorded");

    await writeFile(report, "Base: 0000000000000000000000000000000000000000\n");
    expect(await render(path)).toContain("does not resolve; reconcile before reviewing");
  });

  it("adds a base to an existing report without one, keeping its content", async () => {
    const report = JSON.parse(await sh(path, "work-record", "read")).artifacts.reports["TASK-1"];
    await writeFile(report, "implementer report\n");
    await dispatch(path, "TASK-1");
    const head = (await sh(path, "git", "rev-parse", "HEAD")).trim();
    expect(await readFile(report, "utf8")).toBe(`Base: ${head}\nimplementer report\n`);
  });
});
