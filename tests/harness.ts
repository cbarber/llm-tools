import type { MockServer } from "llm-mock-server";
import { ChildProcessByStdio, execFile, spawn } from "node:child_process";
import { mkdtemp, mkdir, writeFile, copyFile, cp, readFile, readdir, symlink } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { promisify } from "node:util";
import { createServer } from "node:net";
import Stream from "node:stream";

const execFileAsync = promisify(execFile);

// ---------------------------------------------------------------------------
// Utilities
// ---------------------------------------------------------------------------

export async function findFreePort(): Promise<number> {
  return new Promise((resolve, reject) => {
    const srv = createServer();
    srv.listen(0, "127.0.0.1", () => {
      const addr = srv.address() as { port: number };
      srv.close(() => resolve(addr.port));
    });
    srv.on("error", reject);
  });
}

export async function waitFor(
  predicate: () => Promise<boolean> | boolean,
  timeoutMs: number,
  label: string,
): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (await predicate()) return;
    await new Promise((r) => setTimeout(r, 300));
  }
  throw new Error(`Timed out (${timeoutMs}ms) waiting for: ${label}`);
}

// ---------------------------------------------------------------------------
// Fixture
// ---------------------------------------------------------------------------

export async function createFixtureRepo(): Promise<string> {
  const dir = await mkdtemp(join(tmpdir(), "opencode-harness-"));
  const git = (...args: string[]) => execFileAsync("git", args, { cwd: dir });
  await git("init");
  await git("config", "user.email", "test@example.com");
  await git("config", "user.name", "Test");
  await writeFile(join(dir, "README.md"), "# Test\n");
  // AGENTS.md triggers the git() alias guard: `[[ -f AGENTS.md ]]`
  // Without this, the pre-9a9d417 alias skips the temper call silently.
  await writeFile(join(dir, "AGENTS.md"), "# AGENTS\n");
  await git("add", ".");
  await git("commit", "-m", "init");
  await mkdir(join(dir, ".opencode"));
  return dir;
}

export async function writeOpencodeConfig(dir: string, mockBaseUrl: string, modelID = "mock-model"): Promise<void> {
  await writeFile(join(dir, "opencode.json"), JSON.stringify({
    $schema: "https://opencode.ai/config.json",
    share: "disabled",
    plugin: [],           // no external plugins, rely on ~/.config/opencode/plugins/temper.ts
    permission: "allow",  // auto-approve all tool calls (no interactive prompts)
    provider: {
      "llm-mock": {
        npm: "@ai-sdk/openai-compatible",
        name: "LLM Mock",
        options: { baseURL: mockBaseUrl, apiKey: "test" },
        models: {
          [modelID]: {
            name: "Mock Model",
            tool_call: true,
            limit: { context: 200_000, output: 4096 },
            cost: { input: 0, output: 0 },
          },
        },
      },
    },
    model: `llm-mock/${modelID}`,
  }, null, 2));
}

// ---------------------------------------------------------------------------
// opencode server
// ---------------------------------------------------------------------------

export async function startOpencode(
  dir: string,
  port: number,
  skipTemperInstall: boolean = false,
) {
  const stderr: Buffer[] = [];

  const tempHome = await createTempHome(skipTemperInstall);
  await seedBootstrapInstall([join(tempHome, ".config", "opencode"), join(dir, ".opencode")]);

  const debug = process.env.HARNESS_DEBUG === "1";

  let proc: ChildProcessByStdio<null, Stream.Readable, Stream.Readable> | undefined;

  const start = async () => {
    proc = spawn(
      "opencode",
      ["serve", "--port", String(port), ...(debug ? ["--print-logs", "--log-level", "DEBUG"] : [])],
      {
        cwd: dir,
        env: { ...process.env, OPENCODE_PORT: String(port), AUTO_LAUNCH: "false", ANTHROPIC_API_KEY: "", HOME: tempHome, XDG_CONFIG_HOME: join(tempHome, ".config") },
        stdio: ["ignore", "pipe", "pipe"],
      },
    );
    proc.stderr?.on("data", (d: Buffer) => {
      stderr.push(d);
      if (debug) process.stderr.write(d);
    });

    let exitCode: number | null = null;
    proc.on("exit", (code) => { exitCode = code ?? 1; });

    if (debug) process.stderr.write(`[harness] startOpencode: waiting for port ${port}\n`);
    await waitFor(async () => {
      if (exitCode !== null) throw new Error(`opencode exited with code ${exitCode}`);
      try {
        const ok = (await fetch(`http://127.0.0.1:${port}/session`, { signal: AbortSignal.timeout(4_000) })).ok;
        if (ok && debug) process.stderr.write(`[harness] startOpencode: port ${port} ready\n`);
        return ok;
      }
      catch (e) {
        if (debug) process.stderr.write(`[harness] startOpencode: fetch attempt failed: ${e}\n`);
        return false;
      }
    }, 30_000, "opencode serve to start").catch(async (err) => {
      process.stderr.write("[opencode stderr]\n" + Buffer.concat(stderr).toString() + "\n");
      proc?.kill("SIGTERM");
      await reportBootstrapInstall([join(tempHome, ".config", "opencode"), join(dir, ".opencode")]);
      throw err;
    });
  };

  const stop = () => {
    proc?.kill("SIGTERM");
    if (debug && stderr.length) process.stderr.write(Buffer.concat(stderr).toString());
  };

  await start();

  return {
    stop,
    restart: async () => {
      stop();
      await start();
      return stop;
    }
  }
}

// opencode skips its bootstrap install when node_modules exists and
// package-lock.json's root lists every package.json dependency plus
// @opencode-ai/plugin (packages/core/src/npm.ts, Npm.install), so seeding
// from `bun install --cwd agents/opencode/plugins` lets start skip the network.
async function seedBootstrapInstall(dirs: string[]): Promise<void> {
  const source = join(import.meta.dir, "..", "agents", "opencode", "plugins", "node_modules");
  const pluginPkg = join(source, "@opencode-ai", "plugin", "package.json");
  const version = await readFile(pluginPkg, "utf8").then((s) => JSON.parse(s).version as string, () => {
    throw new Error(`seed source ${pluginPkg} missing: run \`bun install --cwd agents/opencode/plugins\``);
  });
  const dependencies = { "@opencode-ai/plugin": version };
  for (const d of dirs) {
    await mkdir(d, { recursive: true });
    await symlink(source, join(d, "node_modules"), "dir");
    await writeFile(join(d, "package.json"), JSON.stringify({ dependencies }));
    await writeFile(join(d, "package-lock.json"), JSON.stringify({ lockfileVersion: 3, packages: { "": { dependencies } } }));
  }
}

// opencode npm-installs @opencode-ai/plugin into each config dir at start and
// waits on it before loading plugins, so a stalled install stalls the server.
async function reportBootstrapInstall(dirs: string[]): Promise<void> {
  const read = (path: string) => readFile(path, "utf8").catch((e) => `<${e.code ?? e}>`);
  for (const d of dirs) {
    const nm = join(d, "node_modules");
    const names = (await readdir(nm).catch(() => [])).filter((n) => !n.startsWith("."));
    const expanded = (await Promise.all(names.map(async (n) => n.startsWith("@")
      ? (await readdir(join(nm, n)).catch(() => [])).map((s) => `${n}/${s}`)
      : [n]))).flat();
    const modules = await Promise.all(expanded.map(async (n) => {
      const pkg = await read(join(nm, n, "package.json"));
      try { return `${n}@${JSON.parse(pkg).version}`; } catch { return `${n}${pkg}`; }
    }));
    process.stderr.write(`[harness] bootstrap install in ${d}\n`
      + `package.json: ${await read(join(d, "package.json"))}\n`
      + `node_modules: ${modules.join(" ") || "<none>"}\n`
      // Arborist writes the lockfile last, so its absence means the install never finished.
      + `package-lock.json: ${(await read(join(d, "package-lock.json"))).startsWith("<") ? "<missing>" : "written"}\n`);
  }
}

async function createTempHome(skipTemperInstall: boolean) {
  const tempHome = await mkdtemp(join(tmpdir(), "opencode-harness-home-"));

  if (!skipTemperInstall) {
    const pluginsDir = join(tempHome, ".config", "opencode", "plugins");
    await mkdir(pluginsDir, { recursive: true });
    const temperSrc = join(import.meta.dir, "..", "agents", "opencode", "plugins", "temper.ts");
    await copyFile(temperSrc, join(pluginsDir, "temper.ts"));
  }

  // Symlink skills from the real HOME so v2.app.skills() returns them.
  const projectSkills = join(import.meta.dir, "..", "agents", "skills");
  await mkdir(join(tempHome, ".agents"), { recursive: true });
  await cp(projectSkills, join(tempHome, ".agents", "skills"), { recursive: true });

  return tempHome;
}

export async function createSession(port: number, dir: string): Promise<string> {
  const res = await fetch(`http://127.0.0.1:${port}/session`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ directory: dir }),
  });
  if (!res.ok) throw new Error(`createSession: ${res.status} ${await res.text()}`);
  return ((await res.json()) as { id: string }).id;
}

/**
 * Send prompt and wait for the full multi-turn response to complete.
 *
 * noReply:false returns when opencode finishes streaming the current model
 * turn. After that, tool execution and follow-up model calls happen async.
 * We wait for mock history to stabilize (no new requests for 2s).
 */
export async function sendPromptAndWait(
  port: number,
  sessionID: string,
  text: string,
  mock: MockServer,
): Promise<void> {
  const debug = process.env.HARNESS_DEBUG === "1";
  if (debug) process.stderr.write(`[harness] sendPromptAndWait: posting prompt\n`);
  await fetch(`http://127.0.0.1:${port}/session/${sessionID}/message`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      noReply: false,
      parts: [{ type: "text", text, synthetic: false }],
    }),
    signal: AbortSignal.timeout(10_000),
  }).then((r) => r.text());
  if (debug) process.stderr.write(`[harness] sendPromptAndWait: prompt posted, waiting for history to stabilize\n`);

  // Wait for history to stabilize: no new requests for 2 consecutive seconds
  let lastCount = mock.history.count();
  let stableFor = 0;
  const deadline = Date.now() + 30_000;
  while (Date.now() < deadline) {
    await new Promise((r) => setTimeout(r, 500));
    const count = mock.history.count();
    if (count === lastCount) {
      stableFor += 500;
      if (stableFor >= 2_000) break;
    } else {
      lastCount = count;
      stableFor = 0;
    }
  }
}

export async function verifySession(port: number, sessionID: string): Promise<void> {
  const res = await fetch(`http://127.0.0.1:${port}/session/${sessionID}`);
  if (!res.ok) {
    throw new Error(`verifySession: expected 200, got ${res.status} for session ${sessionID}`);
  }
  const body = (await res.json()) as { id?: string };
  if (body.id !== sessionID) {
    throw new Error(`verifySession: returned id "${body.id}" does not match expected "${sessionID}"`);
  }
}

export async function waitForMessages(port: number, sessionID: string, timeoutMs = 10_000): Promise<void> {
  await waitFor(async () => {
    try {
      const res = await fetch(`http://127.0.0.1:${port}/session/${sessionID}/message`, { signal: AbortSignal.timeout(2_000) });
      const msgs = await res.json() as unknown[];
      return msgs.length > 0;
    } catch { return false; }
  }, timeoutMs, `messages to load for session ${sessionID}`);
}
