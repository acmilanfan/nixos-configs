import { execFile } from "node:child_process";
import { promisify } from "node:util";

const execute = promisify(execFile);

const permissionGrace = 1500;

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
    let previous = "";
    let firstSeen = new Map();
    let revision = 0;
    let pending = Promise.resolve();
    const refresh = () => {
      const { sessionID, state, permissions, urgent } = sample(ctx);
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
