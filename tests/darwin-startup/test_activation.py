"""Fixture tests for Darwin activation helpers and generated startup scripts.

Everything executes against disposable directories with stubbed commands; no
real activation, service, hardware or user settings are touched.
"""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
BASH = shutil.which("bash") or "/bin/bash"
NIX_CONFIG = None


def evaluate_hosts():
    flake = str(ROOT)
    source = f'''let
      f = builtins.getFlake "{flake}";
      info = name:
        let
          c = f.darwinConfigurations.${{name}}.config;
          startup = builtins.head (builtins.filter
            (x: (x.name or "") == "darwin-startup") c.environment.systemPackages);
          hmUser = builtins.head (builtins.attrNames c.home-manager.users);
        in {{
          post = c.system.activationScripts.postActivation.text;
          startup = startup.text;
          hammerspoon =
            c.home-manager.users.${{hmUser}}.home.activation.reloadHammerspoon.data;
          hmUser = hmUser;
        }};
    in {{ mac-home = info "mac-home"; mac-work = info "mac-work"; }}'''
    result = subprocess.run(
        ["nix", "eval", "--json", "--no-write-lock-file", "--impure",
         "--expr", source],
        cwd=ROOT, capture_output=True, text=True, timeout=110,
    )
    if result.returncode:
        raise AssertionError(result.stderr[-5000:])
    return json.loads(result.stdout)


def config():
    global NIX_CONFIG
    if NIX_CONFIG is None:
        NIX_CONFIG = evaluate_hosts()
    return NIX_CONFIG


def write_shim(path, body):
    path.write_text(body)
    path.chmod(0o755)
    return path


def make_shasum(shim):
    return write_shim(
        shim / "shasum",
        f"#!{sys.executable}\n"
        "import hashlib, os, sys\n"
        "if os.environ.get('FAIL_SHASUM') == '1':\n"
        "    sys.exit(1)\n"
        "args = sys.argv[1:]\n"
        "if args[:2] == ['-a', '256']:\n"
        "    args = args[2:]\n"
        "if args:\n"
        "    for name in args:\n"
        "        with open(name, 'rb') as stream:\n"
        "            data = stream.read()\n"
        "        print(hashlib.sha256(data).hexdigest() + '  ' + name)\n"
        "else:\n"
        "    data = sys.stdin.buffer.read()\n"
        "    print(hashlib.sha256(data).hexdigest() + '  -')\n",
    )


class ActivationRecoveryTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.hosts = config()

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory(
            prefix="darwin-activation-test-"
        )
        self.work = Path(self._tmp.name)
        self.addCleanup(self._tmp.cleanup)
        self.shim = self.work / "shim"
        self.shim.mkdir()

    def omLX_script(self, host="mac-home"):
        post = self.hosts[host]["post"]
        match = re.search(
            r'asUser \S+/bin/python3 - "/Users/([^/"]+)/\.omlx/settings\.json"'
            r" <<'PY'[^\n]*\n(.*?)\nPY\n",
            post, re.S,
        )
        self.assertIsNotNone(match, "generated oMLX activation block missing")
        return match.group(1), match.group(2)

    def run_omlx(self, script, path):
        return subprocess.run(
            [sys.executable, "-", str(path)],
            input=script, text=True, capture_output=True, timeout=20,
        )

    def test_omlx_activation_context_and_valid_update(self):
        for host in ("mac-home", "mac-work"):
            user, script = self.omLX_script(host)
            post = self.hosts[host]["post"]
            self.assertIn(f'/Users/{user}/.omlx/settings.json', post)
            self.assertIn("refusing to modify", script)
            self.assertNotIn("except Exception:\n        pass", post)

        user, script = self.omLX_script()
        home = self.work / "home"
        path = home / ".omlx" / "settings.json"
        path.parent.mkdir(parents=True)
        path.write_text(json.dumps({
            "model": "keep-me",
            "scheduler": {"other": True, "prefill_priority": "quality"},
        }, indent=2) + "\n")
        path.chmod(0o640)
        before_inode = path.stat().st_ino
        result = self.run_omlx(script, path)
        self.assertEqual(result.returncode, 0, result.stderr)
        updated = json.loads(path.read_text())
        self.assertEqual(updated["model"], "keep-me")
        self.assertTrue(updated["scheduler"]["other"])
        self.assertEqual(updated["scheduler"]["prefill_priority"], "speed")
        self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o640)
        self.assertEqual(path.stat().st_uid, os.getuid())
        self.assertNotEqual(path.stat().st_ino, before_inode)
        self.assertEqual(
            list(path.parent.glob(".settings.json.*")), [],
            "atomic update left temporary files behind",
        )

    def test_omlx_missing_and_malformed_paths(self):
        _, script = self.omLX_script()

        # Missing file is created with valid settings in a new directory.
        missing = self.work / "missing-home" / ".omlx" / "settings.json"
        result = self.run_omlx(script, missing)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            json.loads(missing.read_text()),
            {"scheduler": {"prefill_priority": "speed"}},
        )
        self.assertEqual(stat.S_IMODE(missing.stat().st_mode), 0o600)
        self.assertEqual(list(missing.parent.glob(".settings.json.*")), [])

        # Malformed, unreadable or non-object JSON is preserved untouched.
        malformed_cases = {
            "truncated.json": '{"scheduler": {"prefill_priority": "speed"',
            "list.json": "[]\n",
            "bad-scheduler.json": '{"scheduler": []}\n',
        }
        for name, content in malformed_cases.items():
            path = self.work / name
            path.write_text(content)
            before = path.read_bytes()
            inode = path.stat().st_ino
            result = self.run_omlx(script, path)
            self.assertNotEqual(result.returncode, 0, name)
            self.assertIn("refusing to modify", result.stderr, name)
            self.assertEqual(path.read_bytes(), before, name)
            self.assertEqual(path.stat().st_ino, inode, name)
            self.assertEqual(list(self.work.glob(".settings.json.*")), [], name)

        # A dangling symlink and a directory are broken paths, not writable
        # settings files, and must not be replaced or followed.
        target = self.work / "dangling-target"
        link = self.work / "dangling.json"
        link.symlink_to(target)
        result = self.run_omlx(script, link)
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue(link.is_symlink())
        self.assertFalse(target.exists())

        directory = self.work / "settings-dir"
        directory.mkdir()
        result = self.run_omlx(script, directory)
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue(directory.is_dir())

    def test_omlx_symlink_to_valid_file_is_refused(self):
        _, script = self.omLX_script()
        target = self.work / "real-settings.json"
        original = '{"model": "target", "scheduler": {"prefill_priority": "quality"}}\n'
        target.write_text(original)
        target_inode = target.stat().st_ino
        link = self.work / "settings.json"
        link.symlink_to(target)
        result = self.run_omlx(script, link)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("refusing to modify", result.stderr)
        self.assertTrue(link.is_symlink())
        self.assertEqual(os.readlink(link), str(target))
        self.assertEqual(target.read_text(), original)
        self.assertEqual(target.stat().st_ino, target_inode)
        self.assertEqual(list(self.work.glob(".settings.json.*")), [])

    def test_omlx_readonly_directory_preserves_valid_settings(self):
        if os.geteuid() == 0:
            self.skipTest("permission failure needs a non-root user")
        _, script = self.omLX_script()
        parent = self.work / "readonly"
        parent.mkdir()
        path = parent / "settings.json"
        original = '{"model": "unchanged"}\n'
        path.write_text(original)
        parent.chmod(0o500)
        self.addCleanup(parent.chmod, 0o700)
        result = self.run_omlx(script, path)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("could not update", result.stderr)
        self.assertEqual(path.read_text(), original)
        self.assertEqual(list(parent.glob(".settings.json.*")), [])

    def kanata_snippet(self, host="mac-home"):
        post = self.hosts[host]["post"]
        start_marker = (
            'echo "Ensuring kanata stable binary path for Input Monitoring '
            'permissions..."'
        )
        end_marker = (
            "# Power management (balanced: powernap off, wake-on-LAN off, "
            "TCPKeepAlive off)."
        )
        start = post.index(start_marker)
        end = post.index(end_marker, start)
        snippet = post[start:end]
        pkg = re.search(r'ln -sfn "([^"]+)" "\$KANATA_GC_ROOT"', snippet)
        ctl = re.search(r"(/nix/store/[^\s]+)/bin/kanata-ctl", snippet)
        self.assertIsNotNone(pkg, "kanata package path missing")
        self.assertIsNotNone(ctl, "kanata-ctl path missing")
        return snippet, pkg.group(1), ctl.group(1)

    def prepare_kanata_fixture(self):
        home = self.work / "home"
        config_dir = home / ".config" / "kanata"
        config_dir.mkdir(parents=True)
        (config_dir / "kanata-homerow.kbd").write_text("homerow-v1\n")
        (config_dir / "shared").mkdir()
        (config_dir / "shared" / "extra.kbd").write_text("shared-v1\n")
        (config_dir / "active_config.kbd").symlink_to("kanata-homerow.kbd")
        (self.work / "var" / "db").mkdir(parents=True)
        pkg = self.work / "store" / "kanata-pkg"
        (pkg / "bin").mkdir(parents=True)
        write_shim(pkg / "bin" / "kanata", "#!/bin/sh\necho 'kanata 1.0.0'\n")
        write_shim(self.shim / "codesign", "#!/bin/sh\nexit 0\n")
        make_shasum(self.shim)
        log = self.work / "kanata-calls.log"
        log.write_text("")
        ctl = write_shim(
            self.shim / "kanata-ctl",
            "#!/usr/bin/env bash\n"
            'printf "kanata-ctl %s\\n" "$*" >> "$KANATA_STUB_LOG"\n'
            'case "$1" in\n'
            '  restart) exit "${STUB_RESTART_RC:-0}" ;;\n'
            '  health) exit "${STUB_HEALTH_RC:-0}" ;;\n'
            "esac\n"
            "exit 0\n",
        )
        return home, pkg, ctl, log

    def run_kanata_snippet(self, snippet, home, pkg, ctl, log,
                           restart_rc=0, health_rc=0, fail_shasum=False):
        # Replace the Nix-store package/helper paths with fixture stubs.
        pkg_match = re.search(r'ln -sfn "([^"]+)" "\$KANATA_GC_ROOT"', snippet)
        original_pkg = pkg_match.group(1)
        ctl_match = re.search(r"/nix/store/[^\s]+/bin/kanata-ctl", snippet)
        original_ctl = ctl_match.group(0)
        # A scratch directory can itself live under /Users/<name>. Rewrite
        # production home paths before inserting any absolute fixture paths.
        transformed = re.sub(r"/Users/[^/\"\s]+", str(home), snippet)
        transformed = transformed.replace(original_pkg, str(pkg))
        transformed = transformed.replace(original_ctl, str(ctl))
        transformed = transformed.replace(
            "/usr/local/bin", str(self.work / "usr" / "local" / "bin")
        )
        transformed = transformed.replace(
            "/nix/var/nix/gcroots", str(self.work / "nix" / "gcroots")
        )
        transformed = transformed.replace(
            "/var/db/nix-kanata-config.sha256",
            str(self.work / "var" / "db" / "nix-kanata-config.sha256"),
        )
        script = 'asUser() { "$@"; }\n' + transformed
        env = os.environ.copy()
        env.update({
            "HOME": str(home),
            "PATH": f"{self.shim}:/usr/bin:/bin:{os.environ.get('PATH', '')}",
            "KANATA_STUB_LOG": str(log),
            "STUB_RESTART_RC": str(restart_rc),
            "STUB_HEALTH_RC": str(health_rc),
            "FAIL_SHASUM": "1" if fail_shasum else "0",
        })
        return subprocess.run(
            [BASH, "-euo", "pipefail", "-c", script],
            env=env, capture_output=True, text=True, timeout=30,
        )

    def test_kanata_activation_context_and_restart_stamp(self):
        for host in ("mac-home", "mac-work"):
            snippet, _, _ = self.kanata_snippet(host)
            self.assertIn("kanata-ctl health", snippet)
            self.assertIn("KANATA_UPDATE_FLAG", snippet)
            self.assertNotIn("|| true", snippet.split("kanata-ctl restart")[1][:40])
        snippet, _, _ = self.kanata_snippet()
        home, pkg, ctl, log = self.prepare_kanata_fixture()
        local_bin = self.work / "usr" / "local" / "bin" / "kanata-nix"
        state = self.work / "var" / "db" / "nix-kanata-config.sha256"

        result = self.run_kanata_snippet(snippet, home, pkg, ctl, log)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(local_bin.is_file())
        self.assertEqual(local_bin.read_text(), "#!/bin/sh\necho 'kanata 1.0.0'\n")
        self.assertTrue(state.is_file())
        self.assertTrue((self.work / "nix" / "gcroots" / "kanata-nix").is_symlink())
        self.assertEqual(log.read_text().splitlines(),
                         ["kanata-ctl restart", "kanata-ctl health"])

        # A second activation with unchanged binary/config does not restart.
        log.write_text("")
        result = self.run_kanata_snippet(snippet, home, pkg, ctl, log)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(log.read_text(), "")

        # A changed config whose restart fails is not stamped and retries.
        stamp = state.read_text()
        (home / ".config" / "kanata" / "kanata-homerow.kbd").write_text(
            "homerow-v2\n"
        )
        log.write_text("")
        result = self.run_kanata_snippet(snippet, home, pkg, ctl, log, restart_rc=1)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("restart failed", result.stderr)
        self.assertNotEqual(state.read_text() if state.exists() else None, stamp)
        self.assertEqual(log.read_text().splitlines(), ["kanata-ctl restart"])

        log.write_text("")
        result = self.run_kanata_snippet(snippet, home, pkg, ctl, log)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(log.read_text().splitlines(),
                         ["kanata-ctl restart", "kanata-ctl health"])
        new_stamp = state.read_text()
        self.assertNotEqual(new_stamp, stamp)

        # A restart that starts but is not ready (failed health) also leaves
        # the state unstamped for a retry.
        (home / ".config" / "kanata" / "kanata-homerow.kbd").write_text(
            "homerow-v3\n"
        )
        log.write_text("")
        result = self.run_kanata_snippet(snippet, home, pkg, ctl, log, health_rc=1)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("not ready", result.stderr)
        log.write_text("")
        result = self.run_kanata_snippet(snippet, home, pkg, ctl, log)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("kanata-ctl restart", log.read_text())
        self.assertNotEqual(state.read_text(), new_stamp)

    def test_kanata_binary_changes_retry_and_failed_copy_preserves_state(self):
        snippet, _, _ = self.kanata_snippet()
        home, pkg, ctl, log = self.prepare_kanata_fixture()
        local_bin = self.work / "usr" / "local" / "bin" / "kanata-nix"
        state = self.work / "var" / "db" / "nix-kanata-config.sha256"
        flag = home / ".config" / "kanata" / "update-kanata"

        result = self.run_kanata_snippet(snippet, home, pkg, ctl, log)
        self.assertEqual(result.returncode, 0, result.stderr)
        stamp = state.read_text()

        # Binary-only update through the flag: failed restart keeps the flag
        # and prevents the stamp from hiding the pending retry.
        write_shim(pkg / "bin" / "kanata", "#!/bin/sh\necho 'kanata 2.0.0'\n")
        flag.touch()
        log.write_text("")
        result = self.run_kanata_snippet(snippet, home, pkg, ctl, log, restart_rc=1)
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue(flag.exists(), "failed binary restart cleared the retry flag")
        self.assertFalse(state.exists(), "failed binary restart left a matching stamp")
        log.write_text("")
        result = self.run_kanata_snippet(snippet, home, pkg, ctl, log)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(flag.exists(), "successful binary update kept the retry flag")
        self.assertIn("2.0.0", local_bin.read_text())
        self.assertTrue(state.is_file())
        stamp = state.read_text()

        # A broken local binary is re-copied even without the update flag.
        write_shim(local_bin, "#!/bin/sh\nexit 1\n")
        log.write_text("")
        result = self.run_kanata_snippet(snippet, home, pkg, ctl, log)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("2.0.0", local_bin.read_text())
        self.assertIn("kanata-ctl restart", log.read_text())

        # A failed binary copy preserves the old local binary, flag and stamp.
        stamp = state.read_text()
        (home / ".config" / "kanata" / "kanata-homerow.kbd").write_text(
            "homerow-v2\n"
        )
        flag.touch()
        original_store = (pkg / "bin" / "kanata").read_bytes()
        (pkg / "bin" / "kanata").unlink()
        log.write_text("")
        result = self.run_kanata_snippet(snippet, home, pkg, ctl, log)
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue(flag.exists(), "failed copy cleared the retry flag")
        self.assertEqual(state.read_text(), stamp)
        self.assertIn("2.0.0", local_bin.read_text())

        write_shim(pkg / "bin" / "kanata", original_store.decode())
        log.write_text("")
        result = self.run_kanata_snippet(snippet, home, pkg, ctl, log)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(flag.exists())
        self.assertIn("kanata-ctl restart", log.read_text())

    def test_kanata_digest_invalidated_before_install(self):
        snippet, _, _ = self.kanata_snippet()
        home, pkg, ctl, log = self.prepare_kanata_fixture()
        local_bin = self.work / "usr" / "local" / "bin" / "kanata-nix"
        state = self.work / "var" / "db" / "nix-kanata-config.sha256"
        flag = home / ".config" / "kanata" / "update-kanata"

        # Establish the initial binary and stamp.
        result = self.run_kanata_snippet(snippet, home, pkg, ctl, log)
        self.assertEqual(result.returncode, 0, result.stderr)

        # A failed digest invalidation refuses installation, keeps the broken
        # binary, update flag and invalid path intact, and cleans the staging
        # binary.
        write_shim(local_bin, "#!/bin/sh\nexit 1\n")
        write_shim(pkg / "bin" / "kanata", "#!/bin/sh\necho 'kanata 2.0.0'\n")
        flag.touch()
        state.unlink()
        state.mkdir()
        (state / "keep").write_text("not a stamp\n")
        log.write_text("")
        result = self.run_kanata_snippet(snippet, home, pkg, ctl, log)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("invalidate", result.stderr)
        self.assertEqual(local_bin.read_text(), "#!/bin/sh\nexit 1\n")
        self.assertTrue(flag.exists())
        self.assertTrue(state.is_dir())
        self.assertEqual(log.read_text(), "")
        self.assertEqual(
            list((self.work / "usr" / "local" / "bin").glob("kanata-nix.new.*")),
            [], "failed invalidation left a staging binary",
        )

        # Removing the broken stamp path lets the repair proceed normally.
        (state / "keep").unlink()
        state.rmdir()
        log.write_text("")
        result = self.run_kanata_snippet(snippet, home, pkg, ctl, log)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("2.0.0", local_bin.read_text())
        self.assertFalse(flag.exists())
        self.assertTrue(state.is_file())

        # Interrupt after installing a replacement binary but before restart
        # (digest step fails). There is no update flag: the pre-install
        # invalidation must still make the next activation retry the restart.
        write_shim(local_bin, "#!/bin/sh\nexit 1\n")
        write_shim(pkg / "bin" / "kanata", "#!/bin/sh\necho 'kanata 3.0.0'\n")
        self.assertFalse(flag.exists())
        log.write_text("")
        result = self.run_kanata_snippet(
            snippet, home, pkg, ctl, log, fail_shasum=True
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("3.0.0", local_bin.read_text())
        self.assertFalse(state.exists(), "digest was not invalidated before install")
        self.assertEqual(log.read_text(), "")

        log.write_text("")
        result = self.run_kanata_snippet(snippet, home, pkg, ctl, log)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            log.read_text().splitlines(),
            ["kanata-ctl restart", "kanata-ctl health"],
        )
        self.assertTrue(state.is_file())

    def hammerspoon_setup(self):
        home = self.work / "home"
        (home / ".hammerspoon").mkdir(parents=True)
        (home / ".cache").mkdir()
        (home / ".hammerspoon" / "a.lua").write_text("return {}\n")
        make_shasum(self.shim)
        log = self.work / "hg.log"
        log.write_text("")
        write_shim(
            self.shim / "pgrep",
            "#!/usr/bin/env bash\n"
            'printf "pgrep %s\\n" "$*" >> "$HG_LOG"\n'
            'exit "${PGREP_RC:-1}"\n',
        )
        write_shim(
            self.shim / "open",
            "#!/usr/bin/env bash\n"
            'printf "open %s\\n" "$*" >> "$HG_LOG"\n'
            'exit "${OPEN_RC:-0}"\n',
        )
        snippet = self.hosts["mac-home"]["hammerspoon"]
        snippet = snippet.replace("/usr/bin/pgrep", str(self.shim / "pgrep"))
        snippet = snippet.replace("/usr/bin/open", str(self.shim / "open"))
        snippet = snippet.replace("/usr/bin/shasum", str(self.shim / "shasum"))
        snippet = (
            'run() { if [[ -v DRY_RUN ]]; then printf "%s\\n" "$@"; '
            'else "$@"; fi; }\n' + snippet
        )
        return home, log, snippet

    def run_hammerspoon(self, snippet, home, log, pgrep_rc=1, open_rc=0,
                        dry_run=False):
        env = os.environ.copy()
        env.update({
            "HOME": str(home),
            "PATH": f"{self.shim}:/usr/bin:/bin:{os.environ.get('PATH', '')}",
            "HG_LOG": str(log),
            "PGREP_RC": str(pgrep_rc),
            "OPEN_RC": str(open_rc),
        })
        env.pop("DRY_RUN", None)
        if dry_run:
            env["DRY_RUN"] = "1"
        return subprocess.run(
            [BASH, "-euo", "pipefail", "-c", snippet],
            env=env, capture_output=True, text=True, timeout=30,
        )

    def test_hammerspoon_digest_and_stamp(self):
        for host in ("mac-home", "mac-work"):
            self.assertIn("shasum -a 256", self.hosts[host]["hammerspoon"])
            self.assertIn("failed to dispatch",
                          self.hosts[host]["hammerspoon"])
        home, log, snippet = self.hammerspoon_setup()
        stamp = home / ".cache" / "hammerspoon-config.sha"
        lua = home / ".hammerspoon" / "a.lua"

        # Not running: stamp without dispatch.
        result = self.run_hammerspoon(snippet, home, log, pgrep_rc=1)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(stamp.is_file())
        self.assertNotIn("open ", log.read_text())
        first_digest = stamp.read_text().strip()

        # Renaming a file with unchanged content must change the digest and
        # dispatch a reload while Hammerspoon is running.
        lua.rename(lua.with_name("b.lua"))
        log.write_text("")
        result = self.run_hammerspoon(snippet, home, log, pgrep_rc=0, open_rc=0)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("open -g hammerspoon://reload", log.read_text())
        second_digest = stamp.read_text().strip()
        self.assertNotEqual(second_digest, first_digest)

        # Failed dispatch retains the old stamp and warns; a retry succeeds.
        (home / ".hammerspoon" / "b.lua").write_text("return { changed = true }\n")
        log.write_text("")
        result = self.run_hammerspoon(snippet, home, log, pgrep_rc=0, open_rc=1)
        self.assertIn("failed to dispatch", result.stderr)
        self.assertEqual(stamp.read_text().strip(), second_digest)
        self.assertIn("open -g hammerspoon://reload", log.read_text())

        log.write_text("")
        result = self.run_hammerspoon(snippet, home, log, pgrep_rc=0, open_rc=0)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("open -g hammerspoon://reload", log.read_text())
        third_digest = stamp.read_text().strip()
        self.assertNotEqual(third_digest, second_digest)

        # Dry run neither dispatches nor stamps.
        (home / ".hammerspoon" / "b.lua").write_text("return { dry = true }\n")
        log.write_text("")
        result = self.run_hammerspoon(snippet, home, log, pgrep_rc=0,
                                      open_rc=0, dry_run=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(
            any(line.startswith("open ")
                for line in log.read_text().splitlines())
        )
        self.assertEqual(stamp.read_text().strip(), third_digest)

        # A pgrep error must not be mistaken for "not running".
        (home / ".hammerspoon" / "b.lua").write_text("return { pgrep = true }\n")
        log.write_text("")
        result = self.run_hammerspoon(snippet, home, log, pgrep_rc=2)
        self.assertIn("pgrep failed", result.stderr)
        self.assertFalse(
            any(line.startswith("open ")
                for line in log.read_text().splitlines())
        )
        self.assertEqual(stamp.read_text().strip(), third_digest)

    def test_hammerspoon_failed_stamp_write_leaves_old_stamp(self):
        if os.geteuid() == 0:
            self.skipTest("permission failure needs a non-root user")
        home, log, snippet = self.hammerspoon_setup()
        stamp = home / ".cache" / "hammerspoon-config.sha"
        result = self.run_hammerspoon(snippet, home, log, pgrep_rc=1)
        self.assertEqual(result.returncode, 0, result.stderr)
        old = stamp.read_text().strip()
        (home / ".hammerspoon" / "a.lua").write_text("return { nope = true }\n")
        (home / ".cache").chmod(0o500)
        self.addCleanup((home / ".cache").chmod, 0o700)
        result = self.run_hammerspoon(snippet, home, log, pgrep_rc=1)
        self.assertIn("failed to write", result.stderr)
        self.assertEqual(stamp.read_text().strip(), old)

    def startup_section(self, host="mac-home"):
        startup = self.hosts[host]["startup"]
        match = re.search(r'(/nix/store/[^"\s]+)/bin/duti', startup)
        self.assertIsNotNone(
            match, "startup script does not invoke the absolute packaged duti"
        )
        self.assertNotIn("if command -v duti", startup)
        duti_path = match.group(0)
        start = startup.index('echo "Updating file associations with duti..."')
        section = (
            'USER_HOME="$HOME"\n'
            + startup[start:]
        )
        log = self.work / "duti.log"
        log.write_text("")
        stub = write_shim(
            self.shim / "duti",
            "#!/usr/bin/env bash\n"
            'printf "duti %s\\n" "$*" >> "$DUTI_LOG"\n'
            'for arg in "$@"; do\n'
            '  if [ -n "${DUTI_FAIL_EXT:-}" ] && [ "$arg" = "$DUTI_FAIL_EXT" ]; then\n'
            "    exit 1\n"
            "  fi\n"
            "done\n"
            "exit 0\n",
        )
        section = section.replace(duti_path, str(stub))
        section = section.replace(
            "/Applications", str(self.work / "Applications")
        )
        section = section.replace(
            "/System/Library/Frameworks/CoreServices.framework/Frameworks/"
            "LaunchServices.framework/Support/lsregister",
            str(self.shim / "lsregister"),
        )
        write_shim(self.shim / "lsregister", "#!/bin/sh\nexit 0\n")
        return section, log, stub, duti_path

    def run_startup_section(self, section, log, fail_ext="",
                            replace_duti_with=None):
        env = os.environ.copy()
        env.update({
            "HOME": str(self.work / "home"),
            "PATH": "/usr/bin:/bin",
            "DUTI_LOG": str(log),
            "DUTI_FAIL_EXT": fail_ext,
        })
        (self.work / "home").mkdir(exist_ok=True)
        if replace_duti_with is not None:
            section = section.replace(str(self.shim / "duti"), replace_duti_with)
        return subprocess.run(
            ["/bin/bash", "-c", section],
            env=env, capture_output=True, text=True, timeout=20,
        )

    def test_duti_absolute_invocation_and_error_logging(self):
        for host in ("mac-home", "mac-work"):
            startup = self.hosts[host]["startup"]
            self.assertRegex(startup, r"/nix/store/[^\"\s]+/bin/duti")
            self.assertNotIn("if command -v duti", startup)

        section, log, stub, duti_path = self.startup_section()
        result = self.run_startup_section(section, log)
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = log.read_text().splitlines()
        self.assertEqual(len(calls), 4, calls)
        for ext in (".org", ".txt", ".md", ".nix"):
            self.assertIn(f"duti -s com.gentooway.nvim-opener {ext} all", calls)

        # A single failure is logged, remaining associations still attempted,
        # and the startup script exits non-zero.
        log.write_text("")
        result = self.run_startup_section(section, log, fail_ext=".md")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("duti failed to set the default handler for .md",
                      result.stderr)
        calls = log.read_text().splitlines()
        self.assertEqual(len(calls), 4, calls)

        # A missing packaged executable is reported rather than silently
        # skipping associations.
        log.write_text("")
        result = self.run_startup_section(
            section, log, replace_duti_with=str(self.work / "missing-duti")
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("not executable", result.stderr)
        self.assertEqual(log.read_text(), "")


if __name__ == "__main__":
    unittest.main(verbosity=2)
