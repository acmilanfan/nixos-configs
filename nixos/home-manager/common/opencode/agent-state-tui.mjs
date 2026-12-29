import { execFile } from "node:child_process";
import { existsSync, readdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { promisify } from "node:util";

const execute = promisify(execFile);

const permissionGrace = 1500;

// Discover challenges before reading the router. No idle subprocesses, API
// calls or writes. A watch can time out and remove its directory at any time.
function routeRequests(dir) {
  if (!dir || !existsSync(dir)) return [];
  try {
    return readdirSync(dir, { withFileTypes: true })
      .filter((entry) => entry.isDirectory() && /^[a-zA-Z0-9]{8}$/.test(entry.name))
      .map((entry) => join(dir, entry.name, "ack"));
  } catch {
    return [];
  }
}

function sample(ctx) {
  const route = ctx.ui.router.current();
  if (route.type !== "session") return { sessionID: null, state: "off", permissions: [] };
  const sessionID = route.sessionID;
  const family = [...new Set([sessionID, ...ctx.data.session.family(sessionID)])];
  const permissions = family.flatMap((id) =>
    (ctx.data.session.permission.list(id) ?? []).map((request) => `${sessionID}:${id}:${request.id}`));
  const question = family.some((id) => ctx.data.session.form.list(id)?.length);
  const running = family.some((id) => ctx.data.session.status(id) === "running");
  const failed = ctx.data.session.get(sessionID)?.outcome === "failed";
  const urgent = question || (!running && failed);
  const state = urgent || permissions.length ? "needs-input" : running ? "running" : "done";
  return { sessionID, state, permissions, urgent };
}

export function paneStatus(ctx) {
  const { sessionID, state } = sample(ctx);
  return { sessionID, state };
}

export default {
  id: "agent-state.tui",
  setup(ctx) {
    // This code runs in the terminal client, so TMUX_PANE refers to this
    // window even when several clients share one detached server.
    if (!process.env.TMUX || !process.env.TMUX_PANE) return;
    const pane = process.env.TMUX_PANE;
    const server = process.env.TMUX.split(",").at(-2);
    const home = process.env.XDG_STATE_HOME || `${process.env.HOME}/.local/state`;
    const dir = /^\d+$/.test(server) && /^%\d+$/.test(pane)
      ? join(home, "pr-watch", `routes-${server}-${pane}`) : null;
    let previous = "";
    let firstSeen = new Map();
    let revision = 0;
    let pending = Promise.resolve();
    const refresh = () => {
      const requests = routeRequests(dir);
      const { sessionID, state, permissions, urgent } = sample(ctx);
      for (const ack of requests) {
        try {
          writeFileSync(ack, `${sessionID}:${state}\n`, { flag: "wx", mode: 0o600 });
        } catch {
          // Expired or already answered. Never overwrite an earlier sample.
        }
      }
      // Only a continuously pending request earns a desktop alert. A new
      // request, including in another tab, gets its own grace period.
      const now = Date.now();
      firstSeen = new Map(permissions.map((id) => [id, firstSeen.get(id) ?? now]));
      const quiet = !urgent && permissions.length > 0 &&
        permissions.every((id) => now - firstSeen.get(id) < permissionGrace);
      const key = `${sessionID}:${state}:${quiet}`;
      if (key === previous) return;
      previous = key;
      const current = ++revision;
      pending = pending.then(async () => {
        if (current !== revision) return;
        try {
          if (sessionID) {
            await execute("tmux", ["set-option", "-p", "-t", pane, "@opencode-session", sessionID]);
          } else {
            await execute("tmux", ["set-option", "-pu", "-t", pane, "@opencode-session"]);
          }
          if (current !== revision) return;
          const flags = state === "needs-input" ? [quiet ? "--quiet" : "--notify"] : [];
          await execute("agent-state", [...flags, "--agent", "opencode", "--state", state]);
        } catch {
          // Closing a tmux pane or a missing optional helper is harmless.
          if (current === revision) previous = "";
        }
      });
    };
    refresh();
    // Poll cached client state, not the API. Also catches tab/session changes
    // that emit no server event. Subprocesses run only when the state changes.
    const timer = setInterval(refresh, 500);
    return async () => {
      clearInterval(timer);
      revision++;
      await pending;
      await execute("agent-state", ["--agent", "opencode", "--state", "off"]).catch(() => {});
      await execute("tmux", ["set-option", "-pu", "-t", pane, "@opencode-session"]).catch(() => {});
    };
  },
};
