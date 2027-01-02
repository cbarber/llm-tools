/**
 * test-mojo-init.test.ts
 *
 * The mojo-init skill's initialization summarizes this checkout's work
 * record when one exists, skips a checkout without one silently, reports
 * an inconsistent record, never fails the skill load, and never writes
 * the record.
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
async function render(cwd: string): Promise<string> {
  const out = await sh(cwd, "bash", join(root, "tools", "temper"), "mojo-init");
  return out.slice(0, out.indexOf("# mojo-init"));
}

async function repo(name: string): Promise<string> {
  const path = join(dir, name);
  await mkdir(path);
  await sh(path, "git", "init", "-q", "-b", "main");
  await sh(path, "git", "commit", "-q", "--allow-empty", "-m", "root");
  return path;
}

beforeAll(async () => {
  dir = await mkdtemp(join(tmpdir(), "mojo-init-"));
  const home = join(dir, "home");
  const bin = join(dir, "bin");
  await mkdir(join(home, ".agents", "skills"), { recursive: true });
  await cp(join(root, "agents", "skills", "mojo-init"), join(home, ".agents", "skills", "mojo-init"), {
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

describe("work record summary", () => {
  it("skips a checkout without a record", async () => {
    const out = await render(await repo("no-record"));
    expect(out).toContain("Git status:");
    expect(out).not.toContain("Work record");
    expect(out).not.toContain("no record for");
    expect(out).not.toContain("Command execution failed");
  });

  it("summarizes the record without writing it", async () => {
    const path = await repo("record");
    await sh(path, "work-record", "init", '.current_ticket = "TASK-2" | .next_action = "review TASK-2 round 1" | .correction_round = 1');
    const file = (await sh(path, "work-record", "path")).trim();
    const before = await readFile(file, "utf8");

    const out = await render(path);
    expect(out).toContain(`Work record (${file}):`);
    expect(out).toContain("  current_ticket: TASK-2");
    expect(out).toContain("  next_action: review TASK-2 round 1");
    expect(out).toContain("  human_gate: null");
    expect(out).toContain("  correction_round: 1");
    expect(out).toContain("  complete: false");
    expect(out).not.toContain("Command execution failed");
    expect(await readFile(file, "utf8")).toBe(before);
  });

  it("shows a pending human gate", async () => {
    const path = await repo("gate");
    await sh(path, "work-record", "init", '.human_gate = "approve the design"');
    expect(await render(path)).toContain("  human_gate: approve the design");
  });

  it("reports an inconsistent record without failing", async () => {
    const path = await repo("inconsistent");
    const file = (await sh(path, "work-record", "path")).trim();
    await mkdir(join(file, ".."), { recursive: true });
    await writeFile(file, "{}\n");
    const out = await render(path);
    expect(out).toContain("inconsistent record");
    expect(out).not.toContain("Command execution failed");
  });
});
