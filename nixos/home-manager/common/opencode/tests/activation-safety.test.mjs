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
  readdir,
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
let generation;

before(async () => {
  await mkdir(scratch, { recursive: true });
  const root = await mkdtemp(join(scratch, "evaluation-"));
  const secretsFile = join(root, "secrets.yaml");
  await writeFile(secretsFile, ciphertext);
  const evaluate = async (username) => {
    const result = await execute("nix", [
      "eval", "--impure", "--json", "--file", fixturePath, "--apply",
      `f: f { secretsFile = ${JSON.stringify(secretsFile)}; username = ${JSON.stringify(username)}; }`,
    ], { timeout: 120000 });
    return JSON.parse(result.stdout);
  };
  homeData = await evaluate("gentooway");
  workData = await evaluate("andreishumailov");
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
