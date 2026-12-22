import assert from "node:assert/strict";
import test from "node:test";
import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { chmod, lstat, mkdir, mkdtemp, readFile, readdir, rm, stat, symlink, unlink, utimes, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { homedir } from "node:os";

const execute = promisify(execFile);
// Use the actual Nix-evaluated activation, not a duplicate of its shell logic.
const activation = process.env.OPENCODE_TEST_CLI_ACTIVATION;
const options = { skip: !activation && "Set OPENCODE_TEST_CLI_ACTIVATION to the evaluated activation script" };
const artifacts = join(homedir(), "ai/artifacts/nixos-configs/opencode-cli-tests");

async function fixture() {
  await mkdir(artifacts, { recursive: true });
  const home = await mkdtemp(join(artifacts, "settings-"));
  const directory = join(home, ".config/opencode");
  await mkdir(directory, { recursive: true });
  const config = join(directory, "cli.json");
  // Home Manager's activation provides `run` (prints instead of running when
  // DRY_RUN is set); the extracted snippet needs the same helper.
  const run = (dryRun = false) => execute("bash", ["-euc", 'run() { if [[ -v DRY_RUN ]]; then echo "$@"; else "$@"; fi; }; source "$0"', activation], {
    env: { ...process.env, HOME: home, ...(dryRun ? { DRY_RUN: "1" } : {}) },
  });
  const backups = async () => (await readdir(directory)).filter((name) => /^cli\.json\.drift\..*\.json$/.test(name));
  return { config, directory, run, backups };
}

test("fresh CLI settings do not report drift or create a backup", options, async () => {
  const { config, run, backups } = await fixture();
  const result = await run();
  assert.doesNotMatch(result.stdout, /has drifted/);
  assert.equal(JSON.parse(await readFile(config, "utf8")).tabs.mode, "off");
  assert.deepEqual(await backups(), []);
});

test("CLI activation disables noisy builtin notifications", options, async () => {
  const { config, run } = await fixture();
  await run();
  const live = JSON.parse(await readFile(config, "utf8"));
  assert.deepEqual(live.plugins, ["-opencode.notifications"]);
  assert.equal(live.attention.sound, true);
});

test("notification override preserves unrelated CLI plugin order and options", options, async () => {
  const { config, run, backups } = await fixture();
  await run();
  const live = JSON.parse(await readFile(config, "utf8"));
  const external = { package: "example-plugin", options: { compact: true } };
  live.plugins = ["-opencode.notifications", "*", external, "-team.*", "-opencode.notifications"];
  live.session.permissions = "autoaccept";
  await writeFile(config, JSON.stringify(live));
  await run();
  const merged = JSON.parse(await readFile(config, "utf8"));
  assert.deepEqual(merged.plugins, ["*", external, "-team.*", "-opencode.notifications"]);
  assert.equal(merged.session.permissions, "autoaccept");
  const saved = await backups();
  assert.equal(saved.length, 1);
  const second = await run();
  assert.doesNotMatch(second.stdout, /has drifted/);
  assert.deepEqual(await backups(), saved);
});

test("managed CLI drift warns, redacts unmanaged secrets, and backs up privately before merging", options, async () => {
  const { config, directory, run, backups } = await fixture();
  await run();
  const live = JSON.parse(await readFile(config, "utf8"));
  live.tabs.mode = "on";
  live.tabs.scope = "global";
  live.attention.volume = 0.2;
  live.session.permissions = "autoaccept";
  live.unmanaged = { apiKey: "DUMMY_CLI_DRIFT_SECRET_321" };
  const original = `${JSON.stringify(live, null, 4)}\n`;
  await writeFile(config, original, { mode: 0o644 });
  const result = await run();
  assert.match(result.stdout, /has drifted/);
  assert.doesNotMatch(result.stdout + result.stderr, /DUMMY_CLI_DRIFT_SECRET_321/);
  const saved = await backups();
  assert.equal(saved.length, 1);
  assert.match(saved[0], /^cli\.json\.drift\.\d+\.\d+\.json$/);
  const backup = join(directory, saved[0]);
  assert.equal(await readFile(backup, "utf8"), original);
  assert.equal((await stat(backup)).mode & 0o777, 0o600);
  const merged = JSON.parse(await readFile(config, "utf8"));
  assert.equal(merged.tabs.mode, "off");
  assert.equal(merged.tabs.scope, "global");
  assert.equal(merged.attention.volume, 0.2);
  assert.equal(merged.session.permissions, "autoaccept");
  assert.deepEqual(merged.unmanaged, { apiKey: "DUMMY_CLI_DRIFT_SECRET_321" });
  assert.equal((await stat(config)).mode & 0o777, 0o600);
  assert.deepEqual((await readdir(directory)).filter((name) => name.startsWith(".")), []);
  const second = await run();
  assert.doesNotMatch(second.stdout, /has drifted/);
  assert.deepEqual(await backups(), saved);
});

test("formatting and unrelated CLI changes do not report drift or create backups", options, async () => {
  const { config, run, backups } = await fixture();
  await run();
  const live = JSON.parse(await readFile(config, "utf8"));
  live.session.permissions = "autoaccept";
  const original = JSON.stringify(live);
  await writeFile(config, original);
  const result = await run();
  assert.doesNotMatch(result.stdout, /has drifted/);
  assert.deepEqual(await backups(), []);
  assert.equal(JSON.parse(await readFile(config, "utf8")).session.permissions, "autoaccept");
});

test("CLI drift keeps the five newest backups without touching other files", options, async () => {
  const { config, directory, run, backups } = await fixture();
  await run();
  for (let i = 1; i <= 6; i++) {
    const path = join(directory, `cli.json.drift.${i}.json`);
    await writeFile(path, String(i));
    await utimes(path, i, i);
  }
  const other = join(directory, "opencode.json.drift.1.json");
  await writeFile(other, "leave untouched");
  const live = JSON.parse(await readFile(config, "utf8"));
  live.tabs.mode = "on";
  await writeFile(config, JSON.stringify(live));
  await run();
  const saved = await backups();
  assert.equal(saved.length, 5);
  assert(!saved.includes("cli.json.drift.1.json"));
  assert(!saved.includes("cli.json.drift.2.json"));
  assert.equal(await readFile(other, "utf8"), "leave untouched");
});

test("CLI drift dry runs do not write, back up, or prune", options, async () => {
  const { config, directory, run, backups } = await fixture();
  await run();
  for (let i = 1; i <= 6; i++) await writeFile(join(directory, `cli.json.drift.${i}.json`), String(i));
  const live = JSON.parse(await readFile(config, "utf8"));
  live.tabs.mode = "on";
  live.unmanaged = { apiKey: "DUMMY_CLI_DRY_RUN_SECRET_654" };
  const original = JSON.stringify(live);
  await writeFile(config, original);
  const before = await backups();
  const beforeEntries = await readdir(directory);
  const result = await run(true);
  assert.doesNotMatch(result.stdout + result.stderr, /DUMMY_CLI_DRY_RUN_SECRET_654/);
  assert.equal(await readFile(config, "utf8"), original);
  assert.deepEqual(await backups(), before);
  assert.deepEqual(await readdir(directory), beforeEntries);
});

test("CLI activation replaces a symlink without writing its target", options, async () => {
  const { config, directory, run, backups } = await fixture();
  const victim = join(directory, "victim.txt");
  await writeFile(victim, "CLI_SYMLINK_TARGET_DO_NOT_TOUCH", { mode: 0o644 });
  await symlink(victim, config);
  const result = await run();
  assert.doesNotMatch(result.stdout + result.stderr, /CLI_SYMLINK_TARGET_DO_NOT_TOUCH/);
  assert.equal(await readFile(victim, "utf8"), "CLI_SYMLINK_TARGET_DO_NOT_TOUCH");
  assert.equal((await stat(victim)).mode & 0o777, 0o644);
  assert.equal((await lstat(config)).isFile(), true);
  assert.equal((await lstat(config)).isSymbolicLink(), false);
  assert.equal(JSON.parse(await readFile(config, "utf8")).tabs.mode, "off");
  assert.equal((await stat(config)).mode & 0o777, 0o600);
  assert.deepEqual(await backups(), []);
});

test("CLI activation secures an unchanged readable file without rewriting", options, async () => {
  const { config, run, backups } = await fixture();
  await run();
  const content = await readFile(config, "utf8");
  const inode = (await stat(config)).ino;
  await chmod(config, 0o644);
  const dry = await run(true);
  assert.doesNotMatch(dry.stdout, /has drifted/);
  assert.equal((await stat(config)).mode & 0o777, 0o644);
  const result = await run();
  assert.doesNotMatch(result.stdout, /has drifted/);
  assert.equal(await readFile(config, "utf8"), content);
  assert.equal((await stat(config)).mode & 0o777, 0o600);
  assert.equal((await stat(config)).ino, inode);
  assert.deepEqual(await backups(), []);
});

test("CLI activation does not chmod or rewrite a matching symlink target", options, async () => {
  const { config, directory, run, backups } = await fixture();
  await run();
  const managed = await readFile(config, "utf8");
  const victim = join(directory, "victim.txt");
  await writeFile(victim, managed, { mode: 0o644 });
  await unlink(config);
  await symlink(victim, config);
  const result = await run();
  assert.equal(await readFile(victim, "utf8"), managed);
  assert.equal((await stat(victim)).mode & 0o777, 0o644);
  assert.equal((await lstat(config)).isFile(), true);
  assert.equal((await lstat(config)).isSymbolicLink(), false);
  assert.equal((await stat(config)).mode & 0o777, 0o600);
  assert.equal(await readFile(config, "utf8"), managed);
  assert.deepEqual(await backups(), []);
});

test("CLI activation replaces a directory symlink without writing into the target", options, async () => {
  const { config, directory, run, backups } = await fixture();
  const victimDir = join(directory, "victim-dir");
  await mkdir(victimDir);
  await writeFile(join(victimDir, "marker.txt"), "CLI_DIRECTORY_VICTIM");
  await symlink(victimDir, config);
  await run();
  assert.equal(await readFile(join(victimDir, "marker.txt"), "utf8"), "CLI_DIRECTORY_VICTIM");
  assert.deepEqual(await readdir(victimDir), ["marker.txt"]);
  assert.equal((await lstat(config)).isFile(), true);
  assert.equal((await lstat(config)).isSymbolicLink(), false);
  assert.equal((await stat(config)).mode & 0o777, 0o600);
  assert.equal(JSON.parse(await readFile(config, "utf8")).tabs.mode, "off");
  assert.deepEqual(await backups(), []);
});

test("CLI activation guards actual directories and retries", options, async () => {
  const { config, directory, run, backups } = await fixture();
  await mkdir(config);
  await writeFile(join(config, "marker.txt"), "CLI_ACTUAL_DIRECTORY");
  await assert.rejects(run(), (error) => {
    assert.match(error.stderr, /Failed to write/);
    return true;
  });
  assert.equal(await readFile(join(config, "marker.txt"), "utf8"), "CLI_ACTUAL_DIRECTORY");
  assert.deepEqual(await readdir(config), ["marker.txt"]);
  await rm(config, { recursive: true });
  await run();
  assert.equal((await lstat(config)).isFile(), true);
  assert.equal((await stat(config)).mode & 0o777, 0o600);
  assert.equal(JSON.parse(await readFile(config, "utf8")).tabs.mode, "off");
  assert.deepEqual(await backups(), []);
});

test("CLI backup failure keeps live settings and retries", options, async () => {
  const { config, directory, run, backups } = await fixture();
  await run();
  const live = JSON.parse(await readFile(config, "utf8"));
  live.tabs.mode = "on";
  const original = JSON.stringify(live);
  await writeFile(config, original);
  await chmod(config, 0o644);
  await chmod(directory, 0o555);
  try {
    const result = await run();
    assert.match(result.stderr, /Failed to back up/);
    assert.equal(await readFile(config, "utf8"), original);
    assert.equal((await stat(config)).mode & 0o777, 0o644);
    assert.deepEqual(await backups(), []);
  } finally {
    await chmod(directory, 0o755);
  }
  const retry = await run();
  assert.match(retry.stdout, /has drifted/);
  assert.equal(JSON.parse(await readFile(config, "utf8")).tabs.mode, "off");
  assert.equal((await stat(config)).mode & 0o777, 0o600);
  const saved = await backups();
  assert.equal(saved.length, 1);
  assert.match(saved[0], /^cli\.json\.drift\.\d+\.\d+\.json$/);
  assert.equal(await readFile(join(directory, saved[0]), "utf8"), original);
});

test("invalid CLI JSON is kept aside and replaced without aborting", options, async () => {
  const { config, directory, run, backups } = await fixture();
  for (const invalid of [
    "invalid JSON",
    "",
    "   \n",
    "{}\n{}",
    "[]",
    "null",
    '{"token":"DUMMY_CLI_INVALID_SECRET_987"',
  ]) {
    await writeFile(config, invalid);
    const result = await run();
    assert.match(result.stdout, /not a single JSON object/);
    assert.doesNotMatch(result.stdout + result.stderr, /DUMMY_CLI_INVALID_SECRET_987/);
    assert.equal(JSON.parse(await readFile(config, "utf8")).tabs.mode, "off");
    const kept = (await readdir(directory)).filter((name) => /^cli\.json\.invalid\./.test(name));
    const keptContents = await Promise.all(kept.map((name) => readFile(join(directory, name), "utf8")));
    assert(keptContents.includes(invalid));
    for (const name of kept) {
      assert.equal((await stat(join(directory, name))).mode & 0o777, 0o600);
    }
    assert.deepEqual(await backups(), []);
  }
  assert((await stat(config)).isFile());
  assert.equal((await stat(config)).mode & 0o777, 0o600);
});
