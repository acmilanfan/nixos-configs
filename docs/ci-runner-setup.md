# Moving the local CI runner to another Mac

This is the complete operator checklist for moving the laptop GitLab runner to
another Mac, including a dedicated headless CI Mac mini. The runner is a system
LaunchDaemon, so no GUI login is required for CI.

The desktop indicator is separate and currently mac-home-only; a headless CI
mini does not need it.

## 1. Nix host configuration

Add a Darwin host to the flake, or reuse an existing host that imports the CI
module. A minimal host module:

```nix
# darwin/ci-mini.nix
{ ... }:
{
  imports = [
    ./common.nix          # or a minimal equivalent
    ./ci-runner.nix
  ];

  system.primaryUser = "gentooway";
  networking.hostName = "ci-mini";
  services.ciRunner.enable = true;
}
```

```nix
# flake.nix darwinConfigurations
"ci-mini" = mkDarwin {
  system = macSystem;
  darwinModule = ./darwin/ci-mini.nix;
  user = "gentooway";
  homeModule = ./nixos/ci-mini/home.nix;
};
```

`homeModule` is for the normal admin user and can be minimal:

```nix
{ ... }:
{
  home.username = "gentooway";
  home.homeDirectory = "/Users/gentooway";
  home.stateVersion = "26.11";
}
```

The CI account is separate and is created by `darwin/ci-runner.nix`:

```nix
users.knownUsers = [ "weekenduo-ci" ];
users.users.weekenduo-ci = {
  uid = 599;
  gid = 20;
  home = "/Users/weekenduo-ci";
  createHome = true;
  isHidden = true;
  shell = "/bin/bash";
  packages = [ nodejs_22 go git curl docker colima gitlab-runner ];
};
```

It is hidden and headless; no password or GUI login is needed. If UID 599 is
already used on the new machine, override `services.ciRunner.uid`. Removing the
user from `users.knownUsers` allows nix-darwin to delete the account/home.

The flake's `secrets` submodule must be checked out. The normal admin account
used by `system.primaryUser` must already exist and be able to apply a Darwin
rebuild (normally a GUI admin session or Full Disk Access over SSH).

## 2. Add the host age recipient to sops

On the new Mac:

```sh
ssh-to-age -i /etc/ssh/ssh_host_ed25519_key.pub
```

Add the resulting public recipient to `.sops.yaml`, alongside the existing
recipients, in every relevant `creation_rules` entry. For example:

```yaml
keys:
  - &admin_gpg F45F0EE88195A11F983842515B3566CDE26D887A
  - &mac_home_age age1m2j...
  - &ci_mini_age age1NEW...

creation_rules:
  - path_regex: secrets/.*\.ya?ml$
    pgp: *admin_gpg
    age: age1m2j...,age1NEW...
```

Then re-wrap the data key from a machine with the admin GPG key:

```sh
sops updatekeys secrets/secrets.yaml
```

Commit the encrypted secrets change and the parent submodule pointer locally,
and publish the encrypted secrets commit to the private submodule remote before
the new host evaluates the flake. Nix fetches submodules by commit SHA.

On activation Nix derives `/var/lib/sops-nix/age.key` from
`/etc/ssh/ssh_host_ed25519_key`; the host key can decrypt the shared secrets
file. A dedicated age key/separate CI secrets file is the stricter alternative.

## 3. GitLab project runners

Create one project runner in each project:

- `weekenduo/backend`
- `weekenduo/duomobile`

Settings:

- tags: `weekenduo-laptop-ci`, `weekenduo-laptop-full`
  (full E2E jobs require both; the nightly preflight rejects a runner without
  the full tag)
- locked to the project
- run untagged jobs: no
- copy each `glrt-…` authentication token

If moving an existing runner, you may reuse its token instead of creating a new
one. Pause or remove the old runner so two hosts do not compete for the same
registration.

Add both tokens to the encrypted secrets:

```yaml
gitlab_runner:
  backend_token: glrt-…
  frontend_token: glrt-…
```

Run `sops updatekeys secrets/secrets.yaml` again after editing the file.

## 4. Isolated Colima runtime

The CI runner uses a dedicated `weekenduo-ci` Colima VM, never the personal
Docker VM. The runner's `pre_build_script` starts the CI VM on demand and fails
closed if Docker is unavailable.

First start, as the service account:

```sh
sudo -u weekenduo-ci -H /bin/bash -c '
set -euo pipefail
export PATH=/etc/profiles/per-user/weekenduo-ci/bin:/usr/bin:/bin:/usr/sbin:/sbin
colima start --cpu 8 --memory 16 --disk 60 --activate=false
export DOCKER_HOST=unix:///Users/weekenduo-ci/.colima/default/docker.sock
docker info --format "{{.ID}}"
'
```

Record the ID. Create the runtime policy:

```sh
sudo -u weekenduo-ci -H /bin/bash -c '
set -euo pipefail
export PATH=/etc/profiles/per-user/weekenduo-ci/bin:/usr/bin:/bin:/usr/sbin:/sbin
export DOCKER_HOST=unix:///Users/weekenduo-ci/.colima/default/docker.sock
id=$(docker info --format "{{.ID}}")
mkdir -p /Users/weekenduo-ci/.config/weekenduo-ci
umask 077
printf "{\n  \"user\": \"weekenduo-ci\",\n  \"home\": \"/Users/weekenduo-ci\",\n  \"dockerSocket\": \"/Users/weekenduo-ci/.colima/default/docker.sock\",\n  \"dockerId\": \"%s\",\n  \"buildRoot\": \"/Users/weekenduo-ci/ci-builds\",\n  \"artifactRoot\": \"/Users/weekenduo-ci/ai/artifacts\"\n}\n" "$id" > /Users/weekenduo-ci/.config/weekenduo-ci/runtime.json
chmod 600 /Users/weekenduo-ci/.config/weekenduo-ci/runtime.json
'
```

This file is intentionally manual: it pins the verified CI daemon ID. The
runtime guard rejects a different daemon, wrong user, unsafe roots, or public
listeners.

The runner's `pre_build_script` also invokes `ci-colima-ensure`, which stores
the resolved current Colima wrapper path in
`/Users/weekenduo-ci/.cache/weekenduo-ci/colima-runtime`. The stamp records the
last **runner-managed, verified** start, not an arbitrary live process: after a
profile update changes Colima or its bundled Lima host agent, the next job
resolves the profile inside the lifecycle lock, confirms the VM is stopped,
starts it once with that exact wrapper, verifies the Lima hostagent, `colima
status` and Docker readiness, then atomically publishes the stamp. A failed
stop, start, verification or profile change during recovery fails the job and
records no stamp. If the stamped hostagent is running but its status check
fails, the job fails closed rather than assuming `colima start` will replace
it.

The lifecycle lock is a kernel-held `flock` on
`/Users/weekenduo-ci/.cache/weekenduo-ci/colima-autostart.lock` with a bounded
180-second wait. It is released automatically if a job dies and does not block
on an orphaned lock file. It serializes Colima start/stop operations only; it
does **not** wait for active jobs. Before any rebuild that may change
Colima/Lima, and before removing or invalidating the stamp, pause/drain **both**
GitLab project runners (or confirm no job is running on either runner
registration). Otherwise an active job's containers can be stopped by the next
job's recovery. The same drain applies to first deployment and rollback: the
first job with a missing stamp forces a managed start/restart, which takes a few
minutes and interrupts any job already using the VM. An out-of-band
`colima start` with a retained older wrapper is not detected while a matching
stamp exists; after manual lifecycle changes or a rollback, drain both runners
and remove the stamp so the next job performs a verified managed restart.

## 5. Enable and rebuild

The module is enabled by `services.ciRunner.enable = true` on the new host.
Before rebuilding, pause both GitLab runners or wait until both have no active
jobs (the rebuild restarts the runner and a changed Colima/Lima runtime makes
the next job stop and restart the shared VM). For the first deployment, leave
both runners paused until activation completes, then resume them; the first job
performs the fresh Colima start and publishes the stamp. Rebuild:

```sh
sudo darwin-rebuild switch --flake "$HOME/configs/nixos-configs#ci-mini"
```

This creates the hidden account, per-user toolchain profile, root config
daemon, service-user config publisher and runner LaunchDaemon. The sops
template stays at its default `/run/secrets/rendered/gitlab-runner-config`; the
root daemon pipes it to the publisher running as `weekenduo-ci`, which creates
or repairs `.gitlab-runner` and atomically publishes a regular `0600` config
owned by `weekenduo-ci`. Stale symlinks, wrong mode/owner and a symlinked
config directory are repaired even when the bytes match; only a changed or
repaired config restarts the runner. If a runner restart interrupts an active
job, GitLab may keep it marked running until it times out; cancel/retry it
after the maintenance window. A rebuild whose valid rendered config is
unchanged does not restart the runner.

## 6. GitLab settings

### Merge policy

Both projects: **Settings → Merge requests → Pipelines must succeed: OFF**.
Preserve approvals, branch protection and conflict checks. Verify
`only_allow_merge_if_pipeline_succeeds=false`.

### Job-token permissions

Settings → CI/CD → Job token permissions (older GitLab: Token Access):

- `weekenduo/wd-e2e` allows **weekenduo/backend** and **weekenduo/duomobile**.
- `weekenduo/backend` allows **weekenduo/duomobile**.
- `weekenduo/duomobile` allows **weekenduo/backend**.

The pipeline user also needs read access to the private `weekenduo/wd-e2e`
include.

### Schedule

One backend `develop` schedule is sufficient:

- cron `0 3 * * *`
- timezone UTC
- variable `WD_CI_E2E=full`

Do not create a duplicate frontend nightly schedule. Scheduled full jobs use
per-job `nightly-power-guard` assertions keyed by GitLab's numeric
`CI_JOB_ID`; each start checks power and each stop releases only its own
two-hour assertion, so no operator action is needed.

### Publication order

When publishing a suite change:

1. Publish the exact E2E commit.
2. Update both product `include.ref`, `WD_CI_SUITE_SHA` and
   `WD_CI_TEMPLATE_SHA` to that commit.
3. Publish the products.
4. Keep root MR workflow rules in each product root file aligned.

SAST remains fail-closed until an operator verifies the effective analyzers,
pins image digests/platforms and validates the report schema. Do not set
`verified: true` just to make a pipeline green.

## 7. Verify

```sh
sudo launchctl print system/org.nixos.local.weekenduo-ci-runner
sudo launchctl print system/org.nixos.local.weekenduo-ci-config
sudo -u weekenduo-ci /bin/ls -l /Users/weekenduo-ci/.gitlab-runner/config.toml
sudo -u weekenduo-ci /usr/bin/grep -c '^  token = "glrt-' \
  /Users/weekenduo-ci/.gitlab-runner/config.toml
sudo -u weekenduo-ci -H /etc/profiles/per-user/weekenduo-ci/bin/docker info \
  --format '{{.ID}}'
```

Expected:

- runner running; config daemon loaded with a successful last exit (it runs once per trigger);
- config is a regular `weekenduo-ci` `-rw-------` file (not a `/run/secrets`
  symlink; the service-user publisher repairs stale links and incorrect
  metadata even when the content matches);
- two tokens;
- Docker ID matches `runtime.json`;
- GitLab shows both runners online;
- a real smoke job succeeds and publishes a status record.

The first job is slower because it starts Colima and installs dependencies.
The VM stays running between jobs.

## 8. Optional desktop indicator

`services.localCiStatus` is separate and currently enabled only on mac-home.
A headless CI mini should not import it. If a GUI Mac also runs jobs, configure
the indicator on that desktop and keep the CI account in the accepted producer
UIDs.

## 9. Sizing and tuning

Measured on the current 14-vCPU/48-GB Mac, CI VM at 8 vCPU/16 GB:

- 8/16 serialized (both products lane 1): both pipelines finished in 28:25
  (E2E 655s/1465s, unit 613s).
- 8/16 separate lanes (backend lane 2, frontend lane 1): both pipelines finished
  in 21:34 and 21:40 on two runs, both E2E green (790-840s each), unit 418-449s,
  swap 0. That is about 24% below the 8/16 serialized baseline. This option is
  measured but not enabled; automatic smoke uses one shared lane.
- 6/12: serialized 29:04; separate lanes 29:06 with load-induced Cypress flakes
  in both E2E jobs. Lane 2 is not safe at 6/12.
- CI VM RSS was about 1.5 GB at 6/12 and CPU was low outside Docker-heavy work.
- The bottleneck was host load: Vitest used about 128% of one core, while many
  Spotlight `mdworker` processes indexed `ci-builds` and `node_modules`.
- `.metadata_never_index` is **not** enough on current macOS; Spotlight ignores
  it for subfolders. Exclude the CI home from Spotlight (see below).

Recommendations:

- **Do not increase Colima CPU/RAM just because product jobs feel slow.** Product
  builds run on the host; Colima CPU only helps Docker/Supabase work. The 8/16
  size is kept for the nightly full's parallel lanes and host-side headroom.
- Route A used `concurrent = 2`; the measured frontend MR wall was 10:56
  (E2E 10:56, unit 7:25, web-build 1:45, secret 0:29). The former serial wall
  was ~20:45. The final route keeps one E2E job per product and `concurrent = 2`.
- Keep 8 vCPU/16 GB. Automatic smoke runs one shared lane: 28:25 at 8/16 versus
  29:04 at 6/12. The nightly full starts both lanes in parallel and needs the
  capacity; the lane-2 smoke option (22:55) is not enabled.
- Dedicated CI Mac mini sizing:
  - 24 GB RAM: 8 vCPU/16 GB VM, 100 GB disk (minimum for the parallel full).
  - 32-48 GB RAM: 8-10 vCPU/24 GB VM, 150 GB disk.
  - 16 GB RAM: one lane only; no parallel full.
  - Leave at least 8 GB RAM and 2-4 host CPUs for macOS and the runner.
- `concurrent = 2` is intentional. One slot runs the E2E stack while the other
  carries host-side unit/build work or the queued project; it is not a licence to
  raise Colima or run unlimited Docker jobs. Per-lane host locks serialize
  same-lane E2E work, and backend `race-tests` takes both lane locks.
- For a dedicated mini, keep it awake (energy settings/`pmset`), logged in is
  not required, and monitor disk space; Docker images and source artifacts grow.
- Drain **both** runner registrations before rebuilding or restarting the
  runner, and before changing Colima/Lima or invalidating the runtime stamp. A
  rebuild waits up to `shutdown_timeout = 420` seconds for active jobs to
  finish; do not rely on that grace period alone. If a job is interrupted,
  cancel/retry it after maintenance.
- `ci-colima-ensure` serializes Colima lifecycle operations with a kernel-held
  `flock` on `/Users/weekenduo-ci/.cache/weekenduo-ci/colima-autostart.lock`
  (bounded to 180 seconds). A dead job cannot leave a blocking lock; a live
  holder is never preempted. Do not delete the lock file while a job holds it.
  The lock does not wait for ordinary jobs, so drain both runners before any
  profile change that changes the stamp or bundled Lima host agent.
- The runtime stamp
  `/Users/weekenduo-ci/.cache/weekenduo-ci/colima-runtime` certifies only the
  last verified runner-managed start. It is removed before recovery and
  republished atomically only after confirmed stop/start, `colima status` and
  `docker info` succeed. If recovery fails, the job fails with no stamp. After
  a manual `colima start` with an older wrapper, an out-of-band shutdown, or a
  rollback, drain both runners and remove the stamp so the next job restarts
  the VM under the current profile.
- E2E lane locks are under `~/ai/artifacts/wd-e2e/locks/lane-{1,2}.lock`. Remove
  one only when no E2E or `race-tests` job is active. A dead owner or a lock
  with no heartbeat is reclaimed automatically.
- Root `node_modules` is preserved with `GIT_CLEAN_FLAGS=-ffdx -e /node_modules`.
  If a lockfile change leaves a bad cache, stop the runner, remove
  `/Users/weekenduo-ci/ci-builds/*/0/weekenduo/duomobile/node_modules`, and let
  the next job reinstall. Do not unanchor the exclude.
- `web-build` remains a normal product check; E2E builds its own preview.
  Smoke stays one E2E job per product on one shared lane; the nightly full
  carries two Supabase stacks at once, which is why the VM is 8 vCPU/16 GB.

### Spotlight exclusion

`.metadata_never_index` is ignored for subfolders on current macOS. Without an
explicit exclusion, `mds_stores` indexes `ci-builds`, `ci-cache` and Yarn caches
and can consume multiple cores for hours. Add the CI home to the privacy list:

1. Open **System Settings → Spotlight → Search Privacy**.
2. Add `/Users/weekenduo-ci` (use Cmd+Shift+G to enter the path).
3. Verify the exclusion:

   ```sh
   sudo mdutil -P / | grep -A10 Exclusions
   ```

The Nix module still writes `.metadata_never_index` as a best-effort marker for
older macOS, but the privacy list is the reliable fix on macOS 14 and later. For
a dedicated CI mini, a separate APFS volume for the CI home/builds with
`sudo mdutil -i off /Volumes/CI` is stricter.

## 10. Rollback

Pause both runners in GitLab and disable the schedule. Set
`services.ciRunner.enable = false` and rebuild. The system daemons are removed;
the hidden account and per-user profile remain. Remove `users.knownUsers` only
deliberately, as it can delete the account/home. Do not re-enable the merge
gate unless explicitly requested.

Runtime-specific rollback:

- Testcontainers timeout under `race-tests`: keep the all-lanes lock; reduce
  backend test parallelism before raising the CI VM.
- `node_modules` corruption: stop the runner, purge the frontend build
  directory's `node_modules`, and rerun. Do not remove the `/node_modules`
  anchor from `GIT_CLEAN_FLAGS`.
- Lane lock stuck: verify no E2E/`race-tests` job is active, then remove
  `~/ai/artifacts/wd-e2e/locks/lane-*.lock`. Never remove a lock held by a live
  job.
