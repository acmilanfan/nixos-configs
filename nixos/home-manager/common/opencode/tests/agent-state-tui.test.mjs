import assert from "node:assert/strict";
import childProcess from "node:child_process";
import { mkdir, mkdtemp, readFile, rm } from "node:fs/promises";
import { syncBuiltinESMExports } from "node:module";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";

// Capture the execFile boundary before the plugin promisifies it. Never start a
// real tmux client, agent-state helper, or OpenCode server.
const calls = [];
const original = childProcess.execFile;
childProcess.execFile = (name, args, callback) => {
  calls.push([name, ...args]);
  callback(null, "");
};
syncBuiltinESMExports();
const { default: plugin } = await import("../agent-state-tui.mjs");
childProcess.execFile = original;
syncBuiltinESMExports();

async function setup(t) {
  calls.length = 0;
  const { TMUX, TMUX_PANE, XDG_STATE_HOME } = process.env;
  const home = await mkdtemp(join(tmpdir(), "tui-ack-"));
  process.env.XDG_STATE_HOME = home;
  process.env.TMUX = "/stub,987,0";
  process.env.TMUX_PANE = "%1";
  t.after(() => {
    for (const [key, value] of Object.entries({ TMUX, TMUX_PANE, XDG_STATE_HOME })) {
      if (value === undefined) delete process.env[key];
      else process.env[key] = value;
    }
    return rm(home, { recursive: true, force: true });
  });
  let now = 0;
  let refresh;
  t.mock.method(Date, "now", () => now);
  t.mock.method(globalThis, "setInterval", (callback) => { refresh = callback; });
  const data = { route: "ses_A", permissions: ["p1"], form: false };
  const cleanup = plugin.setup({
    ui: { router: { current: () => ({ type: "session", sessionID: data.route }) } },
    data: { session: {
      family: () => ["ses_child"],
      permission: { list: (id) => id === "ses_child" ? data.permissions.map((id) => ({ id })) : [] },
      form: { list: () => data.form ? [{ id: "question" }] : [] },
      status: () => data.idle ? "idle" : "running",
      get: () => ({}),
    } },
  });
  t.after(cleanup);
  const flush = () => new Promise((resolve) => setImmediate(resolve));
  await flush();
  return {
    data,
    home,
    tick: async (time) => { now = time; refresh(); await flush(); },
    alerts: () => calls.filter(([cmd, ...args]) =>
      cmd === "agent-state" && args.includes("needs-input") && !args.includes("--quiet")),
  };
}

test("route acknowledgments sample after each request including unchanged and switched tabs", async (t) => {
  const { home, data, tick } = await setup(t);
  const dir = join(home, "pr-watch/routes-987-%1");
  data.permissions = [];
  data.idle = true;
  await tick(500);
  const before = calls.length;
  await mkdir(join(dir, "text1234"), { recursive: true });
  await tick(1000);
  assert.equal(await readFile(join(dir, "text1234/ack"), "utf8"), "ses_A:done\n");
  assert.equal(calls.length, before);
  data.route = "ses_B";
  data.form = true;
  await mkdir(join(dir, "enter123"));
  await tick(1500);
  assert.equal(await readFile(join(dir, "enter123/ack"), "utf8"), "ses_B:needs-input\n");
  assert.equal(await readFile(join(dir, "text1234/ack"), "utf8"), "ses_A:done\n");
});

test("800ms permission updates pane immediately and never alerts the desktop", async (t) => {
  const { data, tick, alerts } = await setup(t);
  assert.ok(calls.some(([cmd, ...args]) => cmd === "agent-state" && args.includes("needs-input")));
  await tick(500);
  data.permissions = [];
  await tick(1000);
  await tick(2000);
  assert.equal(alerts().length, 0);
  assert.ok(calls.some(([cmd, ...args]) => cmd === "agent-state" && args.includes("running")));
});

test("a genuinely pending child permission alerts once after 1.5s, even with churn", async (t) => {
  const { data, tick, alerts } = await setup(t);
  await tick(1000);
  assert.equal(alerts().length, 0);
  data.permissions.push("p2");
  await tick(1500);
  await tick(2000);
  assert.equal(alerts().length, 1);
});

test("a question during permission grace alerts immediately and only once", async (t) => {
  const { data, tick, alerts } = await setup(t);
  assert.equal(alerts().length, 0);
  data.form = true;
  await tick(500);
  assert.equal(alerts().length, 1);
  await tick(2000);
  assert.equal(alerts().length, 1);
});

test("different requests and selected sessions cannot inherit elapsed grace", async (t) => {
  const { data, tick, alerts } = await setup(t);
  data.permissions = ["p2"];
  await tick(1000);
  await tick(1500);
  data.route = "ses_B";
  await tick(2000);
  assert.ok(calls.some(([cmd, ...args]) => cmd === "tmux" && args.includes("ses_B")));
  await tick(3000);
  assert.equal(alerts().length, 0);
  await tick(3500);
  assert.equal(alerts().length, 1);
});
