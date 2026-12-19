#!/usr/bin/env python3
"""Exercise darwin/xreal-wake/set_password.py with a fake dscl."""
import importlib.util
import os
from pathlib import Path
import stat
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "darwin" / "xreal-wake" / "set_password.py"
spec = importlib.util.spec_from_file_location("xreal_set_password", SCRIPT)
assert spec and spec.loader
set_password_module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(set_password_module)


class SetPassword(unittest.TestCase):
    def make_fake_dscl(self, directory, rc=0, delay_prompt=0.0, hang_after_prompt=False):
        fake = Path(directory) / "dscl"
        lines = [
            "#!/bin/bash",
            'printf "%s\\n" "$@" > "$FAKE_DSCL_ARGS"',
        ]
        if delay_prompt:
            lines.append(f"sleep {delay_prompt}")
        lines.append('printf "New Password: "')
        lines.append("IFS= read -r pw")
        lines.append('printf "%s" "$pw" > "$FAKE_DSCL_PW"')
        if hang_after_prompt:
            lines.append("exec 0<&- 1>&- 2>&-")
            lines.append("exec /bin/sleep 30")
        else:
            lines.append(f"exit {rc}")
        fake.write_text("\n".join(lines) + "\n")
        fake.chmod(fake.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
        return fake

    def run_fake(self, fake, timeout=5, password=b"s3cret-Password!"):
        with tempfile.TemporaryDirectory() as outdir:
            args_file = Path(outdir) / "args"
            pw_file = Path(outdir) / "pw"
            old = dict(os.environ)
            os.environ["FAKE_DSCL_ARGS"] = str(args_file)
            os.environ["FAKE_DSCL_PW"] = str(pw_file)
            try:
                start = time.monotonic()
                rc = set_password_module.set_password(
                    "/Users/xrealwake", password, dscl=str(fake), timeout=timeout
                )
                elapsed = time.monotonic() - start
            finally:
                os.environ.clear()
                os.environ.update(old)
            args_text = args_file.read_text() if args_file.exists() else ""
            pw_text = pw_file.read_text() if pw_file.exists() else ""
            return rc, elapsed, args_text, pw_text

    def test_password_goes_over_pty_not_argv(self):
        with tempfile.TemporaryDirectory() as tmp:
            fake = self.make_fake_dscl(tmp)
            rc, _, args_text, pw_text = self.run_fake(fake)
            self.assertEqual(rc, 0)
            self.assertEqual(args_text.splitlines(), [".", "-passwd", "/Users/xrealwake"])
            self.assertEqual(pw_text, "s3cret-Password!")
            self.assertNotIn("s3cret-Password!", args_text)

    def test_delayed_prompt_is_accepted(self):
        with tempfile.TemporaryDirectory() as tmp:
            fake = self.make_fake_dscl(tmp, delay_prompt=0.3)
            rc, elapsed, args_text, pw_text = self.run_fake(fake, timeout=5)
            self.assertEqual(rc, 0)
            self.assertGreaterEqual(elapsed, 0.25)
            self.assertEqual(args_text.splitlines(), [".", "-passwd", "/Users/xrealwake"])
            self.assertEqual(pw_text, "s3cret-Password!")

    def test_dscl_failure_returns_nonzero(self):
        with tempfile.TemporaryDirectory() as tmp:
            fake = self.make_fake_dscl(tmp, rc=1)
            rc, _, args_text, _ = self.run_fake(fake)
            self.assertNotEqual(rc, 0)
            self.assertEqual(args_text.splitlines(), [".", "-passwd", "/Users/xrealwake"])

    def test_closed_tty_without_exit_is_bounded_by_timeout(self):
        with tempfile.TemporaryDirectory() as tmp:
            fake = self.make_fake_dscl(tmp, hang_after_prompt=True)
            rc, elapsed, _, _ = self.run_fake(fake, timeout=0.4)
            self.assertNotEqual(rc, 0)
            self.assertLess(elapsed, 2.0)

    def test_invalid_password_rejected_before_spawning(self):
        with tempfile.TemporaryDirectory() as tmp:
            fake = self.make_fake_dscl(tmp)
            with tempfile.TemporaryDirectory() as outdir:
                args_file = Path(outdir) / "args"
                old = dict(os.environ)
                os.environ["FAKE_DSCL_ARGS"] = str(args_file)
                try:
                    self.assertNotEqual(
                        set_password_module.set_password(
                            "/Users/xrealwake", b"bad\npassword", dscl=str(fake)
                        ),
                        0,
                    )
                finally:
                    os.environ.clear()
                    os.environ.update(old)
                self.assertFalse(args_file.exists())


if __name__ == "__main__":
    unittest.main(verbosity=2)
