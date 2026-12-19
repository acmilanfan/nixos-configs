#!/usr/bin/env python3
"""Exercise darwin/xreal-wake/auth.py against a fake RFB 003.889 type-30 server."""
import ctypes
import hashlib
import importlib.util
import os
from pathlib import Path
import secrets
import socket
import stat
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unittest

ROOT = Path(__file__).resolve().parents[2]
AUTH_PATH = ROOT / "darwin" / "xreal-wake" / "auth.py"

spec = importlib.util.spec_from_file_location("xreal_wake_auth", AUTH_PATH)
assert spec and spec.loader
auth = importlib.util.module_from_spec(spec)
spec.loader.exec_module(auth)

_libsystem = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
_libsystem.CCCrypt.argtypes = [
    ctypes.c_uint32, ctypes.c_uint32, ctypes.c_uint32,
    ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p,
    ctypes.c_void_p, ctypes.c_size_t,
    ctypes.c_void_p, ctypes.c_size_t, ctypes.POINTER(ctypes.c_size_t),
]
_libsystem.CCCrypt.restype = ctypes.c_int32


def aes128_ecb_decrypt(key, data):
    out = ctypes.create_string_buffer(len(data))
    moved = ctypes.c_size_t(0)
    rc = _libsystem.CCCrypt(
        1, 0, 0x0002,
        key, len(key), None,
        data, len(data),
        out, len(data), ctypes.byref(moved),
    )
    if rc != 0 or moved.value != len(data):
        raise RuntimeError(f"CCCrypt decrypt failed rc={rc} moved={moved.value}")
    return out.raw[:len(data)]


def recv_exact(sock, n):
    data = bytearray()
    while len(data) < n:
        chunk = sock.recv(n - len(data))
        if not chunk:
            raise ConnectionError(f"closed after {len(data)}/{n} bytes")
        data.extend(chunk)
    return bytes(data)


def make_server_init(name=b"Fake Apple Screen Sharing"):
    pixel_format = struct.pack(
        ">BBBBHHHBBB3x",
        32, 24, 0, 1,
        255, 255, 255,
        16, 8, 0,
    )
    return (
        struct.pack(">HH", 1024, 768)
        + pixel_format
        + struct.pack(">I", len(name))
        + name
    )


# RFC 2409 MODP group 2, enough for a 512/128-byte DH exchange in this test.
PRIME = int(
    "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD1"
    "29024E088A67CC74020BBEA63B139B22514A08798E3404DD"
    "EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245"
    "E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED"
    "EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE65381"
    "FFFFFFFFFFFFFFFF",
    16,
)
KEY_LEN = 128


def make_peer_shims(directory, state_file, peer_path: str, peer_uid: str):
    bindir = Path(directory) / "bin"
    bindir.mkdir()
    lsof = bindir / "lsof"
    lsof.write_text(
        "#!/bin/bash\n"
        'state=$FAKE_LSOF_STATE\n'
        '[ -f "$state" ] || exit 1\n'
        'read -r peer_pid client_port server_port < "$state"\n'
        'port=\n'
        'for arg in "$@"; do\n'
        '  case "$arg" in -iTCP:*) port=${arg#-iTCP:} ;; esac\n'
        'done\n'
        '[ "$port" = "$server_port" ] || exit 1\n'
        'echo "p$peer_pid"\n'
        'echo "cPython"\n'
        'echo "n127.0.0.1:$server_port->127.0.0.1:$client_port"\n'
    )
    ps = bindir / "ps"
    ps.write_text(
        "#!/bin/bash\n"
        'state=$FAKE_LSOF_STATE\n'
        '[ -f "$state" ] || exit 1\n'
        'read -r peer_pid client_port server_port < "$state"\n'
        'pid=\n'
        'field=\n'
        'while [ "$#" -gt 0 ]; do\n'
        '  case "$1" in\n'
        '    -p) pid=$2; shift 2 ;;\n'
        '    -o) field=$2; shift 2 ;;\n'
        '    *) shift ;;\n'
        '  esac\n'
        'done\n'
        '[ "$pid" = "$peer_pid" ] || exit 1\n'
        'case "$field" in\n'
        '  uid=) echo "$FAKE_PEER_UID" ;;\n'
        '  comm=) echo "$FAKE_PEER_PATH" ;;\n'
        '  *) exit 1 ;;\n'
        'esac\n'
    )
    for script in (lsof, ps):
        script.chmod(script.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    env = os.environ.copy()
    env["FAKE_LSOF_STATE"] = str(state_file)
    env["FAKE_PEER_PATH"] = peer_path
    env["FAKE_PEER_UID"] = peer_uid
    env["PATH"] = f"{bindir}:{env.get('PATH', '/usr/bin:/bin:/usr/sbin:/sbin')}"
    return env


class FakeRFBServer:
    def __init__(
        self,
        state_file,
        *,
        auth_ok=True,
        close_after_client_init=False,
        truncate_init=False,
        init_chunk_size=0,
        allow_early_close=False,
    ):
        self.state_file = Path(state_file)
        self.auth_ok = auth_ok
        self.close_after_client_init = close_after_client_init
        self.truncate_init = truncate_init
        self.init_chunk_size = init_chunk_size
        self.allow_early_close = allow_early_close
        self.creds = None
        self.error = None
        self.authenticated = threading.Event()
        self.connection_closed = threading.Event()
        self.listener = socket.socket()
        self.listener.bind(("127.0.0.1", 0))
        self.listener.listen(1)
        self.port = self.listener.getsockname()[1]
        self.thread = threading.Thread(target=self._run, daemon=True)
        self.thread.start()

    def _send_init(self, conn):
        init = make_server_init()
        if self.truncate_init:
            conn.sendall(init[:30])
            return
        if self.init_chunk_size:
            for offset in range(0, len(init), self.init_chunk_size):
                conn.sendall(init[offset:offset + self.init_chunk_size])
                time.sleep(0.002)
        else:
            conn.sendall(init)

    def _run(self):
        conn = None
        try:
            conn, _ = self.listener.accept()
            conn.settimeout(10)
            client_port = conn.getpeername()[1]
            self.state_file.write_text(f"{os.getpid()} {client_port} {self.port}\n")
            conn.sendall(b"RFB 003.889\n")
            try:
                client_version = recv_exact(conn, 12)
            except ConnectionError:
                if self.allow_early_close:
                    return
                raise
            if client_version != b"RFB 003.889\n":
                raise AssertionError(f"unexpected client version {client_version!r}")
            conn.sendall(bytes([1, 30]))
            if recv_exact(conn, 1) != bytes([30]):
                raise AssertionError("client did not choose auth type 30")
            private = secrets.randbelow(PRIME - 3) + 2
            public = pow(2, private, PRIME)
            conn.sendall(
                struct.pack(">HH", 2, KEY_LEN)
                + PRIME.to_bytes(KEY_LEN, "big")
                + public.to_bytes(KEY_LEN, "big")
            )
            encrypted = recv_exact(conn, 128)
            client_public = int.from_bytes(recv_exact(conn, KEY_LEN), "big")
            shared = pow(client_public, private, PRIME).to_bytes(KEY_LEN, "big")
            key = hashlib.md5(shared).digest()
            decrypted = aes128_ecb_decrypt(key, encrypted)
            user = decrypted[:64].split(b"\0", 1)[0].decode()
            password = decrypted[64:].split(b"\0", 1)[0].decode()
            self.creds = (user, password)
            result = 0 if self.auth_ok else 1
            conn.sendall(struct.pack(">I", result))
            if result != 0:
                conn.close()
                conn = None
                return
            if recv_exact(conn, 1) != b"\x81":
                raise AssertionError("client did not send ClientInit")
            if self.close_after_client_init:
                conn.close()
                conn = None
                return
            self._send_init(conn)
            if self.truncate_init:
                conn.close()
                conn = None
                return
            self.authenticated.set()
            conn.settimeout(0.5)
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                try:
                    if not conn.recv(4096):
                        break
                except socket.timeout:
                    continue
                except OSError:
                    break
            else:
                raise AssertionError("client did not close connection while holding")
            self.connection_closed.set()
        except Exception as exc:  # noqa: BLE001 - recorded for the test thread
            self.error = exc
        finally:
            if conn is not None:
                conn.close()
            self.listener.close()
            self.authenticated.set()

    def wait_closed(self, timeout=5):
        if not self.connection_closed.wait(timeout):
            raise AssertionError(f"connection did not close (server error: {self.error!r})")
        if self.error is not None:
            raise self.error


class AuthHelper(unittest.TestCase):
    def test_aes_ecb_reference_vector(self):
        key = bytes.fromhex("000102030405060708090a0b0c0d0e0f")
        plaintext = bytes.fromhex("00112233445566778899aabbccddeeff")
        self.assertEqual(
            auth.aes128_ecb_encrypt(key, plaintext).hex(),
            "69c4e0d86a7b0430d8cdb78070b4c55a",
        )

    def test_type30_auth_holds_until_parent_exits_with_fragmented_init(self):
        password = "correct horse battery staple"
        with tempfile.TemporaryDirectory() as tmp:
            state = Path(tmp) / "lsof-state"
            env = make_peer_shims(tmp, state, auth.TRUSTED_PEER_PATH, "0")
            server = FakeRFBServer(state, auth_ok=True, init_chunk_size=5)
            ready = Path(tmp) / "ready"
            parent = subprocess.Popen(["/bin/sleep", "30"])
            proc = None
            try:
                proc = subprocess.Popen(
                    [
                        sys.executable,
                        str(AUTH_PATH),
                        "--host", "127.0.0.1",
                        "--port", str(server.port),
                        "--user", "xrealwake",
                        "--hold", "0",
                        "--parent-pid", str(parent.pid),
                        "--ready-file", str(ready),
                    ],
                    stdin=subprocess.PIPE,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.STDOUT,
                    text=True,
                    env=env,
                )
                assert proc.stdin is not None
                proc.stdin.write(password + "\n")
                proc.stdin.close()
                self.assertTrue(server.authenticated.wait(5), "client did not authenticate")
                if server.error is not None:
                    raise server.error
                deadline = time.monotonic() + 5
                while not ready.exists() and time.monotonic() < deadline:
                    time.sleep(0.05)
                self.assertTrue(ready.exists(), "ready marker not written")
                self.assertEqual(ready.read_text(), "ready\n")
                self.assertEqual(server.creds, ("xrealwake", password))
                time.sleep(0.3)
                self.assertEqual(proc.poll(), None, "hold=0 exited while parent was alive")
                parent.kill()
                parent.wait(timeout=5)
                output, _ = proc.communicate(timeout=5)
                self.assertEqual(proc.returncode, 0, output)
                self.assertIn("auth_result=0", output)
                self.assertIn("verified_peer_pid=", output)
                self.assertIn("parent_gone", output)
                self.assertFalse(ready.exists(), "ready marker left behind after exit")
                server.wait_closed(5)
            finally:
                if proc is not None and proc.poll() is None:
                    proc.kill()
                    proc.wait(timeout=5)
                if parent.poll() is None:
                    parent.kill()
                    parent.wait(timeout=5)

    def test_untrusted_peer_path_is_rejected_before_credentials(self):
        with tempfile.TemporaryDirectory() as tmp:
            state = Path(tmp) / "lsof-state"
            env = make_peer_shims(tmp, state, "/tmp/not-screensharingd", "0")
            server = FakeRFBServer(state, allow_early_close=True)
            ready = Path(tmp) / "ready"
            result = subprocess.run(
                [
                    sys.executable,
                    str(AUTH_PATH),
                    "--host", "127.0.0.1",
                    "--port", str(server.port),
                    "--hold", "0",
                    "--ready-file", str(ready),
                ],
                input="secret-password\n",
                capture_output=True,
                text=True,
                timeout=10,
                check=False,
                env=env,
            )
            self.assertEqual(result.returncode, 4, result.stdout + result.stderr)
            self.assertIn("peer_verification_failed=", result.stdout)
            self.assertNotIn("auth_result=", result.stdout)
            self.assertIsNone(server.creds)
            self.assertFalse(ready.exists())
            self.assertTrue(server.authenticated.wait(5))
            if server.error is not None:
                raise server.error

    def test_untrusted_peer_uid_is_rejected_before_credentials(self):
        with tempfile.TemporaryDirectory() as tmp:
            state = Path(tmp) / "lsof-state"
            env = make_peer_shims(tmp, state, auth.TRUSTED_PEER_PATH, "501")
            server = FakeRFBServer(state, allow_early_close=True)
            result = subprocess.run(
                [
                    sys.executable,
                    str(AUTH_PATH),
                    "--host", "127.0.0.1",
                    "--port", str(server.port),
                    "--hold", "0",
                ],
                input="secret-password\n",
                capture_output=True,
                text=True,
                timeout=10,
                check=False,
                env=env,
            )
            self.assertEqual(result.returncode, 4, result.stdout + result.stderr)
            self.assertIn("peer_verification_failed=", result.stdout)
            self.assertNotIn("auth_result=", result.stdout)
            self.assertIsNone(server.creds)

    def test_truncated_server_init_returns_3_without_ready_marker(self):
        with tempfile.TemporaryDirectory() as tmp:
            state = Path(tmp) / "lsof-state"
            env = make_peer_shims(tmp, state, auth.TRUSTED_PEER_PATH, "0")
            server = FakeRFBServer(state, truncate_init=True)
            ready = Path(tmp) / "ready"
            result = subprocess.run(
                [
                    sys.executable,
                    str(AUTH_PATH),
                    "--host", "127.0.0.1",
                    "--port", str(server.port),
                    "--hold", "0",
                    "--ready-file", str(ready),
                ],
                input="test-password\n",
                capture_output=True,
                text=True,
                timeout=10,
                check=False,
                env=env,
            )
            self.assertEqual(result.returncode, 3, result.stdout + result.stderr)
            self.assertIn("server_init_error=", result.stdout)
            self.assertFalse(ready.exists())

    def test_missing_server_init_returns_3_without_ready_marker(self):
        with tempfile.TemporaryDirectory() as tmp:
            state = Path(tmp) / "lsof-state"
            env = make_peer_shims(tmp, state, auth.TRUSTED_PEER_PATH, "0")
            server = FakeRFBServer(state, close_after_client_init=True)
            ready = Path(tmp) / "ready"
            result = subprocess.run(
                [
                    sys.executable,
                    str(AUTH_PATH),
                    "--host", "127.0.0.1",
                    "--port", str(server.port),
                    "--user", "xrealwake",
                    "--hold", "0",
                    "--ready-file", str(ready),
                ],
                input="test-password\n",
                capture_output=True,
                text=True,
                timeout=10,
                check=False,
                env=env,
            )
            self.assertEqual(result.returncode, 3, result.stdout + result.stderr)
            self.assertIn("server_init_error=", result.stdout)
            self.assertFalse(ready.exists())

    def test_rejected_authentication_returns_2(self):
        with tempfile.TemporaryDirectory() as tmp:
            state = Path(tmp) / "lsof-state"
            env = make_peer_shims(tmp, state, auth.TRUSTED_PEER_PATH, "0")
            server = FakeRFBServer(state, auth_ok=False)
            ready = Path(tmp) / "ready"
            result = subprocess.run(
                [
                    sys.executable,
                    str(AUTH_PATH),
                    "--host", "127.0.0.1",
                    "--port", str(server.port),
                    "--user", "xrealwake",
                    "--hold", "0",
                    "--ready-file", str(ready),
                ],
                input="wrong-password\n",
                capture_output=True,
                text=True,
                timeout=10,
                check=False,
                env=env,
            )
            self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
            self.assertIn("auth_result=1", result.stdout)
            self.assertFalse(ready.exists())
            self.assertTrue(server.authenticated.wait(5))
            if server.error is not None:
                raise server.error


if __name__ == "__main__":
    unittest.main(verbosity=2)
