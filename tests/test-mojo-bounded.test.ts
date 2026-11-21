/**
 * test-mojo-bounded.test.ts
 *
 * The mojo-bounded entry skill's initialization shows the bounded change's
 * contract, review base, and correction round from the work record, reports
 * a missing or inconsistent record or one holding other work without
 * failing the skill load, and records the session that loads it as the one
 * the coordinator-renewal mod continues, but only for a bounded record.
 */

import { afterAll, beforeAll, describe, expect, it } from "bun:test";
import { execFile } from "node:child_process";
import { cp, mkdir, mkdtemp, readFile, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { promisify } from "node:util";

const execFileAsync = promisify(execFile);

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
    await execFileAsync("bash", [join(root, "tools", "temper"), "mojo-bounded"], {
      cwd,
      env: session === undefined ? rest : { ...rest, CLAUDE_SESSION_ID: session },
    })
  ).stdout;
  return out.slice(0, out.indexOf("# mojo-bounded"));
}

async function repo(name: string): Promise<string> {
  const path = join(dir, name);
  await mkdir(path);
  await sh(path, "git", "init", "-q", "-b", "main");
  await sh(path, "git", "commit", "-q", "--allow-empty", "-m", "root");
  return path;
}

async function record(cwd: string, filter: string, ...args: string[]) {
  await sh(cwd, "work-record", "record", filter, ...args);
}

const read = async (cwd: string) => JSON.parse(await sh(cwd, "work-record", "read"));

// Runs the first bash block the skill documents after a bold label, with
// the session id Claude would substitute.
async function documented(cwd: string, label: string, session: string) {
  const skill = await readFile(join(root, "agents", "skills", "mojo-bounded", "SKILL.md"), "utf8");
  const at = skill.indexOf(`**${label}**`);
  const block = at < 0 ? null : skill.slice(at).match(/```bash\n([\s\S]*?)```/);
  if (!block) throw new Error(`no commands after "${label}" in SKILL.md`);
  return sh(cwd, "bash", "-euo", "pipefail", "-c", block[1].replaceAll("${CLAUDE_SESSION_ID}", session));
}

// Writes the contract where the skill says, then records it as documented.
async function start(cwd: string, session: string) {
  const contract = join((await sh(cwd, "work-record", "path")).trim(), "..", "contract.md");
  await mkdir(join(contract, ".."), { recursive: true });
  await writeFile(contract, "# Contract: greet\n");
  await documented(cwd, "Record the contract.", session);
}

beforeAll(async () => {
  dir = await mkdtemp(join(tmpdir(), "mojo-bounded-"));
  const home = join(dir, "home");
  const bin = join(dir, "bin");
  await mkdir(join(home, ".agents", "skills"), { recursive: true });
  await cp(join(root, "agents", "skills", "mojo-bounded"), join(home, ".agents", "skills", "mojo-bounded"), {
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
  it("loads outside a repository", async () => {
    const path = join(dir, "plain");
    await mkdir(path);
    const out = await render(path);
    expect(out).toContain("HEAD: none");
    expect(out).not.toContain("Command execution failed");
  });

  it("reports a missing record", async () => {
    const out = await render(await repo("no-record"), "s1");
    expect(out).toContain("work-record: no record for");
    expect(out).toContain("Bounded change:\n  none: no consistent work record");
    expect(out).not.toContain("Command execution failed");
  });

  it("reports an inconsistent record", async () => {
    const path = await repo("inconsistent");
    const file = (await sh(path, "work-record", "path")).trim();
    await mkdir(join(file, ".."), { recursive: true });
    await writeFile(file, "{}\n");
    const out = await render(path);
    expect(out).toContain("inconsistent record");
    expect(out).toContain("none: no consistent work record");
    expect(out).not.toContain("Command execution failed");
  });
});

describe("other work in the checkout", () => {
  it("is reported and never claimed for this session", async () => {
    const path = await repo("coordinated");
    await sh(path, "work-record", "init", '.next_action = "select next ticket" | .coordinator.session_id = "c1"');
    const before = await read(path);
    const out = await render(path, "s1");
    expect(out).toContain("none: this checkout's work record holds other work.");
    expect(await read(path)).toEqual(before);
  });
});

describe("bounded change", () => {
  let path: string;
  let base: string;

  beforeAll(async () => {
    path = await repo("bounded");
    base = (await sh(path, "git", "rev-parse", "HEAD")).trim();
    await start(path, "s1");
  });

  it("records the contract, the report's base, and the session the mod continues", async () => {
    const r = await read(path);
    expect(r.next_action).toBe("implement");
    expect(r.current_ticket).toBeNull();
    expect(r.coordinator).toEqual({ session_id: "s1" });
    expect(await readFile(r.artifacts.reports.bounded, "utf8")).toBe(`Base: ${base}\n`);
    expect(await sh(path, "work-record", "check")).toBe("continue\n");

    const out = await render(path);
    expect(out).toContain(`Contract: ${r.artifacts.contract}\n`);
    expect(out).toContain(`Base: ${base} (0 commits to HEAD)`);
    expect(out).toContain("Correction round: 0 of 3");
  });

  it("refuses to start over an existing record", async () => {
    await expect(start(path, "s2")).rejects.toThrow("record already exists");
    expect((await read(path)).coordinator).toEqual({ session_id: "s1" });
  });

  it("leaves the record unchanged when the session is already recorded", async () => {
    const before = (await read(path)).revision;
    await render(path, "s1");
    expect((await read(path)).revision).toBe(before);
  });

  it("records a new session in place of the old one, as after renewal", async () => {
    await render(path, "s2");
    expect((await read(path)).coordinator).toEqual({ session_id: "s2" });
  });

  it("counts commits since the base and hands unresolved findings to the human at the third round", async () => {
    await sh(path, "git", "commit", "-q", "--allow-empty", "-m", "greet");
    await record(path, ".correction_round = 3");
    const out = await render(path);
    expect(out).toContain(`Base: ${base} (1 commits to HEAD)`);
    expect(out).toContain("Correction round: 3 of 3; unresolved blocking findings go to the human.");
  });

  it("asks to reconcile a missing contract or a base the report does not record or Git cannot resolve", async () => {
    const r = await read(path);
    await writeFile(r.artifacts.contract, "");
    await writeFile(r.artifacts.reports.bounded, "verification\n");
    let out = await render(path);
    expect(out).toContain("is missing or empty; reconcile before continuing.");
    expect(out).toContain("No review base recorded in");

    await writeFile(r.artifacts.reports.bounded, "Base: 0000000000000000000000000000000000000000\n");
    out = await render(path);
    expect(out).toContain("does not resolve; reconcile before reviewing.");
    expect(out).not.toContain("Command execution failed");
  });
});
