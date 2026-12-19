#!/usr/bin/env node
// Pure tests for Quickshell's workspace-tag bank selection and focus dispatch.
const assert = require("node:assert/strict");
const path = require("node:path");
const {
  bankWorkspaces,
  workspaceFocusDispatch,
} = require(path.join(__dirname, "../../../../../dotfiles/quickshell/shell/bank.js"));

const range = (lo, hi) => Array.from({ length: hi - lo + 1 }, (_, i) => lo + i);
const base = {
  dual: true,
  top: false,
  internalBottom: false,
  glasses: false,
  external: false,
  glassesPresent: false,
  backpack: false,
  ownWorkspaces: [7, 8],
};

assert.deepEqual(
  bankWorkspaces({ ...base, top: true }),
  range(11, 20),
  "dual top bank",
);
assert.deepEqual(
  bankWorkspaces({ ...base, internalBottom: true }),
  range(1, 10),
  "dual bottom bank",
);
assert.deepEqual(
  bankWorkspaces({ ...base, glasses: true, ownWorkspaces: [21] }),
  [21],
  "dual external glasses without backpack keep own workspaces",
);
assert.deepEqual(
  bankWorkspaces({ ...base, dual: false, glasses: true }),
  range(1, 10),
  "non-dual glasses keep 1-10 bank",
);
assert.deepEqual(
  bankWorkspaces({ ...base, dual: false, glasses: true, backpack: true }),
  range(1, 20),
  "backpack glasses expose all 20 tags",
);
assert.deepEqual(
  bankWorkspaces({ ...base, glasses: true, backpack: true, ownWorkspaces: [21] }),
  range(1, 20),
  "backpack glasses expose all 20 tags even in dual mode state",
);
assert.deepEqual(
  bankWorkspaces({ ...base, dual: false, top: true, glassesPresent: true }),
  range(11, 20),
  "laptop-top with glasses keeps 11-20 on internal top",
);
assert.deepEqual(
  bankWorkspaces({ ...base, dual: false, top: true, glassesPresent: false }),
  range(1, 20),
  "single screen top exposes all 20",
);
assert.deepEqual(
  bankWorkspaces({ ...base, dual: false, external: true, ownWorkspaces: [4, 5] }),
  [4, 5],
  "other external monitor keeps own workspaces",
);
assert.deepEqual(
  bankWorkspaces({ ...base, dual: false, backpack: true }),
  range(1, 10),
  "non-glasses bar keeps existing fallback even while backpack latched",
);

for (let id = 1; id <= 20; id++) {
  assert.equal(
    workspaceFocusDispatch(id),
    `hl.dsp.focus({workspace = '${id}'})`,
    `focus dispatch for workspace ${id}`,
  );
}

console.log("quickshell-bank tests passed");
