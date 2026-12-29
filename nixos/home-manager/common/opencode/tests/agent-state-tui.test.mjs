import assert from "node:assert/strict";
import childProcess from "node:child_process";
import { syncBuiltinESMExports } from "node:module";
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
  const { TMUX, TMUX_PANE } = process.env;
  process.env.TMUX = "stub";
  process.env.TMUX_PANE = "%1";
  t.after(() => {
    for (const [key, value] of Object.entries({ TMUX, TMUX_PANE })) {
      if (value === undefined) delete process.env[key];
      else process.env[key] = value;
    }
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
      status: () => "running",
      get: () => ({}),
    } },
  });
  t.after(cleanup);
  const flush = () => new Promise((resolve) => setImmediate(resolve));
  await flush();
  return {
    data,
    tick: async (time) => { now = time; refresh(); await flush(); },
    alerts: () => calls.filter(([cmd, ...args]) =>
      cmd === "agent-state" && args.includes("needs-input") && !args.includes("--quiet")),
  };
}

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
