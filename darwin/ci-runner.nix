{ config, lib, pkgs, unstable, ... }:

let
  cfg = config.services.ciRunner;
  ciUser = "weekenduo-ci";
  ciHome = "/Users/${ciUser}";
  profileBin = "/etc/profiles/per-user/${ciUser}/bin";
  backendToken = config.sops.placeholder."gitlab_runner/backend_token";
  frontendToken = config.sops.placeholder."gitlab_runner/frontend_token";
  nightlyPowerGuard = pkgs.writeShellScriptBin "nightly-power-guard" (
    builtins.replaceStrings
      [ "@CI_HOME@" "@BATTERY_MIN@" ]
      [ ciHome (toString cfg.batteryMin) ]
      (builtins.readFile ./nightly-power-guard.sh)
  );
  configPublisher = pkgs.writeShellScript "ci-runner-config-publisher"
    (builtins.readFile ./ci-runner-config-publisher.sh);
  powerGuardStart = "if [ \"$CI_PIPELINE_SOURCE\" = \"schedule\" ] && [ \"$WD_CI_E2E\" = \"full\" ]; then ${nightlyPowerGuard}/bin/nightly-power-guard start || exit 1; fi; ";
  stopAssertion = "${nightlyPowerGuard}/bin/nightly-power-guard stop";
  powerGuardStop = "if [ \"$CI_PIPELINE_SOURCE\" = \"schedule\" ] && [ \"$WD_CI_E2E\" = \"full\" ]; then ${stopAssertion} || ${stopAssertion} || echo \"WARNING: could not stop the bounded power assertion for job $CI_JOB_ID\" >&2; fi";
  # Resolve the current Colima wrapper inside a kernel-held lock, restart the
  # dedicated VM when its runtime differs from the verified stamp, and publish
  # a new stamp only after confirmed stop/start, status and Docker readiness.
  # The lock serializes lifecycle operations only; drain both runners before
  # changing Colima/Lima or invalidating the stamp (docs/ci-runner-setup.md).
  colimaEnsure = pkgs.writeScriptBin "ci-colima-ensure" (builtins.readFile ./ci-colima-ensure.sh);
  runnerConfig = ''
    concurrent = 2
    check_interval = 3
    shutdown_timeout = 420

    [[runners]]
      name = "weekenduo-laptop-backend"
      url = "https://gitlab.com"
      token = "${backendToken}"
      executor = "shell"
      shell = "bash"
      builds_dir = "${ciHome}/ci-builds"
      cache_dir = "${ciHome}/ci-cache"
      environment = [
        "PATH=${profileBin}:/usr/bin:/bin:/usr/sbin:/sbin",
        "DOCKER_HOST=unix://${ciHome}/.colima/default/docker.sock",
        "TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE=/var/run/docker.sock",
        "WD_CI_STATUS_ENABLE=1"
      ]
      pre_build_script = """${powerGuardStart}${profileBin}/ci-colima-ensure"""
      post_build_script = '${powerGuardStop}'
      [runners.custom_build_dir]
        enabled = false

    [[runners]]
      name = "weekenduo-laptop-frontend"
      url = "https://gitlab.com"
      token = "${frontendToken}"
      executor = "shell"
      shell = "bash"
      builds_dir = "${ciHome}/ci-builds"
      cache_dir = "${ciHome}/ci-cache"
      environment = [
        "PATH=${profileBin}:/usr/bin:/bin:/usr/sbin:/sbin",
        "DOCKER_HOST=unix://${ciHome}/.colima/default/docker.sock",
        "TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE=/var/run/docker.sock",
        "WD_CI_STATUS_ENABLE=1"
      ]
      pre_build_script = """${powerGuardStart}${profileBin}/ci-colima-ensure"""
      post_build_script = '${powerGuardStop}'
      [runners.custom_build_dir]
        enabled = false
  '';
in
{
  imports = [ ./system-sops.nix ];

  options.services.ciRunner = {
    enable = lib.mkEnableOption "the Nix-managed weekenduo-ci GitLab runner daemon";
    uid = lib.mkOption {
      type = lib.types.int;
      default = 599;
      description = "UID for the hidden headless weekenduo-ci service account.";
    };
    batteryMin = lib.mkOption {
      type = lib.types.ints.between 0 100;
      default = 30;
      description = "Minimum battery percentage for a scheduled full run when not on AC.";
    };
    wakeTime = lib.mkOption {
      type = lib.types.strMatching "([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9]";
      default = "02:45:00";
      description = "Local time for the recurring pmset wake before the nightly full run.";
    };
  };

  config = lib.mkMerge [
    # The account is Nix-managed even while the runner is disabled. Do not add
    # it to users.knownUsers unless you accept that removing it later deletes
    # the account and home directory.
    {
      assertions = [
        {
          assertion = config.system.primaryUser != ciUser;
          message = "services.ciRunner must not use the primary desktop user.";
        }
        {
          assertion = cfg.uid >= 501;
          message = "services.ciRunner.uid must be a non-system UID (>= 501).";
        }
      ];
      users.knownUsers = [ ciUser ];
      users.users.${ciUser} = {
        uid = cfg.uid;
        gid = 20;
        home = ciHome;
        createHome = true;
        isHidden = true;
        description = "Weekenduo local CI runner";
        shell = "/bin/bash";
        packages = with unstable; [
          nodejs_22
          go
          git
          curl
          docker
          colima
        ] ++ [ pkgs.gitlab-runner nightlyPowerGuard colimaEnsure ];
      };
    }

    (lib.mkIf cfg.enable {
      launchd.daemons."local.weekenduo-ci-runner" = {
        environment = {
          HOME = ciHome;
          PATH = "${profileBin}:/usr/bin:/bin:/usr/sbin:/sbin";
        };
        script = ''
          exec ${pkgs.gitlab-runner}/bin/gitlab-runner run --config ${ciHome}/.gitlab-runner/config.toml
        '';
        serviceConfig = {
          UserName = ciUser;
          GroupName = "staff";
          WorkingDirectory = ciHome;
          RunAtLoad = true;
          KeepAlive = true;
          ProcessType = "Standard";
          ThrottleInterval = 10;
          StandardOutPath = "${ciHome}/Library/Logs/gitlab-runner.log";
          StandardErrorPath = "${ciHome}/Library/Logs/gitlab-runner.error.log";
        };
      };

      # Re-apply the RTC wake at boot. pmset persists the repeating event, but
      # a fresh or repaired host needs the schedule installed once.
      launchd.daemons."local.weekenduo-ci-wake" = {
        script = ''
          exec /usr/bin/pmset repeat wakeorpoweron MTWRFSU ${cfg.wakeTime}
        '';
        serviceConfig = {
          RunAtLoad = true;
          KeepAlive = false;
          ProcessType = "Background";
          StandardOutPath = "/var/log/org.nixos.local.weekenduo-ci-wake.log";
          StandardErrorPath = "/var/log/org.nixos.local.weekenduo-ci-wake.error.log";
        };
      };

      # The sops template stays at its default root-only rendered path. This
      # root daemon pipes its content to the publisher running as the service
      # user, so no root write follows a path the service user can replace.
      launchd.daemons."local.weekenduo-ci-config" = {
        script = ''
          secret=/run/secrets/rendered/gitlab-runner-config
          pending=/var/run/weekenduo-ci-config.pending
          helper=${configPublisher}

          i=0
          while [ ! -s "$secret" ] && [ "$i" -lt 150 ]; do
            /bin/sleep 2
            i=$((i + 1))
          done
          if [ ! -s "$secret" ]; then
            exit 0
          fi

          had_pending=0
          if [ -e "$pending" ]; then
            had_pending=1
          fi
          /usr/bin/touch "$pending" || exit 1

          rc=0
          /usr/bin/sudo -u ${ciUser} -H "$helper" ${ciHome}/.gitlab-runner/config.toml < "$secret" || rc=$?
          if [ "$rc" -ne 0 ] && [ "$rc" -ne 10 ]; then
            # Only an explicit pre-rename rejection can cancel a new
            # marker. A signal or sudo failure may follow a successful mv.
            if [ "$rc" -eq 12 ] && [ "$had_pending" -eq 0 ]; then
              /bin/rm -f "$pending" || exit 1
            else
              echo "Runner config publisher failed ($rc); restart pending" >&2
            fi
            exit "$rc"
          fi

          if [ "$rc" -eq 10 ] || [ "$had_pending" -eq 1 ]; then
            if /bin/launchctl kickstart -k system/org.nixos.local.weekenduo-ci-runner; then
              /bin/rm -f "$pending" || exit 1
            else
              echo "Runner restart failed; retry the config daemon after resolving the error" >&2
              exit 1
            fi
          else
            /bin/rm -f "$pending" || exit 1
          fi
        '';
        serviceConfig = {
          RunAtLoad = true;
          KeepAlive = false;
          ProcessType = "Background";
          WatchPaths = [ "/run/secrets.d" ];
        };
      };

      sops.secrets = {
        "gitlab_runner/backend_token" = {
          owner = ciUser;
          mode = "0400";
        };
        "gitlab_runner/frontend_token" = {
          owner = ciUser;
          mode = "0400";
        };
      };

      sops.templates."gitlab-runner-config" = {
        content = runnerConfig;
      };

      # The user exists from the users activation script; sops installs later
      # in postActivation, so create the owned directories before it runs.
      # .gitlab-runner is created and repaired by the service-user publisher.
      system.activationScripts.postActivation.text = lib.mkBefore ''
        /usr/bin/install -d -m 0700 -o ${ciUser} -g staff \
          ${ciHome}/ci-builds ${ciHome}/ci-cache \
          ${ciHome}/ai ${ciHome}/ai/artifacts ${ciHome}/Library/Logs
        /usr/sbin/chown -R ${ciUser}:staff ${ciHome}/ai

        # Best-effort marker for older macOS. Current macOS ignores it for
        # subfolders, so also add the CI home to Spotlight Search Privacy; see
        # docs/ci-runner-setup.md. Without that, mds_stores can saturate the host.
        for p in ${ciHome} ${ciHome}/ci-builds ${ciHome}/ci-cache \
                 ${ciHome}/ai ${ciHome}/Library; do
          /usr/bin/touch "$p/.metadata_never_index"
          /usr/sbin/chown ${ciUser}:staff "$p/.metadata_never_index"
        done
      '';
    })

    # A disabled rebuild removes the old LaunchAgent from the earlier design and
    # the system daemon if a previous generation installed it. The account stays.
    (lib.mkIf (!cfg.enable) {
      system.activationScripts.postActivation.text = lib.mkBefore ''
        /bin/launchctl bootout system/org.nixos.local.weekenduo-ci-runner 2>/dev/null || true
        /bin/launchctl bootout system/org.nixos.local.weekenduo-ci-config 2>/dev/null || true
        /bin/launchctl bootout system/org.nixos.local.weekenduo-ci-wake 2>/dev/null || true
        /bin/rm -f /Library/LaunchDaemons/org.nixos.local.weekenduo-ci-runner.plist
        /bin/rm -f /Library/LaunchDaemons/org.nixos.local.weekenduo-ci-config.plist
        /bin/rm -f /Library/LaunchDaemons/org.nixos.local.weekenduo-ci-wake.plist
        # The repeating pmset wake persists; remove it with `pmset repeat cancel`
        # if this host no longer runs nightly jobs.
        if uid=$(/usr/bin/id -u ${ciUser} 2>/dev/null); then
          /bin/launchctl bootout "gui/$uid/org.nixos.local.weekenduo-ci-runner" 2>/dev/null || true
          /bin/rm -f "${ciHome}/Library/LaunchAgents/org.nixos.local.weekenduo-ci-runner.plist"
        fi
      '';
    })
  ];
}
