"""Evaluate the mac-home-only XREAL wake controller and Screen Sharing setup."""
from pathlib import Path
import json
import re
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[2]


def evaluate(host, expression, extend=""):
    flake = str(ROOT)
    source = (
        f'let f = builtins.getFlake "{flake}"; lib = f.inputs.nixpkgs.lib; '
        f"h = f.darwinConfigurations.{host}{extend}; "
        f"in let config = h.config; in {expression}"
    )
    result = subprocess.run(
        ["nix", "eval", "--json", "--no-write-lock-file", "--impure", "--expr", source],
        cwd=ROOT,
        capture_output=True,
        text=True,
        timeout=180,
    )
    if result.returncode:
        raise AssertionError(result.stderr[-5000:])
    return json.loads(result.stdout)


def ci_disabled(expression):
    return evaluate(
        "mac-home",
        expression,
        ".extendModules { modules = [ { services.ciRunner.enable = lib.mkForce false; } ]; }",
    )


class XrealWake(unittest.TestCase):
    def test_probe_placeholders_are_replaced(self):
        script = (ROOT / "darwin" / "scripts" / "xreal-wake-probe.sh").read_text()
        module = (ROOT / "darwin" / "xreal-wake.nix").read_text()
        placeholders = set(re.findall(r"@[A-Z0-9_]+@", script))
        self.assertIn("@XREAL_UID@", placeholders)
        for placeholder in sorted(placeholders):
            self.assertIn(f'"{placeholder}"', module)
        context = evaluate(
            "mac-home",
            "builtins.getContext config.launchd.daemons.xreal-wake.command",
        )
        drvs = [path for path in context if path.endswith(".drv")]
        self.assertEqual(len(drvs), 1, context)
        build = subprocess.run(
            ["nix-store", "--realise", drvs[0]],
            cwd=ROOT,
            capture_output=True,
            text=True,
            timeout=300,
        )
        if build.returncode:
            raise AssertionError(build.stderr[-5000:])
        rendered = Path(
            build.stdout.strip().splitlines()[-1], "bin", "xreal-wake-probe"
        ).read_text()
        self.assertIn("SS_UID=${XREAL_WAKE_SS_UID:-598}", rendered)
        self.assertNotIn("PRIMARY_USER", rendered)
        self.assertNotIn("PRIMARY_USER", module)
        self.assertNotIn("CONSOLE_HELPER", rendered)
        self.assertNotIn("XREAL_WAKE_CONSOLE_HELPER", rendered)
        self.assertNotIn("xreal-console-restore", rendered)
        self.assertNotIn("xreal-console-restore", module)
        self.assertNotIn("restore-console.c", module)
        self.assertEqual(re.findall(r"@[A-Z0-9_]+@", rendered), [])

    def test_mac_work_is_isolated(self):
        value = evaluate(
            "mac-work",
            """{
              hasUser = config.users.users ? xrealwake;
              known = builtins.elem "xrealwake" config.users.knownUsers;
              hasDaemon = config.launchd.daemons ? xreal-wake;
              hasSops = config ? sops;
              failed = map (a: a.message) (builtins.filter (a: !a.assertion) config.assertions);
            }""",
        )
        self.assertFalse(value["hasUser"])
        self.assertFalse(value["known"])
        self.assertFalse(value["hasDaemon"])
        self.assertFalse(value["hasSops"])
        self.assertEqual(value["failed"], [])

    def test_mac_home_account_daemon_and_activation(self):
        value = evaluate(
            "mac-home",
            """let
              user = config.users.users.xrealwake;
              daemon = config.launchd.daemons.xreal-wake;
              secret = config.sops.secrets."xrealwake/password";
              post = config.system.activationScripts.postActivation.text;
              pre = config.system.activationScripts.preActivation.text;
            in {
              user = {
                inherit (user) uid gid createHome isHidden description;
                home = toString user.home;
                shell = toString user.shell;
              };
              known = builtins.elem "xrealwake" config.users.knownUsers;
              daemon = {
                command = toString daemon.command;
                config = {
                  inherit (daemon.serviceConfig) Label RunAtLoad KeepAlive
                    ProcessType ExitTimeOut Umask StandardOutPath StandardErrorPath;
                };
              };
              secret = { inherit (secret) path mode; };
              post = post;
              pre = pre;
              failed = map (a: a.message) (builtins.filter (a: !a.assertion) config.assertions);
            }""",
        )
        user = value["user"]
        self.assertEqual(user["uid"], 598)
        self.assertEqual(user["gid"], 20)
        self.assertEqual(user["home"], "/Users/xrealwake")
        self.assertTrue(user["createHome"])
        self.assertTrue(user["isHidden"])
        self.assertEqual(user["description"], "XREAL Screen Sharing Wake")
        self.assertEqual(user["shell"], "/bin/bash")
        self.assertTrue(value["known"])
        self.assertEqual(value["failed"], [])

        daemon = value["daemon"]
        self.assertIn("xreal-wake-probe", daemon["command"])
        config = daemon["config"]
        self.assertEqual(config["Label"], "local.xreal-wake")
        self.assertTrue(config["RunAtLoad"])
        self.assertTrue(config["KeepAlive"])
        self.assertEqual(config["ProcessType"], "Background")
        self.assertEqual(config["ExitTimeOut"], 60)
        self.assertEqual(config["Umask"], 63)
        self.assertEqual(config["StandardOutPath"], "/var/log/xreal-wake.err.log")
        self.assertEqual(config["StandardErrorPath"], "/var/log/xreal-wake.err.log")

        secret = value["secret"]
        self.assertEqual(secret["path"], "/run/secrets/xrealwake/password")
        self.assertEqual(secret["mode"], "0400")

        # Screen Sharing enablement and ACL are mac-home activation only, and
        # the password is applied only after sops-install-secrets has run.
        post = value["post"]
        self.assertIn("com.apple.access_screensharing", post)
        self.assertIn("dseditgroup -o create", post)
        self.assertIn("dseditgroup -o edit -a", post)
        self.assertIn("for member in xrealwake gentooway; do", post)
        self.assertIn("/bin/launchctl enable system/com.apple.screensharing", post)
        self.assertIn("/System/Library/LaunchDaemons/com.apple.screensharing.plist", post)
        self.assertIn("/run/secrets/xrealwake/password", post)
        self.assertIn("set_password.py", post)
        self.assertIn("/Users/xrealwake", post)
        self.assertNotIn("dscl . -passwd", post)
        self.assertIn("UID 598 must belong only to xrealwake", post)
        self.assertIn("must not be an administrator", post)
        self.assertLess(
            post.index("ssh-to-age -private-key"),
            post.index("sops-install-secrets"),
        )
        self.assertLess(
            post.index("sops-install-secrets"),
            post.index("set_password.py"),
        )
        self.assertLess(
            post.index("set_password.py"),
            post.index("com.apple.access_screensharing"),
        )
        self.assertLess(
            post.index("set_password.py"),
            post.index("/bin/launchctl enable system/com.apple.screensharing"),
        )
        self.assertIn("chmod 600 \"$log_file\"", post)
        # The throwaway probe is stopped and removed before the new daemon is
        # loaded (preActivation runs before nix-darwin's launchd activation).
        pre = value["pre"]
        self.assertIn("local.xreal-wake-probe", pre)
        self.assertIn("/usr/local/libexec/xreal-wake-probe", pre)
        self.assertIn("/usr/local/libexec/karabiner-tickle", pre)
        self.assertIn("/var/db/xreal-wake-probe/password", pre)
        self.assertIn("launchctl bootout", pre)

    def test_xreal_wake_still_works_when_ci_runner_is_disabled(self):
        value = ci_disabled(
            """{
              user = config.users.users ? xrealwake;
              known = builtins.elem "xrealwake" config.users.knownUsers;
              daemon = config.launchd.daemons ? xreal-wake;
              secrets = builtins.attrNames config.sops.secrets;
              ageKey = config.sops.age.keyFile;
              agePaths = config.sops.age.sshKeyPaths;
              ageSshKey = config.sops.age.sshKeyFile;
              gpgHostKeys = config.sops.gnupg.sshKeyPaths;
              post = config.system.activationScripts.postActivation.text;
              failed = map (a: a.message) (builtins.filter (a: !a.assertion) config.assertions);
            }"""
        )
        self.assertTrue(value["user"])
        self.assertTrue(value["known"])
        self.assertTrue(value["daemon"])
        self.assertIn("xrealwake/password", value["secrets"])
        self.assertEqual(value["ageKey"], "/var/lib/sops-nix/age.key")
        self.assertIsNone(value["ageSshKey"])
        self.assertEqual(value["agePaths"], [])
        self.assertEqual(value["gpgHostKeys"], [])
        self.assertEqual(value["failed"], [])
        self.assertIn("ssh-to-age -private-key", value["post"])
        self.assertIn("sops-install-secrets", value["post"])
        self.assertIn("set_password.py", value["post"])
        self.assertNotIn("dscl . -passwd", value["post"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
