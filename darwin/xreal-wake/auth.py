"""Local Apple Screen Sharing (RFB 003.889 type 30) auth hold client.

Run by the XREAL wake daemon as root on mac-home. Reads the xrealwake password
from stdin, verifies the connected TCP peer is Apple's root Screen Sharing
daemon, authenticates to localhost:5900 as a local account, sends ClientInit,
validates a complete ServerInit, and holds the connection so screensharingd
keeps its user-activity assertion with AppliesOnLidClose while the glasses are
attached. Writes a root-only ready marker only after all of that succeeds.

With --hold 0 (default) it holds until the parent exits, the server closes the
connection, or the ready marker is requested to be removed.
"""
import argparse
import ctypes
import hashlib
import os
import secrets
import socket
import struct
import subprocess
import sys
import time

TRUSTED_PEER_PATH = (
    "/System/Library/CoreServices/RemoteManagement/screensharingd.bundle/"
    "Contents/MacOS/screensharingd"
)
TRUSTED_PEER_UID = 0


def recv_exact(sock, n):
    data = bytearray()
    while len(data) < n:
        chunk = sock.recv(n - len(data))
        if not chunk:
            raise ConnectionError(f"connection closed after {len(data)}/{n} bytes")
        data.extend(chunk)
    return bytes(data)


_libsystem = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
_libsystem.CCCrypt.argtypes = [
    ctypes.c_uint32, ctypes.c_uint32, ctypes.c_uint32,
    ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p,
    ctypes.c_void_p, ctypes.c_size_t,
    ctypes.c_void_p, ctypes.c_size_t, ctypes.POINTER(ctypes.c_size_t),
]
_libsystem.CCCrypt.restype = ctypes.c_int32


def aes128_ecb_encrypt(key, data):
    out = ctypes.create_string_buffer(len(data))
    moved = ctypes.c_size_t(0)
    rc = _libsystem.CCCrypt(
        0,          # kCCEncrypt
        0,          # kCCAlgorithmAES
        0x0002,     # kCCOptionECBMode, no padding
        key, len(key), None,
        data, len(data),
        out, len(data), ctypes.byref(moved),
    )
    if rc != 0 or moved.value != len(data):
        raise RuntimeError(f"CCCrypt failed rc={rc} moved={moved.value}")
    return out.raw[:len(data)]


def parent_alive(parent_pid):
    try:
        os.kill(parent_pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def write_ready_marker(path):
    fd = os.open(
        path,
        os.O_WRONLY | os.O_CREAT | os.O_TRUNC | getattr(os, "O_NOFOLLOW", 0),
        0o600,
    )
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        handle.write("ready\n")


def remove_ready_marker(path):
    try:
        os.unlink(path)
    except FileNotFoundError:
        pass


def format_endpoint(host, port):
    if ":" in host and not host.startswith("["):
        return f"[{host}]:{port}"
    return f"{host}:{port}"


def parse_lsof_entries(output):
    entries = []
    current = None
    for line in output.splitlines():
        if line.startswith("p"):
            try:
                pid = int(line[1:])
            except ValueError:
                continue
            current = {"pid": pid, "names": []}
            entries.append(current)
        elif line.startswith("n") and current is not None:
            current["names"].append(line[1:])
    return entries


def find_tcp_peer_pid(sock, retries=10, delay=0.1):
    server_addr, server_port = sock.getpeername()
    client_addr, client_port = sock.getsockname()
    server_side = (
        f"{format_endpoint(server_addr, server_port)}->"
        f"{format_endpoint(client_addr, client_port)}"
    )
    last_error = "peer process not found"
    for attempt in range(retries):
        try:
            result = subprocess.run(
                [
                    "lsof",
                    "-nP",
                    f"-iTCP:{server_port}",
                    "-sTCP:ESTABLISHED",
                    "-Fpcn",
                ],
                capture_output=True,
                text=True,
                timeout=2,
                check=False,
            )
        except (OSError, subprocess.SubprocessError) as exc:
            last_error = f"lsof failed: {exc}"
        else:
            entries = parse_lsof_entries(result.stdout)
            pids = {
                entry["pid"]
                for entry in entries
                if entry["pid"] != os.getpid() and server_side in entry["names"]
            }
            if len(pids) == 1:
                return next(iter(pids))
            if len(pids) > 1:
                raise RuntimeError(f"ambiguous connected peers: {sorted(pids)}")
            last_error = result.stderr.strip() or "connected peer not listed by lsof"
        if attempt + 1 < retries:
            time.sleep(delay)
    raise RuntimeError(last_error)


def read_ps_field(pid, field):
    result = subprocess.run(
        ["ps", "-p", str(pid), "-ww", "-o", field],
        capture_output=True,
        text=True,
        timeout=2,
        check=False,
    )
    value = result.stdout.strip()
    if result.returncode != 0 or not value:
        raise RuntimeError(f"ps {field} failed for pid {pid}")
    return value


def verify_trusted_peer(sock):
    peer_pid = find_tcp_peer_pid(sock)
    peer_uid = read_ps_field(peer_pid, "uid=")
    if peer_uid != str(TRUSTED_PEER_UID):
        raise RuntimeError(f"unexpected peer pid {peer_pid} uid {peer_uid}")
    peer_path = read_ps_field(peer_pid, "comm=")
    if os.path.realpath(peer_path) != os.path.realpath(TRUSTED_PEER_PATH):
        raise RuntimeError(f"unexpected peer pid {peer_pid} path {peer_path}")
    print(f"verified_peer_pid={peer_pid} uid={peer_uid}", flush=True)


def read_server_init(sock):
    header = recv_exact(sock, 24)
    width, height = struct.unpack(">HH", header[0:4])
    bits_per_pixel = header[4]
    depth = header[5]
    name_len = struct.unpack(">I", header[20:24])[0]
    if width == 0 or height == 0:
        raise RuntimeError(f"invalid framebuffer size {width}x{height}")
    if bits_per_pixel not in (8, 16, 24, 32):
        raise RuntimeError(f"invalid bits-per-pixel {bits_per_pixel}")
    if depth == 0 or depth > bits_per_pixel:
        raise RuntimeError(f"invalid pixel depth {depth}")
    if name_len > 4096:
        raise RuntimeError(f"oversized ServerInit name length {name_len}")
    name = recv_exact(sock, name_len) if name_len else b""
    return header + name


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=5900)
    ap.add_argument("--user", default="xrealwake")
    ap.add_argument(
        "--hold",
        type=float,
        default=0.0,
        help="seconds to hold after authentication; 0 holds until parent exit or server close",
    )
    ap.add_argument("--parent-pid", type=int, default=0)
    ap.add_argument("--ready-file", default="")
    args = ap.parse_args()

    password = sys.stdin.buffer.read().rstrip(b"\r\n").decode("utf-8")
    if not password or len(password.encode()) >= 64:
        raise SystemExit("invalid password on stdin")

    ready_written = False
    try:
        with socket.create_connection((args.host, args.port), timeout=10) as sock:
            sock.settimeout(15)
            banner = recv_exact(sock, 12)
            print(f"banner={banner!r}", flush=True)
            if not banner.startswith(b"RFB 003."):
                raise SystemExit(f"unexpected banner: {banner!r}")
            try:
                verify_trusted_peer(sock)
            except Exception as exc:  # noqa: BLE001 - fail closed before credentials
                print(f"peer_verification_failed={exc}", flush=True)
                return 4
            sock.sendall(b"RFB 003.889\n")

            count = recv_exact(sock, 1)[0]
            if count == 0:
                (reason_len,) = struct.unpack(">I", recv_exact(sock, 4))
                reason = recv_exact(sock, reason_len) if reason_len else b""
                raise SystemExit(f"server refused security types: {reason!r}")
            offered = list(recv_exact(sock, count))
            print(f"offered={offered}", flush=True)
            if 30 not in offered:
                raise SystemExit(f"server did not offer type 30: {offered}")

            sock.sendall(bytes([30]))
            generator, key_len = struct.unpack(">HH", recv_exact(sock, 4))
            prime_bytes = recv_exact(sock, key_len)
            peer_bytes = recv_exact(sock, key_len)
            prime = int.from_bytes(prime_bytes, "big")
            peer = int.from_bytes(peer_bytes, "big")
            if not (1 < peer < prime - 1):
                raise SystemExit("invalid server public key")
            print(f"dh generator={generator} key_len={key_len}", flush=True)

            private = secrets.randbelow(prime - 3) + 2
            public = pow(generator, private, prime).to_bytes(key_len, "big")
            shared = pow(peer, private, prime).to_bytes(key_len, "big")
            key = hashlib.md5(shared).digest()

            credentials = bytearray(secrets.token_bytes(128))
            for offset, field in ((0, args.user), (64, password)):
                raw = field.encode("utf-8")
                credentials[offset:offset + len(raw)] = raw
                credentials[offset + len(raw)] = 0

            sock.sendall(aes128_ecb_encrypt(key, bytes(credentials)) + public)
            (result,) = struct.unpack(">I", recv_exact(sock, 4))
            print(f"auth_result={result}", flush=True)
            if result != 0:
                return 2

            # ClientInit: shared + extended ServerInit, no session-select.
            sock.sendall(b"\x81")
            sock.settimeout(15)
            try:
                server_init = read_server_init(sock)
            except (socket.timeout, ConnectionError, OSError, RuntimeError) as exc:
                print(f"server_init_error={exc}", flush=True)
                return 3
            print(f"server_init_bytes={len(server_init)}", flush=True)

            if args.ready_file:
                write_ready_marker(args.ready_file)
                ready_written = True

            deadline = time.monotonic() + args.hold if args.hold > 0 else None
            sock.settimeout(0.25)
            total = 0
            while deadline is None or time.monotonic() < deadline:
                if args.parent_pid and not parent_alive(args.parent_pid):
                    print("parent_gone", flush=True)
                    break
                try:
                    chunk = sock.recv(65536)
                    if not chunk:
                        print("server_closed_during_hold", flush=True)
                        break
                    total += len(chunk)
                except socket.timeout:
                    pass
                except OSError as exc:
                    print(f"recv_error={exc}", flush=True)
                    break
            print(f"hold_done extra_bytes={total}", flush=True)
        return 0
    finally:
        if ready_written and args.ready_file:
            remove_ready_marker(args.ready_file)


if __name__ == "__main__":
    sys.exit(main())
