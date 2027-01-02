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

// Runs the first bash block the skill documents after a bold label.
async function documented(cwd: string, label: string, ticket = "") {
  const skill = await readFile(join(root, "agents", "skills", "mojo-implement", "SKILL.md"), "utf8");
  const at = skill.indexOf(`**${label}**`);
  const block = at < 0 ? null : skill.slice(at).match(/```bash\n([\s\S]*?)```/);
  if (!block) throw new Error(`no commands after "${label}" in SKILL.md`);
  return sh(cwd, "bash", "-euo", "pipefail", "-c", block[1].replaceAll("TASK-N", ticket));
}

async function dispatch(cwd: string, ticket: string) {
  await documented(cwd, "Record the dispatch.", ticket);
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
    expect(out).toContain("Correction round: 0 of 3");
  });

  it("keeps the base and round when the same ticket is re-dispatched", async () => {
    await sh(path, "git", "commit", "-q", "--allow-empty", "-m", "greeting");
    await record(path, ".correction_round = 2");
    await dispatch(path, "TASK-1");
    const out = await render(path);
    expect(out).toContain(`TASK-1: base ${base} (1 commits to HEAD)`);
    expect(out).toContain("Correction round: 2 of 3");
  });

  it("hands unresolved findings to the human at the third round", async () => {
    await record(path, ".correction_round = 3");
    expect(await render(path)).toContain("Correction round: 3 of 3, the last; items its re-run leaves open go to the human.");

    await record(path, '.human_gate = "TASK-1: unresolved blocking findings after 3 correction rounds; see r"');
    expect(await render(path)).toContain("Correction round: 3 of 3, bound reached; unresolved blocking findings go to the human.");
    await record(path, ".human_gate = null");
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

describe("integrated review scope", () => {
  let path: string;
  let base: string;

  beforeAll(async () => {
    path = await repo("integrated");
    await sh(path, "backlog", "task", "create", "Greeting");
    await sh(path, "backlog", "task", "create", "Farewell");
    await sh(path, "work-record", "init", '.next_action = "select next ticket" | .artifacts.tickets = $t', "--argjson", "t", '["task-1","TASK-2"]');
    base = (await sh(path, "git", "rev-parse", "HEAD")).trim();
    for (const ticket of ["TASK-1", "TASK-2"]) {
      await dispatch(path, ticket);
      await sh(path, "git", "commit", "-q", "--allow-empty", "-m", ticket);
      await record(path, ".correction_round = 1");
    }
    await record(path, '.current_ticket = null | .next_action = "select next ticket"');
  });

  it("spans every approved ticket from the first ticket's base with its own round count", async () => {
    await documented(path, "All approved tickets closed:");
    const out = await render(path);
    expect(out).toContain(`integrated: base ${base} (2 commits to HEAD)`);
    expect(out).toContain("Correction round: 0 of 3");
    const report = JSON.parse(await sh(path, "work-record", "read")).artifacts.reports.integrated;
    expect(await readFile(report, "utf8")).toStartWith(`Base: ${base}\n`);
  });

  it("keeps its round when re-entered after renewal", async () => {
    await record(path, ".correction_round = 2");
    await documented(path, "All approved tickets closed:");
    expect(await render(path)).toContain("Correction round: 2 of 3");
  });
});

describe("proposal cleanup", () => {
  it("removes every round's proposal worktree and branch of the scope, and nothing else", async () => {
    const path = await repo("cleanup", false);
    const worktrees = join(dir, "cleanup-worktrees");
    for (const branch of ["review/TASK-1-r0", "review/TASK-1-r1", "review/TASK-10-r0"]) {
      await sh(path, "git", "worktree", "add", "-q", "-b", branch, join(worktrees, branch.replace("/", "-")));
    }
    // An uncommitted reviewer leftover must not keep its worktree registered.
    await writeFile(join(worktrees, "review-TASK-1-r1", "scratch"), "x\n");

    const skill = await readFile(join(root, "agents", "skills", "mojo-implement", "SKILL.md"), "utf8");
    const block = skill.slice(skill.indexOf("**Clean up**")).match(/```bash\n([\s\S]*?)```/)![1];
    await sh(path, "bash", "-euo", "pipefail", "-c", block.replaceAll("<scope>", "TASK-1"));

    expect((await sh(path, "git", "branch", "--format=%(refname:short)")).trim().split("\n")).toEqual([
      "main",
      "review/TASK-10-r0",
    ]);
    const listed = await sh(path, "git", "worktree", "list", "--porcelain");
    expect(listed).not.toContain("review-TASK-1-");
    expect(listed).toContain("review-TASK-10-r0");
  });
});

describe("fold", () => {
  // Runs the documented fold from base; resolves to whether its check passed.
  async function fold(cwd: string, base: string, label = "Fold**"): Promise<boolean> {
    const skill = await readFile(join(root, "agents", "skills", "mojo-implement", "SKILL.md"), "utf8");
    const block = skill.slice(skill.indexOf(`**${label}`)).match(/```bash\n([\s\S]*?)```/);
    if (!block) throw new Error(`no commands after "${label}" in SKILL.md`);
    try {
      await sh(cwd, "bash", "-euo", "pipefail", "-c", block[1].replaceAll("<base>", base));
      return true;
    } catch {
      return false;
    }
  }

  async function commit(cwd: string, file: string, content: string, ...args: string[]): Promise<string> {
    await writeFile(join(cwd, file), content);
    await sh(cwd, "git", "add", file);
    await sh(cwd, "git", "commit", "-q", ...(args.length ? args : ["-m", `add ${file}`]));
    return (await sh(cwd, "git", "rev-parse", "HEAD")).trim();
  }

  const head = async (cwd: string, rev = "HEAD") => (await sh(cwd, "git", "rev-parse", rev)).trim();
  const subjects = async (cwd: string, base: string) => (await sh(cwd, "git", "log", "--format=%s", `${base}..HEAD`)).trim().split("\n");

  it("folds fixups into their owning commits and keeps the tree", async () => {
    const path = await repo("fold", false);
    const base = await head(path);
    const owner = await commit(path, "a", "1\n");
    await commit(path, "b", "1\n");
    await commit(path, "a", "2\n", `--fixup=${owner}`);
    const tree = await head(path, "HEAD^{tree}");

    expect(await fold(path, base)).toBe(true);
    expect(await subjects(path, base)).toEqual(["add b", "add a"]);
    expect(await head(path, "HEAD^{tree}")).toBe(tree);
  });

  it("drops a fixup that fails verification and keeps the others", async () => {
    const path = await repo("drop", false);
    const base = await head(path);
    const owner = await commit(path, "a", "1\n");
    await commit(path, "b", "1\n");
    await commit(path, "a", "2\n", `--fixup=${owner}`);
    const failing = await commit(path, "b", "2\n", "-m", "fixup! add b");
    await commit(path, "c", "1\n", `--fixup=${owner}`);

    const skill = await readFile(join(root, "agents", "skills", "mojo-implement", "SKILL.md"), "utf8");
    const block = skill.slice(skill.indexOf("**Verify:**")).match(/```bash\n([\s\S]*?)```/)![1];
    await sh(path, "bash", "-euo", "pipefail", "-c", block.replaceAll("<fixup SHA>", failing));

    expect(await subjects(path, base)).toEqual(["fixup! add a", "fixup! add a", "add b", "add a"]);
    expect(await readFile(join(path, "a"), "utf8")).toBe("2\n");
    expect(await readFile(join(path, "b"), "utf8")).toBe("1\n");
    expect(await fold(path, base)).toBe(true);
  });

  it("fails when a fixup is left unfolded", async () => {
    const path = await repo("fold-unfolded", false);
    const owner = await commit(path, "a", "1\n");
    await commit(path, "a", "2\n", `--fixup=${owner}`);

    // The owning commit lies outside the range, so the fixup stays.
    expect(await fold(path, owner)).toBe(false);
  });

  it("fails when the fold changes the tree", async () => {
    const path = await repo("fold-tree", false);
    const base = await head(path);
    await sh(path, "git", "checkout", "-q", "-b", "side");
    await commit(path, "s", "1\n");
    await sh(path, "git", "checkout", "-q", "main");
    const owner = await commit(path, "a", "1\n");
    // A change made only in a merge commit, which the rebase drops.
    await sh(path, "git", "merge", "-q", "--no-ff", "-m", "merge side", "side");
    await commit(path, "evil", "1\n", "--amend", "--no-edit");
    await commit(path, "a", "2\n", `--fixup=${owner}`);

    expect(await fold(path, base)).toBe(false);
  });

  it("folds fixups before publishing", async () => {
    const path = await repo("publish-fold", false);
    const base = await head(path);
    const owner = await commit(path, "a", "1\n");
    await commit(path, "b", "1\n");
    await commit(path, "a", "2\n", `--fixup=${owner}`);
    const tree = await head(path, "HEAD^{tree}");

    expect(await fold(path, base, "Fold before publishing:**")).toBe(true);
    expect(await subjects(path, base)).toEqual(["add b", "add a"]);
    expect(await head(path, "HEAD^{tree}")).toBe(tree);
  });

  it("refuses to publish with an amend! left unfolded", async () => {
    const path = await repo("publish-amend", false);
    const owner = await commit(path, "a", "1\n");
    await commit(path, "a", "2\n", "-m", "amend! add a");

    expect(await fold(path, owner, "Fold before publishing:**")).toBe(false);
  });
});

describe("agent reviews", () => {
  let fake: string;
  let saved: NodeJS.ProcessEnv;

  // Fake forge: `pr view NUMBER` lists Copilot as requested until call $POSTED_AT;
  // like forge, it takes a leading option for the number and fails.
  beforeAll(async () => {
    fake = join(dir, "fake-forge");
    await mkdir(fake);
    const real = async (cmd: string) => (await sh(dir, "bash", "-c", `command -v ${cmd}`)).trim();
    await writeFile(
      join(fake, "forge"),
      `#!/usr/bin/env bash
echo "forge $*" >>"$FAKE/calls"
case "$1 $2" in
  "pr view")
    [[ $3 =~ ^[0-9]+$ ]] || { echo "Unknown option: $4" >&2; exit 1; }
    n=$(( $(cat "$FAKE/views" 2>/dev/null || echo 0) + 1 )); echo "$n" >"$FAKE/views"
    if (( n < POSTED_AT )); then echo '{"reviewRequests":[{"login":"Copilot"}]}'; else echo '{"reviewRequests":[]}'; fi ;;
  "pr reviews") echo "Review #1 by copilot (COMMENTED)" ;;
  "pr comments") echo "[2] a.sh:1-1 @copilot" ;;
esac
`,
      { mode: 0o755 },
    );
    // Shrink the documented waits so a never-posting reviewer times out quickly.
    await writeFile(join(fake, "sleep"), `#!/usr/bin/env bash\nexec ${await real("sleep")} 0.05\n`, { mode: 0o755 });
    await writeFile(join(fake, "timeout"), `#!/usr/bin/env bash\nexec ${await real("timeout")} 1 "\${@:2}"\n`, { mode: 0o755 });
    saved = env;
  });

  afterAll(() => {
    env = saved;
  });

  async function answer(name: string, postedAt: number) {
    const path = await repo(name, false);
    const state = join(dir, `${name}-fake`);
    await mkdir(state);
    env = { ...saved, PATH: `${fake}:${saved.PATH}`, FAKE: state, POSTED_AT: String(postedAt) };
    await sh(path, "work-record", "init", '.next_action = "publish" | .artifacts.pull_request = "https://github.com/o/r/pull/7"');
    const stdout = await documented(path, "Answer the agent reviews");
    const calls = await readFile(join(state, "calls"), "utf8");
    const out = JSON.parse(await sh(path, "work-record", "read"));
    env = saved;
    return { calls: calls.trim().split("\n"), record: out, stdout };
  }

  it("waits for requested reviewers to post, then reads every review and comment", async () => {
    const { calls, record, stdout } = await answer("reviews-posted", 3);
    expect(calls).toEqual([
      "forge pr view 7 --json reviewRequests",
      "forge pr view 7 --json reviewRequests",
      "forge pr view 7 --json reviewRequests",
      "forge pr reviews",
      "forge pr comments",
    ]);
    expect(record.next_action).toBe("answer agent reviews");
    expect(stdout).toContain("Review #1 by copilot");
    expect(stdout).not.toContain("Copilot");
  });

  it("reads what has posted when a reviewer never does", async () => {
    const { calls, stdout } = await answer("reviews-pending", Number.MAX_SAFE_INTEGER);
    expect(stdout).toContain('"login":"Copilot"');
    expect(calls.slice(-3)).toEqual(["forge pr view 7 --json reviewRequests", "forge pr reviews", "forge pr comments"]);
  });
});
