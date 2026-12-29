import assert from "node:assert/strict";
import { before, test } from "node:test";
import { execFile } from "node:child_process";
import { promisify } from "node:util";
import {
  chmod,
  lstat,
  mkdir,
  mkdtemp,
  readFile,
  readlink,
  readdir,
  rename,
  rm,
  stat,
  symlink,
  unlink,
  writeFile,
} from "node:fs/promises";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const execute = promisify(execFile);
const scratch = join(homedir(), "ai/scratch/nixos-configs/activation-safety");
const fixturePath = fileURLToPath(new URL("./context7-fixture.nix", import.meta.url));
const runHelper = 'run() { if [[ -v DRY_RUN ]]; then echo "$@"; else "$@"; fi; };\n';
const ciphertext = "context7:\n  apiKey: ENC[fixture]\n";
let homeData;
let workData;
let disabledData;
let generation;

before(async () => {
  await mkdir(scratch, { recursive: true });
  const root = await mkdtemp(join(scratch, "evaluation-"));
  const secretsFile = join(root, "secrets.yaml");
  await writeFile(secretsFile, ciphertext);
  const evaluate = async (username, disabled = false) => {
    const result = await execute("nix", [
      "eval", "--impure", "--json", "--file", fixturePath, "--apply",
      `f: f { secretsFile = ${JSON.stringify(secretsFile)}; username = ${JSON.stringify(username)}; disabled = ${disabled}; }`,
    ], { timeout: 120000 });
    return JSON.parse(result.stdout);
  };
  homeData = await evaluate("gentooway");
  workData = await evaluate("andreishumailov");
  disabledData = await evaluate("andreishumailov", true);
  generation = homeData.generationTemplate.content;
});

async function tempHome(prefix) {
  return mkdtemp(join(scratch, prefix));
}

async function writeSecretFiles(home, values) {
  for (const [key, value] of Object.entries(values)) {
    const path = join(home, "secrets", key);
    await mkdir(dirname(path), { recursive: true });
    await writeFile(path, value, { mode: 0o600 });
  }
}

function renderPaths(text, home) {
  return text
    .replace(/@SECRET:([^@]+)@/g, (_, key) => join(home, "secrets", key))
    .replaceAll("@GITHUB_TOKEN_FILE@", join(home, "secrets/github/token"))
    .replaceAll("@GITHUB_PERSONAL_TOKEN_FILE@", join(home, "secrets/github/personal_token"))
    .replaceAll("@CONTEXT7_KEY_FILE@", join(home, "secrets/context7/apiKey"))
    .replaceAll("@MCP_GENERATION_FILE@", join(home, "secrets/rendered/mcp-credentials-generation"));
}

async function runActivation(script, home, { env = {}, dryRun = false } = {}) {
  return execute("bash", ["-euc", runHelper + renderPaths(script, home)], {
    env: { ...process.env, HOME: home, ...(dryRun ? { DRY_RUN: "1" } : {}), ...env },
    timeout: 10000,
  });
}

test("workspace activation protects existing notes, creates private scratch, and respects dry-run", async () => {
  const home = await tempHome("workspace-");
  const root = join(home, "ai");
  const script = homeData.workspaceActivation;
  await runActivation(script, home, { dryRun: true });
  assert.deepEqual(await readdir(home), []);
  await mkdir(join(root, "docs"), { recursive: true });
  await chmod(root, 0o755);
  await chmod(join(root, "docs"), 0o755);
  await writeFile(join(root, "docs/README.md"), "user index");
  await runActivation(script, home);
  await runActivation(script, home);
  for (const dir of ["", "docs", "artifacts", "scratch"]) {
    assert.equal((await stat(join(root, dir))).mode & 0o777, 0o700, dir || "ai");
  }
  assert.equal(await readFile(join(root, "docs/README.md"), "utf8"), "user index");
});

test("workspace validation runs before Home Manager links instructions", () => {
  for (const data of [homeData, workData]) {
    assert.deepEqual(data.workspaceOrder, ["writeBoundary", "opencodeWorkspace", "linkGeneration"]);
  }
});

test("workspace activation refuses linked private directories without changing their targets", async () => {
  for (const dir of ["ai", "ai/docs", "ai/artifacts", "ai/scratch", "ai/instructions"]) {
    const home = await tempHome("workspace-link-");
    const target = await tempHome("unrelated-");
    await chmod(target, 0o755);
    await mkdir(dirname(join(home, dir)), { recursive: true });
    await symlink(target, join(home, dir));
    await assert.rejects(runActivation(workData.workspaceActivation, home));
    assert.equal((await stat(target)).mode & 0o777, 0o755);
    assert.deepEqual(await readdir(target), []);
  }
});

test("a directory moved during activation cannot redirect chmod to another directory", async () => {
  const home = await tempHome("workspace-move-");
  const target = join(home, "unrelated");
  await mkdir(target);
  await chmod(target, 0o755);
  const command = `
    chmod() {
      if [[ ! -e "$HOME/original" ]]; then
        mv "$HOME/ai" "$HOME/original"
        ln -s "$HOME/unrelated" "$HOME/ai"
      fi
      command chmod "$@"
    }
  `;
  await assert.rejects(runActivation(command + homeData.workspaceActivation, home));
  assert.ok((await stat(join(home, "original"))).isDirectory());
  assert.equal((await stat(target)).mode & 0o777, 0o755);
  assert.deepEqual(await readdir(target), []);
});

test("both profiles give all three clients the same workspace policy", () => {
  for (const { workspaceRules: [source, claude, gemini] } of [homeData, workData]) {
    assert.ok(source);
    assert.equal(claude, source);
    assert.equal(gemini, source);
  }
});

function parseLines(stdout) {
  return Object.fromEntries(stdout.trim().split("\n").map((line) => {
    const index = line.indexOf("=");
    return [line.slice(0, index), line.slice(index + 1)];
  }));
}

async function driftExercise({ activation, target, backupPattern, live, checkNew, dummy }) {
  const home = await tempHome("drift-");
  const targetPath = join(home, target);
  const targetDir = dirname(targetPath);
  await mkdir(targetDir, { recursive: true });
  const original = `${JSON.stringify(live, null, 2)}\n`;
  await writeFile(targetPath, original, { mode: 0o644 });
  const result = await runActivation(activation, home);
  assert.doesNotMatch(result.stdout + result.stderr, new RegExp(dummy));
  assert.match(result.stdout, /has drifted/);
  const entries = await readdir(targetDir);
  const backups = entries.filter((name) => backupPattern.test(name));
  assert.equal(backups.length, 1);
  assert.match(backups[0], /\.drift\.\d+\.\d+\.json$/);
  const backupPath = join(targetDir, backups[0]);
  assert.equal(await readFile(backupPath, "utf8"), original);
  assert.equal((await stat(backupPath)).mode & 0o777, 0o600);
  assert.equal((await stat(targetPath)).mode & 0o777, 0o600);
  checkNew(JSON.parse(await readFile(targetPath, "utf8")));
  assert.deepEqual(entries.filter((name) => name.startsWith(".")), []);

  await writeFile(targetPath, original, { mode: 0o644 });
  const beforeDryRun = await readdir(targetDir);
  const dry = await runActivation(activation, home, { dryRun: true });
  assert.doesNotMatch(dry.stdout + dry.stderr, new RegExp(dummy));
  assert.equal(await readFile(targetPath, "utf8"), original);
  assert.deepEqual(await readdir(targetDir), beforeDryRun);

  const victim = join(home, "victim.txt");
  await writeFile(victim, "VICTIM_CONTENT_DO_NOT_TOUCH");
  await unlink(targetPath);
  await symlink(victim, targetPath);
  const linked = await runActivation(activation, home);
  assert.doesNotMatch(linked.stdout + linked.stderr, /VICTIM_CONTENT_DO_NOT_TOUCH/);
  assert.equal(await readFile(victim, "utf8"), "VICTIM_CONTENT_DO_NOT_TOUCH");
  assert.equal((await lstat(targetPath)).isFile(), true);
  assert.equal((await lstat(targetPath)).isSymbolicLink(), false);
  assert.equal((await stat(targetPath)).mode & 0o777, 0o600);
  checkNew(JSON.parse(await readFile(targetPath, "utf8")));
  assert.deepEqual((await readdir(targetDir)).filter((name) => backupPattern.test(name)), backups);

  const victimDir = join(home, "victim-dir");
  await mkdir(victimDir);
  await writeFile(join(victimDir, "marker.txt"), "VICTIM_DIRECTORY_CONTENT");
  await unlink(targetPath);
  await symlink(victimDir, targetPath);
  const dirLinked = await runActivation(activation, home);
  assert.doesNotMatch(dirLinked.stdout + dirLinked.stderr, /VICTIM_DIRECTORY_CONTENT/);
  assert.equal(await readFile(join(victimDir, "marker.txt"), "utf8"), "VICTIM_DIRECTORY_CONTENT");
  assert.deepEqual(await readdir(victimDir), ["marker.txt"]);
  assert.equal((await lstat(targetPath)).isFile(), true);
  assert.equal((await lstat(targetPath)).isSymbolicLink(), false);
  assert.equal((await stat(targetPath)).mode & 0o777, 0o600);
  checkNew(JSON.parse(await readFile(targetPath, "utf8")));
  assert.deepEqual((await readdir(targetDir)).filter((name) => name.startsWith(".")), []);
}

test("work MCP credentials and github/token are scoped to the work identity", async () => {
  const workKeys = Object.keys(homeData.workCredentials);
  assert(workKeys.length > 0);
  assert.deepEqual(homeData.workCredentials, workData.workCredentials);
  for (const key of workKeys) {
    assert(!homeData.secretNames.includes(key), `${key} declared at home`);
    assert(workData.secretNames.includes(key), `${key} missing at work`);
  }
  assert(!homeData.secretNames.includes("github/token"));
  assert(homeData.secretNames.includes("github/personal_token"));
  assert(workData.secretNames.includes("github/token"));
  assert(workData.secretNames.includes("github/personal_token"));
  assert.match(homeData.nixGithubTemplate.content, /fixture-github-personal_token/);
  assert.doesNotMatch(homeData.nixGithubTemplate.content, /fixture-github-token/);
  assert.match(workData.nixGithubTemplate.content, /fixture-github-personal_token/);
  assert.equal(homeData.claudeMcpServersActivation, "");
  assert.equal(homeData.opencodeWorkAssetsActivation, "");
  assert.notEqual(workData.claudeMcpServersActivation, "");
  assert.notEqual(workData.opencodeWorkAssetsActivation, "");
});

const services = {
  "sonar/apiKey": "SONAR_API_KEY",
  "sonar/url": "SONAR_URL",
  "mcp/ragUrl": "RAG_MCP_URL",
  "mcp/scorecardUrl": "SCORECARD_MCP_URL",
};

test("personal declarations exclude work-only services; work still exports all four", async () => {
  assert.deepEqual(homeData.secretNames, [
    "aiProxy/apiKey", "aiProxy/claude", "aiProxy/claudeKey", "aiProxy/mistralCompletion",
    "aiProxy/openai", "aiProxy/selfHosted", "aiProxy/selfHostedKey", "context7/apiKey",
    "github/personal_token", "obsWebsocketPassword", "syncthing_api_key",
    "telegram/allowed_user_id", "telegram/bot_token",
  ]);
  const home = await tempHome("services-");
  await writeSecretFiles(home, services);
  for (const [key, name] of Object.entries(services)) {
    assert(workData.secretNames.includes(key));
    const show = `\nprintf '%s' "\${${name}-absent}"`;
    const work = await runActivation(workData.envTemplate.content + show, home);
    assert.equal(work.stdout, name);
    const personal = await runActivation(homeData.envTemplate.content + show, home, { env: { [name]: "old" } });
    assert.equal(personal.stdout, "absent");
  }
});

test("a later generation clears dropped inherited names only, in bash and zsh", async () => {
  const home = await tempHome("env-generation-");
  const names = ["AGENT1_API_KEY", "AGENT1_QA_API_KEY", "ELASTIC_API_KEY_QA",
    "ELASTIC_API_KEY_PROD", "JENKINS_LEGACY_QA_JENKINS_TOKEN"];
  await writeSecretFiles(home, workData.workCredentials);
  const next = join(home, "next");
  await writeFile(next, renderPaths(disabledData.envTemplate.content, home));
  for (const shell of ["bash", "zsh"]) {
    const flags = shell === "zsh" ? ["-f", "-eu"] : ["-eu"];
    const check = (expected) => names.map(name => `test "\${${name}-absent}" = ${expected || name}`).join("\n");
    const child = `. "$HOME/next"\n. "$HOME/next"\n${check("absent")}\ntest "$JENKINS_PERSONAL_TOKEN" = mine`;
    await execute(shell, [...flags, "-c", renderPaths(workData.envTemplate.content, home)
      + `\n${check()}\nexec ${shell} ${flags.join(" ")} -c '${child}'`], {
      env: { HOME: home, PATH: process.env.PATH, JENKINS_PERSONAL_TOKEN: "mine" },
    });
  }
});

test("home ai-env keeps personal auth and proxy fallback, and clears stale work variables", async () => {
  const home = await tempHome("home-env-");
  await writeSecretFiles(home, {
    "github/personal_token": "personal-token\n",
    "aiProxy/claude": "https://proxy.fixture/proxy-api/anthropic\n",
    "aiProxy/apiKey": "proxy-key\n",
    "aiProxy/selfHosted": "\n",
    "aiProxy/selfHostedKey": "\n",
    "context7/apiKey": "context7-token\n",
  });
  const envNames = Object.values(homeData.workCredentials);
  const inherited = Object.fromEntries(envNames.map((name) => [name, "stale-inherited"]));
  const script = renderPaths(homeData.envTemplate.content, home) + "\n" + [
    `printf 'GITHUB_PERSONAL_ACCESS_TOKEN=%s\\n' "$GITHUB_PERSONAL_ACCESS_TOKEN"`,
    `printf 'SELF_HOSTED_BASE_URL=%s\\n' "$SELF_HOSTED_BASE_URL"`,
    `printf 'SELF_HOSTED_API_KEY=%s\\n' "$SELF_HOSTED_API_KEY"`,
    `printf '_v=%s\\n' "\${_v-__unset__}"`,
    `printf 'UNRELATED_VARIABLE=%s\\n' "\${UNRELATED_VARIABLE-__unset__}"`,
    ...envNames.map((name) => `printf '${name}=%s\\n' "\${${name}-__unset__}"`),
  ].join("\n");
  const result = await execute("bash", ["-euc", script], {
    env: {
      ...process.env,
      HOME: home,
      GITHUB_PERSONAL_ACCESS_TOKEN: "stale-personal",
      _v: "keep-v",
      UNRELATED_VARIABLE: "keep-unrelated",
      ...inherited,
    },
    timeout: 10000,
  });
  const lines = parseLines(result.stdout);
  assert.equal(lines.GITHUB_PERSONAL_ACCESS_TOKEN, "personal-token");
  assert.equal(lines.SELF_HOSTED_BASE_URL, "https://proxy.fixture/proxy-api/self-hosted/v1");
  assert.equal(lines.SELF_HOSTED_API_KEY, "proxy-key");
  assert.equal(lines._v, "keep-v");
  assert.equal(lines.UNRELATED_VARIABLE, "keep-unrelated");
  for (const name of envNames) assert.equal(lines[name], "__unset__", `${name} kept an inherited value`);
});

test("work ai-env exports work credentials and clears empty or inherited values", async () => {
  const home = await tempHome("work-env-");
  const values = {
    "github/token": "work-github-token\n",
    "github/personal_token": "personal-token\n",
    "aiProxy/claude": "https://proxy.fixture/proxy-api/anthropic\n",
    "aiProxy/apiKey": "proxy-key\n",
    "aiProxy/selfHosted": "\n",
    "aiProxy/selfHostedKey": "\n",
    "context7/apiKey": "context7-token\n",
  };
  const expected = {};
  for (const [key, envName] of Object.entries(workData.workCredentials)) {
    if (key === "elastic/qaApiKey") {
      values[key] = "";
      expected[envName] = "__unset__";
    } else {
      const value = `work-${envName}`;
      values[key] = `${value}\n`;
      expected[envName] = value;
    }
  }
  await writeSecretFiles(home, values);
  const envNames = Object.values(workData.workCredentials);
  const inherited = Object.fromEntries(envNames.map((name) => [name, "stale-inherited"]));
  const script = renderPaths(workData.envTemplate.content, home) + "\n" + [
    `printf 'GITHUB_PERSONAL_ACCESS_TOKEN=%s\\n' "$GITHUB_PERSONAL_ACCESS_TOKEN"`,
    `printf '_v=%s\\n' "\${_v-__unset__}"`,
    `printf 'UNRELATED_VARIABLE=%s\\n' "\${UNRELATED_VARIABLE-__unset__}"`,
    ...envNames.map((name) => `printf '${name}=%s\\n' "\${${name}-__unset__}"`),
  ].join("\n");
  const result = await execute("bash", ["-euc", script], {
    env: {
      ...process.env,
      HOME: home,
      GITHUB_PERSONAL_ACCESS_TOKEN: "stale-personal",
      _v: "keep-v",
      UNRELATED_VARIABLE: "keep-unrelated",
      ...inherited,
    },
    timeout: 10000,
  });
  const lines = parseLines(result.stdout);
  assert.equal(lines.GITHUB_PERSONAL_ACCESS_TOKEN, "work-github-token");
  assert.equal(lines._v, "keep-v");
  assert.equal(lines.UNRELATED_VARIABLE, "keep-unrelated");
  for (const name of envNames) assert.equal(lines[name], expected[name], name);
});

test("Claude adds once, skips identical and different manual names, removes only successful additions", async () => {
  const home = await tempHome("claude-owned-");
  const file = join(home, ".claude.json");
  const log = join(home, "calls");
  const stub = join(home, "claude");
  const manual = {
    "agent1-mcp": { type: "http", url: "https://agent1-prod.fixture", headers: { Authorization: "Bearer ${AGENT1_API_KEY}" } },
    "agent1-mcp-qa": { type: "http", url: "https://manual.fixture" },
  };
  await writeFile(file, JSON.stringify({ mcpServers: manual }));
  await writeFile(stub, `#!${process.execPath}
const fs = require("node:fs");
const [cmd, action, scope, user, name, spec] = process.argv.slice(2);
if (cmd !== "mcp" || scope !== "-s" || user !== "user") process.exit(2);
const file = process.env.HOME + "/.claude.json";
const obj = JSON.parse(fs.readFileSync(file));
fs.appendFileSync(process.env.HOME + "/calls", action + " " + name + "\\n");
if (action === "remove") delete obj.mcpServers[name];
else if (action === "add-json" && !process.env.FAIL_ADD && !(name in obj.mcpServers)) obj.mcpServers[name] = JSON.parse(spec);
else process.exit(1);
fs.writeFileSync(file, JSON.stringify(obj));
`, { mode: 0o755 });
  const run = (data, env) => runActivation(data.claudeMcpServersActivation.replaceAll(data.claudePath, stub), home, { env });
  const live = async () => JSON.parse(await readFile(file, "utf8")).mcpServers;
  const state = join(home, ".claude/.nix-mcp-servers");
  const first = await run(workData, { FAIL_ADD: "1" });
  assert.deepEqual(await live(), manual);
  assert.match(first.stderr, /agent1-mcp/);
  assert.doesNotMatch(first.stderr, /https:|Bearer/);
  assert.equal(await readFile(state, "utf8"), "");
  await run(workData);
  await run(workData);
  assert.equal((await live())["legacy-qa-jenkins"].type, "stdio");
  const saved = await readFile(file);
  const before = await readFile(state);
  await writeFile(file, "{");
  assert.match((await run(disabledData)).stderr, /cannot read/);
  assert.deepEqual(await readFile(state), before);
  await writeFile(file, saved);
  await run(disabledData);
  await run(disabledData);
  assert.deepEqual(await live(), manual);
  assert.equal(await readFile(log, "utf8"), "add-json legacy-qa-jenkins\n".repeat(2) + "remove legacy-qa-jenkins\n");
});

test("failed Claude MCP removals stay tracked, already absent entries clear, and tracking is atomic", async () => {
  const home = await tempHome("claude-mcp-");
  const claudeDir = join(home, ".claude");
  await mkdir(claudeDir, { recursive: true });
  const log = join(home, "claude.log");
  const stub = join(home, "claude-stub");
  await writeFile(stub, `#!/usr/bin/env bash
set -eu
printf '%s\\n' "$*" >> "$CLAUDE_LOG"
if [ "\${1:-}" = mcp ] && [ "\${2:-}" = remove ]; then
  name="\${5:-}"
  if [ "$name" = removed-fail ] && [ "\${CLAUDE_FAIL_REMOVE:-}" = 1 ]; then
    echo "No MCP server found with name: $name" >&2
    exit 1
  fi
  if [ "$name" = removed-command ] && [ "\${CLAUDE_FAIL_REMOVE:-}" = 1 ]; then
    echo "claude: command not found" >&2
    exit 127
  fi
  if [ "$name" = already-gone ]; then
    echo "No MCP server found with name: $name" >&2
    exit 1
  fi
fi
exit 0
`, { mode: 0o755 });
  const activation = workData.claudeMcpServersActivation;
  assert(activation.includes(workData.claudePath), "fixture activation uses the evaluated Claude path");
  const rendered = renderPaths(activation.replaceAll(workData.claudePath, stub), home);
  const wantMatch = activation.match(/WANT=\$\(cat <<'EOF'\n([\s\S]*?)\nEOF/);
  assert(wantMatch, "WANT JSON present in activation");
  const wantNames = Object.keys(JSON.parse(wantMatch[1]));
  const statePath = join(claudeDir, ".nix-mcp-servers");
  const claudeJson = join(home, ".claude.json");
  await writeFile(claudeJson, JSON.stringify({
    mcpServers: {
      "removed-ok": { type: "http", url: "https://removed-ok.fixture" },
      "removed-fail": { type: "http", url: "https://removed-fail.fixture" },
      "removed-command": { type: "http", url: "https://removed-command.fixture" },
    },
  }, null, 2));
  const initial = [...wantNames, "removed-ok", "removed-fail", "removed-command", "already-gone"].join("\n") + "\n";
  await writeFile(statePath, initial);
  const run = (env = {}) => execute("bash", ["-euc", runHelper + rendered], {
    env: { ...process.env, HOME: home, CLAUDE_LOG: log, ...env },
    timeout: 10000,
  });

  await run({ CLAUDE_FAIL_REMOVE: "1" });
  const log1 = (await readFile(log, "utf8")).trim().split("\n");
  assert(log1.some((line) => line.includes("mcp remove -s user removed-ok")));
  assert(log1.some((line) => line.includes("mcp remove -s user removed-fail")));
  assert(log1.some((line) => line.includes("mcp remove -s user removed-command")));
  assert(!log1.some((line) => line.includes("mcp remove -s user already-gone")), "absent entry is not removed through the CLI");
  const state1 = (await readFile(statePath, "utf8")).trim().split("\n").filter(Boolean);
  for (const name of wantNames) assert(state1.includes(name), `missing desired ${name}`);
  assert(state1.includes("removed-fail"), "failed removal must stay tracked despite misleading stderr");
  assert(state1.includes("removed-command"), "failed removal must stay tracked despite not-found stderr");
  assert(!state1.includes("removed-ok"));
  assert(!state1.includes("already-gone"));
  assert.equal((await stat(statePath)).mode & 0o777, 0o600);
  assert.deepEqual(
    (await readdir(claudeDir)).filter((name) => name.startsWith(".nix-mcp-servers")),
    [".nix-mcp-servers"],
  );

  await run();
  const log2 = (await readFile(log, "utf8")).trim().split("\n").slice(log1.length);
  assert(log2.some((line) => line.includes("mcp remove -s user removed-fail")), "retry after failure");
  assert(log2.some((line) => line.includes("mcp remove -s user removed-command")), "retry after command failure");
  const state2 = (await readFile(statePath, "utf8")).trim().split("\n").filter(Boolean);
  assert(!state2.includes("removed-fail"));
  assert(!state2.includes("removed-command"));
  assert.deepEqual(new Set(state2), new Set(wantNames));
});

test("Claude MCP tracking dry runs leave state untouched and call no service", async () => {
  const home = await tempHome("claude-mcp-dry-");
  const claudeDir = join(home, ".claude");
  await mkdir(claudeDir, { recursive: true });
  const log = join(home, "claude.log");
  const stub = join(home, "claude-stub");
  await writeFile(stub, `#!/usr/bin/env bash\nprintf '%s\\n' "$*" >> "$CLAUDE_LOG"\nexit 0\n`, { mode: 0o755 });
  const activation = workData.claudeMcpServersActivation;
  assert(activation.includes(workData.claudePath));
  const rendered = renderPaths(activation.replaceAll(workData.claudePath, stub), home);
  const statePath = join(claudeDir, ".nix-mcp-servers");
  await writeFile(statePath, "old-server\n");
  const result = await execute("bash", ["-euc", runHelper + rendered], {
    env: { ...process.env, HOME: home, CLAUDE_LOG: log, DRY_RUN: "1" },
    timeout: 10000,
  });
  assert.equal(await readFile(statePath, "utf8"), "old-server\n");
  await assert.rejects(readFile(log), { code: "ENOENT" });
  assert.deepEqual(
    (await readdir(claudeDir)).filter((name) => name.startsWith(".nix-mcp-servers")),
    [".nix-mcp-servers"],
  );
});

test("Claude MCP tracking replaces directory symlinks and guards actual directories", async () => {
  const home = await tempHome("claude-mcp-dir-");
  const claudeDir = join(home, ".claude");
  await mkdir(claudeDir, { recursive: true });
  const log = join(home, "claude.log");
  const stub = join(home, "claude-stub");
  await writeFile(stub, `#!/usr/bin/env bash\nprintf '%s\\n' "$*" >> "$CLAUDE_LOG"\nexit 0\n`, { mode: 0o755 });
  const activation = workData.claudeMcpServersActivation;
  assert(activation.includes(workData.claudePath));
  const rendered = renderPaths(activation.replaceAll(workData.claudePath, stub), home);
  const wantMatch = activation.match(/WANT=\$\(cat <<'EOF'\n([\s\S]*?)\nEOF/);
  assert(wantMatch, "WANT JSON present in activation");
  const wantNames = Object.keys(JSON.parse(wantMatch[1]));
  const statePath = join(claudeDir, ".nix-mcp-servers");
  const run = () => execute("bash", ["-euc", runHelper + rendered], {
    env: { ...process.env, HOME: home, CLAUDE_LOG: log },
    timeout: 10000,
  });

  const victimDir = join(home, "state-victim-dir");
  await mkdir(victimDir);
  await writeFile(join(victimDir, "marker.txt"), "VICTIM_STATE_DIRECTORY");
  await symlink(victimDir, statePath);
  await run();
  assert.equal(await readFile(join(victimDir, "marker.txt"), "utf8"), "VICTIM_STATE_DIRECTORY");
  assert.deepEqual(await readdir(victimDir), ["marker.txt"]);
  assert.equal((await lstat(statePath)).isFile(), true);
  assert.equal((await lstat(statePath)).isSymbolicLink(), false);
  assert.equal((await stat(statePath)).mode & 0o777, 0o600);
  const state = (await readFile(statePath, "utf8")).trim().split("\n").filter(Boolean);
  assert.deepEqual(new Set(state), new Set(wantNames));

  await unlink(statePath);
  await mkdir(statePath);
  await writeFile(join(statePath, "marker.txt"), "ACTUAL_STATE_DIRECTORY");
  await assert.rejects(run(), (error) => {
    assert.match(error.stderr, /cannot publish MCP tracking file/i);
    return true;
  });
  assert.equal(await readFile(join(statePath, "marker.txt"), "utf8"), "ACTUAL_STATE_DIRECTORY");
  assert.deepEqual(await readdir(statePath), ["marker.txt"]);
  await rm(statePath, { recursive: true });
  await run();
  assert.equal((await lstat(statePath)).isFile(), true);
  assert.equal((await stat(statePath)).mode & 0o777, 0o600);
  assert.deepEqual(new Set((await readFile(statePath, "utf8")).trim().split("\n").filter(Boolean)), new Set(wantNames));
});

async function workAssets() {
  const home = await tempHome("work-assets-");
  const root = join(home, ".config/opencode");
  const market = join(home, ".cache/opencode-work-assets");
  const plugin = join(market, "plugins/example");
  const kibana = join(home, ".cache/opencode-kibana-plugin");
  const worker = "harnesses/opencode/agent/app-health.md";
  for (const dir of [join(home, "bin"), ...["skills", "command", "agent"].map(p => join(root, p)),
    join(market, ".git"), join(market, ".claude-plugin"), join(kibana, ".git"), join(kibana, "skills"),
    join(kibana, "mcp-server/dist"), dirname(join(kibana, worker)),
    ...["skills", "commands", "agents"].map(p => join(plugin, p))]) {
    await mkdir(dir, { recursive: true });
  }
  await writeFile(join(market, ".claude-plugin/marketplace.json"),
    JSON.stringify({ plugins: [{ name: "kibana", source: { repo: "fixture/kibana" } }] }));
  await writeFile(join(kibana, worker), "fixture worker");
  await writeFile(join(plugin, "skills/SKILL.md"), "original skill");
  await writeFile(join(plugin, "commands/run.md"), "original command");
  await writeFile(join(kibana, "skills/SKILL.md"), "original Kibana");
  await writeFile(join(kibana, "mcp-server/dist/server.js"), "original bridge");
  await writeFile(join(kibana, ".mcp.json"), JSON.stringify({
    mcpServers: { "kibana-qa": { env: {} }, "kibana-prod": { env: {} } },
  }));
  await writeFile(join(home, "bin/git"), `#!/bin/sh
set -e
if test "$1" = clone; then
  case "$3" in
    git@github-work:fixture/repo.git) cp -R "$HOME/remote-market" "$4" ;;
    git@github-work:fixture/kibana.git) cp -R "$HOME/remote-kibana" "$4" ;;
    *) exit 1 ;;
  esac
  exit 0
fi
test "$1" = -C && test "$3" = pull || exit 1
cd "$2"
if test -d plugins/example; then
  case "$REFRESH" in
    broken-agent)
      rm -r plugins/example/skills plugins/example/commands
      echo invalid > plugins/example/agents/bad.md ;;
    retire) mv plugins/example retired ;;
    update|broken-kibana|missing-bridge)
      printf updated > plugins/example/skills/SKILL.md ;;
  esac
elif test -d mcp-server; then
  case "$REFRESH" in
    broken-kibana|missing-bridge)
      rm -r skills harnesses mcp-server
      test "$REFRESH" = missing-bridge || exit 1 ;;
    update) printf updated > skills/SKILL.md ;;
  esac
fi
test -z "$FAIL_PULL"
`, { mode: 0o755 });
  await writeFile(join(home, "bin/mv"), `#!/bin/sh
case "$1:$5" in
  --exchange:*/opencode-kibana-plugin)
    if test "$FAIL_SECOND_SWAP" = 1; then exit 1; fi ;;
esac
PATH=\${PATH#*:}
exec mv "$@"
`, { mode: 0o755 });
  const converter = join(home, "convert");
  const marker = workData.opencodeWorkAssetsActivation.match(/@converter:([^@]+)@/);
  assert(marker);
  await writeFile(converter, `#!/bin/sh
export PYTHONPATH=${workData.yamlPath}
exec ${workData.python} -Bs ${marker[1]} "$@"
`, { mode: 0o755 });
  const run = (data = workData, options) => runActivation(data.opencodeWorkAssetsActivation
    .replaceAll("/fixture/git", home).replaceAll(marker[0], converter), home, options);
  const source = (name, body) => writeFile(join(plugin, "agents", name), `---\ndescription: test\n---\n${body}`);
  await source("fresh.md", "first");
  return { home, root, market, plugin, kibana, run, source };
}

test("first and repeated conversion preserve manual agents, links, directories and collisions", async () => {
  const { root, run, source } = await workAssets();
  await source("manual.md", "collision");
  await source("linked.md", "collision");
  await writeFile(join(root, "agent/manual.md"), "manual");
  await writeFile(join(root, "agent/unrelated.md"), "unrelated");
  await symlink("../victim", join(root, "agent/linked.md"));
  await writeFile(join(root, "victim"), "safe");
  await symlink("elsewhere", join(root, "skills/example"));
  await mkdir(join(root, "command/example"));
  await writeFile(join(root, "agent/app-health.md"), "my worker");
  for (const data of [workData, workData, disabledData, disabledData]) {
    const result = await run(data);
    if (data === workData) {
      assert.match(await readFile(join(root, "agent/fresh.md"), "utf8"), /first/);
      assert.match(result.stderr, /manual.md/);
    } else await assert.rejects(lstat(join(root, "agent/fresh.md")), { code: "ENOENT" });
    assert.equal(await readFile(join(root, "agent/unrelated.md"), "utf8"), "unrelated");
    assert.equal(await readFile(join(root, "agent/manual.md"), "utf8"), "manual");
    assert.equal(await readFile(join(root, "agent/app-health.md"), "utf8"), "my worker");
    assert.equal(await readFile(join(root, "victim"), "utf8"), "safe");
    assert.equal(await readlink(join(root, "agent/linked.md")), "../victim");
    assert.equal(await readlink(join(root, "skills/example")), "elsewhere");
    assert.deepEqual(await readdir(join(root, "command/example")), []);
  }
});

test("legacy tracking adopts only a listed agent matching the conversion", async () => {
  const { root, run, source } = await workAssets();
  const agent = (name) => join(root, "agent", name);
  const state = join(root, ".nix-work-assets.json");
  const original = "---\ndescription: test\nmode: subagent\n---\n\nfirst";
  await writeFile(join(root, ".nix-work-agents"), "fresh.md\nedited.md\n");
  await writeFile(agent("fresh.md"), original);
  await writeFile(agent("edited.md"), "edited");
  await writeFile(agent("unlisted.md"), original);
  await source("edited.md", "first");
  await source("unlisted.md", "first");
  await run();
  assert.equal((await stat(state)).mode & 0o777, 0o600);
  await source("fresh.md", "replacement");
  await run();
  assert.match(await readFile(agent("fresh.md"), "utf8"), /replacement/);
  await run(disabledData);
  await assert.rejects(lstat(agent("fresh.md")), { code: "ENOENT" });
  assert.equal(await readFile(agent("edited.md"), "utf8"), "edited");
  assert.equal(await readFile(agent("unlisted.md"), "utf8"), original);
});

test("failed refresh and partial conversion retain previous assets; a successful empty set retires them", async () => {
  const { root, plugin, run, source } = await workAssets();
  const file = join(root, "agent/fresh.md");
  const skill = join(root, "skills/example");
  await run(workData, { dryRun: true });
  assert.deepEqual(await readdir(join(root, "agent")), []);
  await run();
  const original = await readFile(file, "utf8");
  assert.match(original, /first/);
  assert.equal(await readlink(skill), join(plugin, "skills"));
  await source("fresh.md", "new body");
  await run(workData, { env: { FAIL_PULL: "1" } });
  assert.equal(await readFile(file, "utf8"), original);
  await writeFile(join(plugin, "agents/bad.md"), "no frontmatter");
  await run();
  assert.equal(await readFile(file, "utf8"), original);
  await unlink(join(plugin, "agents/bad.md"));
  await run();
  assert.match(await readFile(file, "utf8"), /new body/);
  await run(workData, { env: { REFRESH: "retire", FAIL_PULL: "1" } });
  assert.equal(await readFile(join(skill, "SKILL.md"), "utf8"), "original skill");
  for (let i = 0; i < 2; i++) {
    await run(workData, { env: { REFRESH: "retire" } });
    for (const path of [file, skill, join(root, "command/example")]) {
      await assert.rejects(lstat(path), { code: "ENOENT" });
    }
  }
});

test("mid-install failure rolls back new files and links before removing new clones", async () => {
  const { home, root, market, kibana, run } = await workAssets();
  await rename(market, join(home, "remote-market"));
  await rename(kibana, join(home, "remote-kibana"));
  // The missing command directory fails after both agent entries were written.
  await rm(join(root, "command"), { recursive: true });
  const failed = await run();
  assert.match(failed.stderr, /work asset sync failed/);
  assert.deepEqual(await readdir(join(root, "agent")), []);
  for (const path of [market, kibana, join(root, ".nix-work-assets.json")]) {
    await assert.rejects(lstat(path), { code: "ENOENT" });
  }
  await mkdir(join(root, "command"));
  await run();
  assert.equal(await readFile(join(root, "agent/app-health.md"), "utf8"), "fixture worker");
  await run(disabledData);
  assert.deepEqual(await readdir(join(root, "agent")), []);
});

test("a later publication error restores updated and retired assets and their tracker", async () => {
  const { root, run, source, plugin } = await workAssets();
  await source("obsolete.md", "old agent");
  await run();
  const files = ["agent/fresh.md", "agent/obsolete.md", ".nix-work-assets.json"];
  const snapshot = () => Promise.all(files.map(name => readFile(join(root, name), "utf8")));
  const original = await snapshot();
  await source("fresh.md", "replacement");
  await unlink(join(plugin, "agents/obsolete.md"));
  await rm(join(root, "command"), { recursive: true });
  assert.match((await run()).stderr, /work asset sync failed/);
  assert.deepEqual(await snapshot(), original);
  await mkdir(join(root, "command"));
  await run();
  assert.match(await readFile(join(root, "agent/fresh.md"), "utf8"), /replacement/);
  await assert.rejects(lstat(join(root, "agent/obsolete.md")), { code: "ENOENT" });
});

test("first installation publishes both staged clones and rolls back a failed second exchange", async () => {
  const { home, root, market, kibana, run } = await workAssets();
  await rename(market, join(home, "remote-market"));
  await rename(kibana, join(home, "remote-kibana"));
  await run();
  const skill = join(root, "skills/example/SKILL.md");
  assert.equal(await readFile(skill, "utf8"), "original skill");
  assert.equal(await readFile(join(root, "agent/app-health.md"), "utf8"), "fixture worker");
  const result = await run(workData, { env: { REFRESH: "update", FAIL_SECOND_SWAP: "1" } });
  assert.match(result.stderr, /work asset sync failed/);
  assert.equal(await readFile(skill, "utf8"), "original skill");
  assert.equal(await readFile(join(root, "skills/kibana/SKILL.md"), "utf8"), "original Kibana");
});

for (const failure of ["broken-agent", "broken-kibana", "missing-bridge"]) {
  test(`${failure} preserves live targets of managed and legacy links`, async () => {
    const { home, root, market, plugin, kibana, run } = await workAssets();
    // Install legacy links before the manifest exists. They must stay unmanaged.
    await symlink(join(plugin, "commands"), join(root, "command/example"));
    await symlink(join(kibana, "skills"), join(root, "skills/kibana"));
    await writeFile(join(market, "my-notes"), "user data");
    await run();
    const state = join(root, ".nix-work-assets.json");
    const previous = await readFile(state, "utf8");
    assert.equal(JSON.parse(previous)["command/example"], undefined);
    assert.equal(JSON.parse(previous)["skills/kibana"], undefined);
    const files = [
      [join(root, "skills/example/SKILL.md"), "original skill"],
      [join(root, "command/example/run.md"), "original command"],
      [join(root, "skills/kibana/SKILL.md"), "original Kibana"],
      [join(root, "agent/app-health.md"), "fixture worker"],
      [join(kibana, "mcp-server/dist/server.js"), "original bridge"],
    ];
    for (const [file, text] of files) assert.equal(await readFile(file, "utf8"), text);
    const result = await run(workData, { env: { REFRESH: failure } });
    for (const [file, text] of files) assert.equal(await readFile(file, "utf8"), text);
    assert.match(result.stderr, /work asset sync failed/);
    assert.equal(await readFile(state, "utf8"), previous);
    for (let i = 0; i < 2; i++) {
      await run(workData, { env: { REFRESH: "update" } });
      assert.equal(await readFile(files[0][0], "utf8"), "updated");
      assert.equal(await readFile(files[2][0], "utf8"), "updated");
      assert.equal(await readFile(join(market, "my-notes"), "utf8"), "user data");
      assert.deepEqual((await readdir(join(home, ".cache"))).sort(),
        ["opencode-kibana-plugin", "opencode-work-assets"]);
    }
  });
}

test("explicit disablement removes owned links but keeps edited and replaced assets", async () => {
  const { root, run, kibana } = await workAssets();
  await run();
  const file = join(root, "agent/fresh.md");
  const link = join(root, "command/example");
  assert.equal(await readlink(join(root, "skills/kibana")), join(kibana, "skills"));
  assert((await lstat(join(root, "agent/app-health.md"))).isSymbolicLink());
  await writeFile(file, "my edits");
  await unlink(link);
  await symlink("my-command", link);
  for (const data of [workData, disabledData, disabledData]) {
    await run(data);
    assert.equal(await readFile(file, "utf8"), "my edits");
    assert.equal(await readlink(link), "my-command");
  }
  assert.deepEqual(await readdir(join(root, "skills")), []);
  assert.deepEqual(await readdir(join(root, "agent")), ["fresh.md"]);
});

test("settings replacement guards actual directories and retries", async () => {
  const home = await tempHome("actual-directory-");
  const targetPath = join(home, ".claude/settings.json");
  await mkdir(targetPath, { recursive: true });
  await writeFile(join(targetPath, "marker.txt"), "ACTUAL_SETTINGS_DIRECTORY");
  await assert.rejects(runActivation(homeData.claudeSettingsActivation, home), (error) => {
    assert.match(error.stderr, /Failed to write/);
    return true;
  });
  assert.equal(await readFile(join(targetPath, "marker.txt"), "utf8"), "ACTUAL_SETTINGS_DIRECTORY");
  assert.deepEqual(await readdir(targetPath), ["marker.txt"]);
  await rm(targetPath, { recursive: true });
  await runActivation(homeData.claudeSettingsActivation, home);
  assert.equal((await lstat(targetPath)).isFile(), true);
  assert.equal((await stat(targetPath)).mode & 0o777, 0o600);
  assert.equal(JSON.parse(await readFile(targetPath, "utf8")).model, "opus");
});

test("settings backup failure keeps the live file and retries", async () => {
  const home = await tempHome("backup-failure-");
  const directory = join(home, ".claude");
  const targetPath = join(directory, "settings.json");
  await mkdir(directory, { recursive: true });
  const original = `${JSON.stringify({ model: "sonnet" }, null, 2)}\n`;
  await writeFile(targetPath, original, { mode: 0o644 });
  await chmod(directory, 0o555);
  try {
    const result = await runActivation(homeData.claudeSettingsActivation, home);
    assert.match(result.stderr, /Failed to back up/);
    assert.equal(await readFile(targetPath, "utf8"), original);
    assert.equal((await stat(targetPath)).mode & 0o777, 0o644);
    assert.deepEqual((await readdir(directory)).filter((name) => /drift/.test(name)), []);
  } finally {
    await chmod(directory, 0o755);
  }
  const retry = await runActivation(homeData.claudeSettingsActivation, home);
  assert.match(retry.stdout, /has drifted/);
  assert.equal(JSON.parse(await readFile(targetPath, "utf8")).model, "opus");
  assert.equal((await stat(targetPath)).mode & 0o777, 0o600);
  const backups = (await readdir(directory)).filter((name) => /^settings\.json\.drift\.\d+\.\d+\.json$/.test(name));
  assert.equal(backups.length, 1);
  assert.equal(await readFile(join(directory, backups[0]), "utf8"), original);
});

test("Claude settings drift is redacted and uses private atomic backups and replacement", async () => {
  await driftExercise({
    activation: homeData.claudeSettingsActivation,
    target: ".claude/settings.json",
    backupPattern: /^settings\.json\.drift\..*\.json$/,
    live: {
      model: "sonnet",
      unmanaged: { apiKey: "DUMMY_CLAUDE_SETTINGS_SECRET_123" },
    },
    checkNew: (live) => {
      assert.equal(live.model, "opus");
      assert.equal(live.unmanaged, undefined);
      assert.equal(live.env.CLAUDE_CODE_NO_FLICKER, "1");
    },
    dummy: "DUMMY_CLAUDE_SETTINGS_SECRET_123",
  });
});

test("opencode settings drift is redacted and uses private atomic backups and replacement", async () => {
  await driftExercise({
    activation: homeData.opencodeActivation,
    target: ".config/opencode/opencode.json",
    backupPattern: /^opencode\.json\.drift\..*\.json$/,
    live: {
      autoupdate: true,
      unmanaged: { apiKey: "DUMMY_OPENCODE_SETTINGS_SECRET_456" },
    },
    checkNew: (live) => {
      assert.equal(live.autoupdate, false);
      assert.equal(live.unmanaged, undefined);
    },
    dummy: "DUMMY_OPENCODE_SETTINGS_SECRET_456",
  });
});

test("Antigravity settings and hooks drift are redacted and use private atomic backups and replacement", async () => {
  const home = await tempHome("antigravity-");
  await writeSecretFiles(home, {
    "github/token": "fixture-github-token\n",
    "github/personal_token": "fixture-personal-token\n",
    "context7/apiKey": "fixture-context7-token\n",
    "rendered/mcp-credentials-generation": generation,
  });
  const activation = homeData.antigravityActivation.split("# 3. Antigravity Plugin Installation")[0];
  const settings = join(home, ".gemini/antigravity-cli/settings.json");
  const hooks = join(home, ".gemini/config/hooks.json");
  await mkdir(dirname(settings), { recursive: true });
  await mkdir(dirname(hooks), { recursive: true });
  const settingsOriginal = `${JSON.stringify({
    colorScheme: "old",
    unmanaged: { apiKey: "DUMMY_AGY_SETTINGS_SECRET_789" },
  }, null, 2)}\n`;
  const hooksOriginal = `${JSON.stringify({
    "agent-state": { Stop: [] },
    unmanaged: { apiKey: "DUMMY_AGY_HOOKS_SECRET_012" },
  }, null, 2)}\n`;
  await writeFile(settings, settingsOriginal, { mode: 0o644 });
  await writeFile(hooks, hooksOriginal, { mode: 0o644 });
  const result = await runActivation(activation, home);
  assert.doesNotMatch(result.stdout + result.stderr, /DUMMY_AGY_SETTINGS_SECRET_789|DUMMY_AGY_HOOKS_SECRET_012/);
  assert.match(result.stdout, /has drifted/);
  const settingsBackups = (await readdir(dirname(settings))).filter((name) => /^settings\.json\.drift\..*\.json$/.test(name));
  const hooksBackups = (await readdir(dirname(hooks))).filter((name) => /^hooks\.json\.drift\..*\.json$/.test(name));
  assert.equal(settingsBackups.length, 1);
  assert.equal(hooksBackups.length, 1);
  assert.match(settingsBackups[0], /\.drift\.\d+\.\d+\.json$/);
  assert.match(hooksBackups[0], /\.drift\.\d+\.\d+\.json$/);
  assert.equal(await readFile(join(dirname(settings), settingsBackups[0]), "utf8"), settingsOriginal);
  assert.equal(await readFile(join(dirname(hooks), hooksBackups[0]), "utf8"), hooksOriginal);
  assert.equal((await stat(join(dirname(settings), settingsBackups[0]))).mode & 0o777, 0o600);
  assert.equal((await stat(join(dirname(hooks), hooksBackups[0]))).mode & 0o777, 0o600);
  assert.equal((await stat(settings)).mode & 0o777, 0o600);
  assert.equal((await stat(hooks)).mode & 0o777, 0o600);
  const liveSettings = JSON.parse(await readFile(settings, "utf8"));
  const liveHooks = JSON.parse(await readFile(hooks, "utf8"));
  assert.equal(liveSettings.unmanaged, undefined);
  assert.equal(liveSettings.colorScheme, "tokyo night");
  assert.equal(liveHooks.unmanaged, undefined);
  assert.deepEqual(Object.keys(liveHooks), ["agent-state"]);
  assert.deepEqual((await readdir(dirname(settings))).filter((name) => name.startsWith(".")), []);
  assert.deepEqual((await readdir(dirname(hooks))).filter((name) => name.startsWith(".")), []);

  await writeFile(settings, settingsOriginal, { mode: 0o644 });
  await writeFile(hooks, hooksOriginal, { mode: 0o644 });
  const beforeDry = { settings: await readdir(dirname(settings)), hooks: await readdir(dirname(hooks)) };
  const dry = await runActivation(activation, home, { dryRun: true });
  assert.doesNotMatch(dry.stdout + dry.stderr, /DUMMY_AGY_SETTINGS_SECRET_789|DUMMY_AGY_HOOKS_SECRET_012/);
  assert.equal(await readFile(settings, "utf8"), settingsOriginal);
  assert.equal(await readFile(hooks, "utf8"), hooksOriginal);
  assert.deepEqual(await readdir(dirname(settings)), beforeDry.settings);
  assert.deepEqual(await readdir(dirname(hooks)), beforeDry.hooks);

  const settingsVictim = join(home, "settings-victim.txt");
  const hooksVictim = join(home, "hooks-victim.txt");
  await writeFile(settingsVictim, "VICTIM_SETTINGS_CONTENT");
  await writeFile(hooksVictim, "VICTIM_HOOKS_CONTENT");
  await unlink(settings);
  await unlink(hooks);
  await symlink(settingsVictim, settings);
  await symlink(hooksVictim, hooks);
  const linked = await runActivation(activation, home);
  assert.doesNotMatch(linked.stdout + linked.stderr, /VICTIM_SETTINGS_CONTENT|VICTIM_HOOKS_CONTENT/);
  assert.equal(await readFile(settingsVictim, "utf8"), "VICTIM_SETTINGS_CONTENT");
  assert.equal(await readFile(hooksVictim, "utf8"), "VICTIM_HOOKS_CONTENT");
  assert.equal((await lstat(settings)).isFile(), true);
  assert.equal((await lstat(settings)).isSymbolicLink(), false);
  assert.equal((await lstat(hooks)).isFile(), true);
  assert.equal((await lstat(hooks)).isSymbolicLink(), false);
  assert.equal((await stat(settings)).mode & 0o777, 0o600);
  assert.equal((await stat(hooks)).mode & 0o777, 0o600);
  assert.equal(JSON.parse(await readFile(settings, "utf8")).unmanaged, undefined);
  assert.equal(JSON.parse(await readFile(hooks, "utf8")).unmanaged, undefined);
  assert.deepEqual(
    (await readdir(dirname(settings))).filter((name) => /^settings\.json\.drift\..*\.json$/.test(name)),
    settingsBackups,
  );
  assert.deepEqual(
    (await readdir(dirname(hooks))).filter((name) => /^hooks\.json\.drift\..*\.json$/.test(name)),
    hooksBackups,
  );

  const settingsDirVictim = join(home, "settings-victim-dir");
  const hooksDirVictim = join(home, "hooks-victim-dir");
  await mkdir(settingsDirVictim);
  await mkdir(hooksDirVictim);
  await writeFile(join(settingsDirVictim, "marker.txt"), "AGY_SETTINGS_DIR_VICTIM");
  await writeFile(join(hooksDirVictim, "marker.txt"), "AGY_HOOKS_DIR_VICTIM");
  await unlink(settings);
  await unlink(hooks);
  await symlink(settingsDirVictim, settings);
  await symlink(hooksDirVictim, hooks);
  const dirLinked = await runActivation(activation, home);
  assert.doesNotMatch(dirLinked.stdout + dirLinked.stderr, /AGY_SETTINGS_DIR_VICTIM|AGY_HOOKS_DIR_VICTIM/);
  assert.deepEqual(await readdir(settingsDirVictim), ["marker.txt"]);
  assert.deepEqual(await readdir(hooksDirVictim), ["marker.txt"]);
  assert.equal(await readFile(join(settingsDirVictim, "marker.txt"), "utf8"), "AGY_SETTINGS_DIR_VICTIM");
  assert.equal(await readFile(join(hooksDirVictim, "marker.txt"), "utf8"), "AGY_HOOKS_DIR_VICTIM");
  assert.equal((await lstat(settings)).isFile(), true);
  assert.equal((await lstat(settings)).isSymbolicLink(), false);
  assert.equal((await lstat(hooks)).isFile(), true);
  assert.equal((await lstat(hooks)).isSymbolicLink(), false);
  assert.equal((await stat(settings)).mode & 0o777, 0o600);
  assert.equal((await stat(hooks)).mode & 0o777, 0o600);
  assert.equal(JSON.parse(await readFile(settings, "utf8")).unmanaged, undefined);
  assert.equal(JSON.parse(await readFile(hooks, "utf8")).unmanaged, undefined);
  assert.deepEqual((await readdir(dirname(settings))).filter((name) => name.startsWith(".")), []);
  assert.deepEqual((await readdir(dirname(hooks))).filter((name) => name.startsWith(".")), []);
});
