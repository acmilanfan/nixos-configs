"""Exercise the activation snippets directly, without evaluating a host flake."""
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
POST = (ROOT / "darwin/common.nix").read_text().split(
    "system.activationScripts.postActivation.text = ''", 1
)[1]
HM = (ROOT / "nixos/common/home-darwin.nix").read_text()
BASH = shutil.which("bash") or "/bin/bash"


class Preferences(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.home = Path(work.name)
        self.env = {"HOME": str(self.home), "PATH": "/usr/bin:/bin"}
        self.conf = self.home / ".gnupg/gpg-agent.conf"
        self.conf.parent.mkdir()
        self.pinentry = b"pinentry-program /etc/profiles/per-user/fixture/bin/pinentry-mac\n"

    def gpg(self, limit_write=False):
        start = POST.index("asUser ", POST.index('echo "Configuring gpg-agent..."'))
        snippet = POST[start:POST.index("\nPY\n", start) + 4]
        snippet = snippet.replace("${user}", "fixture").replace(
            "${pkgs.python3}/bin/python3", sys.executable
        )
        script = 'asUser() { "$@"; }\n'
        if limit_write:
            script += 'trap "" XFSZ\nulimit -f 1\n'
        result = subprocess.run(
            [BASH, "-eu", "-c", script + snippet], env=self.env,
            capture_output=True, timeout=10,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        return result

    @unittest.skipIf(os.geteuid() == 0, "root can read the write-only fixture")
    def test_gpg_failed_read_preserves_original_until_retry(self):
        original = b"default-cache-ttl 123\npinentry-program /old\n"
        self.conf.write_bytes(original)
        inode = self.conf.stat().st_ino
        self.conf.chmod(0o200)
        result = self.gpg()
        self.conf.chmod(0o600)
        self.assertEqual(self.conf.read_bytes(), original)
        self.assertEqual(self.conf.stat().st_ino, inode)
        self.assertTrue(result.stderr)
        self.gpg()
        self.assertEqual(self.conf.read_bytes(), b"default-cache-ttl 123\n" + self.pinentry)

    def test_gpg_partial_write_is_discarded_and_retried(self):
        original = b"# keep\n" * 2048 + b"max-cache-ttl 456\n"
        self.conf.write_bytes(original)
        result = self.gpg(limit_write=True)
        self.assertEqual(self.conf.read_bytes(), original)
        self.assertTrue(result.stderr)
        self.assertEqual(list(self.conf.parent.iterdir()), [self.conf])
        self.gpg()
        self.assertEqual(self.conf.read_bytes(), original + self.pinentry)

    def test_gpg_preserves_comments_and_handles_empty_filter_result(self):
        self.gpg()
        self.assertEqual(self.conf.read_bytes(), self.pinentry)
        self.assertEqual(stat.S_IMODE(self.conf.stat().st_mode), 0o600)
        self.conf.write_bytes(b"pinentry-program /old\n")
        self.gpg()
        self.assertEqual(self.conf.read_bytes(), self.pinentry)
        keep = b"# pinentry-program /example\nallow-loopback-pinentry"
        self.conf.write_bytes(b"  pinentry-program /old\n" + keep)
        self.gpg()
        self.assertEqual(self.conf.read_bytes(), keep + b"\n" + self.pinentry)
        inode = self.conf.stat().st_ino
        self.gpg()
        self.assertEqual(self.conf.stat().st_ino, inode)

    def omlx(self, path, before_commit=""):
        script = POST.split('/.omlx/settings.json" <<\'PY\'', 1)[1].split(
            "\n", 1
        )[1].split("\nPY\n", 1)[0]
        return subprocess.run(
            [sys.executable, "-", str(path)], env=self.env,
            input=before_commit + script, text=True, capture_output=True, timeout=10,
        )

    def test_omlx_concurrent_save_survives_and_retry_merges(self):
        path = self.home / "settings.json"
        # Insert a real save after staging but before publishing the replacement.
        concurrent = """\
import os, sys
from pathlib import Path
sync = os.fsync
def save(fd):
    sync(fd)
    Path(sys.argv[1]).write_text('{"model":"new","scheduler":{"other":true}}')
os.fsync = save
"""
        for existing in (True, False):
            with self.subTest(existing=existing):
                if existing:
                    path.write_text('{"model":"old"}')
                else:
                    path.unlink(missing_ok=True)
                result = self.omlx(path, concurrent)
                self.assertEqual(json.loads(path.read_text()).get("model"), "new")
                self.assertNotEqual(result.returncode, 0)
                self.assertTrue(result.stderr)
                self.assertEqual(list(self.home.glob(".settings.json.*")), [])
                retry = self.omlx(path)
                self.assertEqual(retry.returncode, 0, retry.stderr)
                self.assertEqual(json.loads(path.read_text()), {
                    "model": "new", "scheduler": {"other": True, "prefill_priority": "speed"},
                })

    def test_omlx_already_managed_preserves_bytes_and_inode(self):
        path = self.home / "settings.json"
        original = '{"model":"keep","scheduler":{"prefill_priority":"speed"}}'
        path.write_text(original)
        inode = path.stat().st_ino
        result = self.omlx(path)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(path.read_text(), original)
        self.assertEqual(path.stat().st_ino, inode)


class SketchyBar(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.home = Path(work.name)
        self.config = self.home / ".config/sketchybar"
        (self.config / "plugins").mkdir(parents=True)
        for name in ("sketchybarrc", "colors.sh", "defaults.sh", "plugins/system_info_daemon.sh"):
            (self.config / name).write_text(name + "\n")
        self.log = self.home / "calls"
        self.log.touch()
        for name, body in {
            "pgrep": 'exit "$RUNNING_RC"',
            "sketchybar": 'echo "$*" >> "$HOME/calls"\nexit "$RELOAD_RC"',
        }.items():
            path = self.home / name
            path.write_text("#!/bin/sh\n" + body + "\n")
            path.chmod(0o700)

    def activate(self, changed="", reload_rc=0, running_rc=0, dry=False):
        if changed:
            (self.config / changed).write_text("changed\n")
        entry = 'home.activation.reloadSketchyBar = lib.hm.dag.entryAfter [ "linkGeneration" ] '
        start = HM.index("''", HM.index(entry)) + 2
        snippet = HM[start:HM.index("\n  '';", start)]
        for command, path in {
            "/usr/bin/pgrep": self.home / "pgrep",
            "/etc/profiles/per-user/$(id -un)/bin/sketchybar": self.home / "sketchybar",
        }.items():
            self.assertIn(command, snippet)
            snippet = snippet.replace(command, str(path))
        env = {"HOME": str(self.home), "PATH": "/usr/bin:/bin",
               "RUNNING_RC": str(running_rc), "RELOAD_RC": str(reload_rc)}
        if dry:
            env["DRY_RUN"] = "1"
        script = 'run() { if [[ ! -v DRY_RUN ]]; then "$@"; fi; }\n' + snippet
        self.log.write_text("")
        result = subprocess.run(
            [BASH, "-euo", "pipefail", "-c", script], env=env,
            capture_output=True, text=True, timeout=10,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        return self.log.read_text().splitlines()

    def test_failed_reload_retries_identical_files_once(self):
        self.assertEqual(self.activate("colors.sh", reload_rc=1), ["--reload"])
        self.assertEqual(self.activate(), ["--reload"])
        self.assertEqual(self.activate(), [])
        self.assertEqual(self.activate("defaults.sh", reload_rc=1), ["--reload"])
        self.assertEqual(self.activate(), ["--reload"])
        self.assertEqual(self.activate(), [])

    def test_daemon_only_change_requires_reload(self):
        self.assertEqual(self.activate("sketchybarrc"), ["--reload"])
        self.assertEqual(self.activate("plugins/system_info_daemon.sh"), ["--reload"])
        self.assertEqual(self.activate(), [])

    def test_dry_run_and_unavailable_bar_do_not_acknowledge_changes(self):
        self.assertEqual(self.activate("sketchybarrc", dry=True), [])
        self.assertEqual(self.activate(running_rc=1), [])
        self.assertEqual(self.activate(running_rc=2), [])
        self.assertEqual(self.activate(), ["--reload"])
        self.assertEqual(self.activate(), [])

    def test_incomplete_files_do_not_trigger_reload(self):
        plugin = self.config / "plugins/system_info_daemon.sh"
        plugin.unlink()
        self.assertEqual(self.activate("colors.sh"), [])
        plugin.write_text("restored\n")
        self.assertEqual(self.activate(), ["--reload"])

    def test_rollback_after_possible_partial_reload_dispatches_again(self):
        self.assertEqual(self.activate(), ["--reload"])
        self.assertEqual(self.activate("colors.sh", reload_rc=1), ["--reload"])
        (self.config / "colors.sh").write_text("colors.sh\n")
        self.assertEqual(self.activate(), ["--reload"])
        self.assertEqual(self.activate(), [])
