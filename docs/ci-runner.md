# Nix-managed CI runner account and daemon

Moving to another Mac or a dedicated CI Mac mini: see
[ci-runner-setup.md](ci-runner-setup.md).

mac-home now creates a hidden, headless `weekenduo-ci` service account and can
run GitLab Runner as a system LaunchDaemon. No GUI login or account password is
needed.

## Account

The module owns:

```nix
users.knownUsers = [ "weekenduo-ci" ];
users.users.weekenduo-ci = {
  uid = 599;
  gid = 20;
  home = "/Users/weekenduo-ci";
  createHome = true;
  isHidden = true;
  description = "Weekenduo local CI runner";
  shell = "/bin/bash";
  packages = [ nodejs_22 go git curl docker colima gitlab-runner ];
};
```

nix-darwin creates it with `sysadminctl -addUser` during activation. It cannot
set a macOS password/SecureToken, so this account is intentionally **hidden and
headless**; it cannot be used for GUI login. If the account is removed from
`users.knownUsers`, nix-darwin can delete the account and home directory.

`users.users.weekenduo-ci.packages` creates the rooted per-user profile at
`/etc/profiles/per-user/weekenduo-ci`, used by runner jobs. Node 22 includes
Corepack; a separate corepack package would conflict.

The account is managed even while `services.ciRunner.enable = false`; only the
runner daemon/config is gated. Change `uid` if `599` conflicts with an existing
account.

## Prerequisites

1. Create one project runner in each GitLab project (`weekenduo/backend` and
   `weekenduo/duomobile`), tagged `weekenduo-laptop-ci` **and**
   `weekenduo-laptop-full`, locked, no untagged jobs. Full E2E jobs require both
   tags; the nightly preflight fails fast if the runner lacks the full tag.
   Copy the two `glrt-…` tokens.
2. Add them to the encrypted secrets:

   ```yaml
   gitlab_runner:
     backend_token: glrt-…
     frontend_token: glrt-…
   ```

3. Re-wrap the sops data key for the mac-home host age recipient:

   ```sh
   sops updatekeys secrets/secrets.yaml
   ```

   At activation, Nix derives a root-only age key from
   `/etc/ssh/ssh_host_ed25519_key` into `/var/lib/sops-nix/age.key` and sops uses
   that key file. The host key can therefore decrypt the shared secrets file;
   a dedicated age key and separate CI sops file is the stricter alternative.

4. No manual Colima start is normally needed. The runner's `pre_build_script`
   runs `/etc/profiles/per-user/weekenduo-ci/bin/ci-colima-ensure`, which starts
   the **dedicated** CI Colima VM on demand with
   `colima start --cpu 8 --memory 16 --disk 60 --activate=false`, verifies
   `colima status` and the CI Docker socket, and fails the job closed if Docker
   is unavailable. The VM stays running between jobs.

   The guard records the resolved current Colima wrapper path in
   `/Users/weekenduo-ci/.cache/weekenduo-ci/colima-runtime`. The stamp certifies
   only the last **runner-managed** start: if a Nix rebuild updates Colima or
   Lima, the next job resolves the profile inside the kernel-held
   `ci-colima-ensure` lock, requires a confirmed old-VM stop, starts a fresh VM
   with that exact wrapper, verifies hostagent/status/Docker, and atomically
   publishes the new stamp. Failed recovery leaves no stamp and fails the job.
   This does not detect a manually started older wrapper while the stamp still
   matches, so after any out-of-band lifecycle change or rollback drain both
   runners and remove the stamp before the next job.

   The lifecycle lock does **not** wait for active jobs. Drain **both** runner
   registrations before rebuilding or changing Colima/Lima, and before removing
   or invalidating the stamp; otherwise the next job may stop a VM still used
   by an active job. The first job with a missing stamp (first deployment or
   after manual invalidation) also performs a managed start/restart.
   Do **not** point it at the personal `/Users/gentooway/.colima` socket; that
   would let CI jobs control personal containers/images. After the first job,
   record the CI daemon ID in
   `/Users/weekenduo-ci/.config/weekenduo-ci/runtime.json` (see the E2E runbook).

## Enable

Uncomment in `darwin/mac-home.nix`:

```nix
services.ciRunner.enable = true;
```

Rebuild:

```sh
sudo darwin-rebuild switch --flake "$HOME/configs/nixos-configs#mac-home"
```

This installs:

- system LaunchDaemon `org.nixos.local.weekenduo-ci-runner`, running as `weekenduo-ci`
  with `gitlab-runner run`;
- the root one-shot daemon `org.nixos.local.weekenduo-ci-config` waits for the
  sops template at its default root-only rendered path
  `/run/secrets/rendered/gitlab-runner-config` and pipes its content on stdin
  to the publisher helper running as `weekenduo-ci`. The publisher owns
  `/Users/weekenduo-ci/.gitlab-runner` (`0700`) and publishes
  `config.toml` as a regular `0600` file owned by `weekenduo-ci` via an atomic
  rename. It repairs stale symlinks, incorrect ownership/mode and a symlinked
  config directory even when the bytes match, without root writing through
  user-controlled links. A changed or repaired file restarts the runner once.
  A definite failure before publication keeps the old file. If publication
  may have completed, or the restart fails, a pending marker requests a
  restart on the next successful invocation even if the bytes match. This
  can cause one extra restart after an ambiguous failure. After fixing the
  cause, run `sudo launchctl kickstart system/org.nixos.local.weekenduo-ci-config`
  or wait for the next secrets generation or boot. The
  config contains two runners, concurrency 2,
  a 420-second shutdown grace, CI builds/cache, Docker/Testcontainers/status
  environment and an on-demand `ci-colima-ensure` `pre_build_script`. Colima
  lifecycle operations use a kernel-held `flock` so two jobs cannot race the
  same VM and a dead job cannot leave a blocking lock; drain both runners
  before changing Colima/Lima or resetting the runtime stamp;
- owned `~/ci-builds`, `~/ci-cache`, `~/ai/artifacts`, `~/Library/Logs` dirs;
  `.gitlab-runner` is created and repaired by the service-user publisher.

No Home Manager user or GUI LaunchAgent is involved. The runner starts at boot
without a login session.

## Verify

```sh
sudo launchctl print system/org.nixos.local.weekenduo-ci-runner
stat -f '%Su %Sp %N' /Users/weekenduo-ci/.gitlab-runner/config.toml
sudo -u weekenduo-ci -H /etc/profiles/per-user/weekenduo-ci/bin/node --version
```

Expected: daemon running, config is a **regular file** owned `weekenduo-ci`
with mode `-rw-------` (not a symlink into `/run/secrets`), Node 22. GitLab
should show both runners online. Run a real test job to verify `node`, `go`,
`docker` and the CI Docker daemon.

The Nix store contains only sops placeholders; the decrypted tokens exist only
in the runtime config.

## Nightly power schedule

`mac-home` installs `org.nixos.local.weekenduo-ci-wake`, a root one-shot daemon
that runs at boot:

```sh
pmset repeat wakeorpoweron MTWRFSU 02:45:00
```

`services.ciRunner.wakeTime` changes the wake time; the default is 15 minutes
before the 03:00 nightly full schedule.

For scheduled full pipelines (`CI_PIPELINE_SOURCE=schedule` and
`WD_CI_E2E=full`), the runner's `pre_build_script` runs
`nightly-power-guard start` before Colima. `start` and `stop` require a
nonempty numeric `CI_JOB_ID` (at most 20 digits) and fail closed otherwise.
Every start reads `pmset -g batt`, even when another job already holds an
assertion; on battery below `services.ciRunner.batteryMin` (default 30%) or an
unreadable battery percentage it fails the job early. Otherwise it starts a
per-job wrapper around `caffeinate -imsu -t 7200` (two-hour bound), recorded
with PID, process start time and a unique ownership token in
`~/.cache/weekenduo-ci/nightly-power-guard-<CI_JOB_ID>.pid`. Overlapping jobs
therefore have independent assertions. The `post_build_script` runs
`nightly-power-guard stop`, which releases only that job's assertion after
verifying the recorded start time and token; unrelated or stale PIDs are never
terminated, stale records are removed, and repeated stops are idempotent.
Logs: `/Users/weekenduo-ci/Library/Logs/nightly-power-guard.log`.
`nightly-power-guard status` prints the current source and battery percentage
without starting an assertion and does not need `CI_JOB_ID`. Non-scheduled
jobs do not call the guard.

After the job, normal macOS idle sleep decides when to sleep (30 minutes on AC,
10 minutes on battery). The lid must stay open; `caffeinate` does not override
clamshell sleep. For closed-lid operation use the existing `no-sleep on` helper
and turn it off afterwards.

A low-battery abort fails the pipeline before the suite starts. The GitLab
schedule still creates the pipeline, so cancel or retry it manually if the Mac
stays asleep. Inspect the RTC schedule with `pmset -g sched`; remove it with
`sudo pmset repeat cancel`.

## Disable/rollback

Set `services.ciRunner.enable = false` and rebuild. The system daemons (including
the wake daemon) and old user-agent plist are removed/unloaded; the hidden
account and per-user profile remain. The repeating `pmset` wake persists; run
`sudo pmset repeat cancel` if the host no longer needs it. Remove the account only deliberately: delete `users.users.weekenduo-ci`
and `users.knownUsers` entries (or the module import) and rebuild, accepting
home-directory deletion. Do not re-enable the GitLab merge gate.

## Limits

- Restarting the runner (for example after a changed or repaired rendered
  config or a manual kickstart) interrupts an active job; a rebuild whose
  valid rendered config is unchanged does not restart it. GitLab may keep an
  interrupted job marked running until it times out. The runner waits up to
  `shutdown_timeout = 420` seconds for the job's own teardown. Drain both
  runners before maintenance; cancel/retry interrupted jobs afterward.
- The per-job power guard ignores the legacy shared
  `~/.cache/weekenduo-ci/nightly-power-guard.pid`; an assertion started by an
  older build expires with its two-hour `caffeinate -t` bound.
- The Colima lifecycle lock only serializes start/stop operations, not job
  execution. Changing Colima/Lima or invalidating the runtime stamp while a job
  is active lets the next job stop the shared VM underneath it.
- `concurrent = 2` overlaps one E2E stack with host-side unit/build work.
  Automatic smoke runs one shared lane; the VM is 8 vCPU/16 GB for the nightly
  full's two parallel stacks and host-side headroom.
  Smoke sharding was tested and rejected: two shards plus unit/build saturated
  even the 6-vCPU/12-GB VM.
- E2E lanes take host locks under `~/ai/artifacts/wd-e2e/locks/lane-{1,2}.lock`.
  The suite removes a dead owner or a lock without a heartbeat; a live job is
  never preempted. Backend `race-tests` acquires both lane locks before
  Testcontainers, so Docker-heavy work never overlaps E2E.
- Frontend jobs keep root `node_modules` via
  `GIT_CLEAN_FLAGS=-ffdx -e /node_modules`. The leading slash is required;
  without it, `.ci-work/suite/node_modules` is also preserved and the next E2E
  fails its fresh-destination check. Purge the cache once if a lockfile change
  or a corrupted install is suspected.
- Headless account only; nix-darwin cannot manage a GUI login password,
  SecureToken or FileVault.
- Runner creation/token issuance is manual; sops stores the issued tokens.
- First CI Colima VM creation happens during the first job and can take a few
  minutes; the VM stays running afterward. Personal Colima is never shared.
- Add the CI home to Spotlight Search Privacy. Current macOS ignores
  `.metadata_never_index` for subfolders, and `mds_stores` can otherwise
  saturate the host. If load is still high, inspect other host workloads before
  increasing Colima CPU. See
  [ci-runner-setup.md](ci-runner-setup.md#spotlight-exclusion).
- Jobs can still fail before the VM is ready if the host is resource-constrained;
  inspect `colima status` and the runner logs.
- SAST verification, GitLab merge/runner/schedule settings and publication remain
  operator gates.
