"""Set a local account password through dscl's secure TTY prompt.

Reads the new password from stdin (not argv) and feeds it to
`dscl . -passwd USER_PATH` through a pseudo-terminal. Used by
darwin/xreal-wake.nix during activation so the plaintext password never
appears in a process argument list or shell tracing.
"""
import os
import pty
import select
import signal
import sys
import time


def decode_status(status):
    if os.WIFEXITED(status):
        return os.WEXITSTATUS(status)
    if os.WIFSIGNALED(status):
        return 128 + os.WTERMSIG(status)
    return 1


def set_password(user_path, password, dscl="/usr/bin/dscl", timeout=10.0):
    """Set user_path's password. Returns 0 on success, nonzero on failure."""
    if not password or b"\n" in password or b"\r" in password:
        print("set-password: invalid password on stdin", file=sys.stderr)
        return 1
    pid, master = pty.fork()
    if pid == 0:
        try:
            os.execv(dscl, [dscl, ".", "-passwd", user_path])
        except OSError:
            os._exit(127)
    sent = False
    status = None
    eof = False
    buffer = bytearray()
    deadline = time.monotonic() + timeout
    try:
        while time.monotonic() < deadline:
            if not eof:
                readable, _, _ = select.select([master], [], [], 0.05)
                if readable:
                    try:
                        chunk = os.read(master, 4096)
                    except OSError:
                        chunk = b""
                    if chunk:
                        buffer.extend(chunk)
                        if not sent and b"password" in bytes(buffer).lower():
                            os.write(master, password + b"\n")
                            sent = True
                    else:
                        eof = True
            else:
                time.sleep(0.05)
            waited, status_value = os.waitpid(pid, os.WNOHANG)
            if waited == pid:
                status = status_value
                break
        if status is None:
            print("set-password: dscl timed out", file=sys.stderr)
            try:
                os.kill(pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            _, status = os.waitpid(pid, 0)
            return 1
    finally:
        os.close(master)
    if not sent:
        print("set-password: dscl did not prompt for a new password", file=sys.stderr)
        return 1
    rc = decode_status(status)
    if rc != 0:
        print(f"set-password: dscl failed with status {rc}", file=sys.stderr)
        return 1
    return 0


def main():
    if len(sys.argv) != 2:
        print("usage: set_password.py USER_PATH", file=sys.stderr)
        return 2
    password = sys.stdin.buffer.read().rstrip(b"\r\n")
    return set_password(sys.argv[1], password)


if __name__ == "__main__":
    sys.exit(main())
