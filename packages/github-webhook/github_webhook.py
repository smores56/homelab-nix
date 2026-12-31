#!/usr/bin/env python3
"""GitHub-only push webhook receiver for the smortress mirror sync.

The receiver verifies GitHub's HMAC signature over the raw request body,
accepts only push events for smores56 repositories, and drops a narrow trigger
record into the host-shared spool. It never holds the GitHub PAT and never
writes the mirror.
"""

from __future__ import annotations

import hashlib
import hmac
import json
import os
import re
import secrets
import select
import socket
import sys
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Callable, Mapping

OWNER = "smores56"
DEFAULT_LISTEN = "0.0.0.0"
DEFAULT_PORT = 18021
DEFAULT_SPOOL = "/var/lib/state/github-webhook/triggers"
DEFAULT_SECRET_CREDENTIAL = "GITHUB_WEBHOOK_SECRET"
# GitHub's nominal webhook payload limit is much larger, but push deliveries
# in this homelab are small; keep the pre-auth allocation bounded well below
# the guest's memory.
MAX_BODY_BYTES = 5 * 1024 * 1024
MAX_CONCURRENT_REQUESTS = 8
REQUEST_DEADLINE_SECONDS = 10
_READ_CHUNK = 65536

_REPO_RE = re.compile(r"\A[A-Za-z0-9][A-Za-z0-9._-]{0,99}\Z")
_SHA_RE = re.compile(r"\A[0-9a-f]{40}\Z")
_DELIVERY_RE = re.compile(r"\A[A-Za-z0-9._:-]{1,128}\Z")
_FORBIDDEN_REF_CHARS = frozenset(" ~^:?*[\\")


def _default_log(message: str) -> None:
    print(message, file=sys.stderr, flush=True)


def is_repo_name(value: object) -> bool:
    return isinstance(value, str) and ".." not in value and _REPO_RE.fullmatch(value) is not None


def is_safe_ref(value: object) -> bool:
    """Accept git's legal full ref names while rejecting path/control abuse."""
    if not isinstance(value, str) or not value or len(value) > 1024:
        return False
    if not value.startswith("refs/") or value == "@" or value.endswith("."):
        return False
    if ".." in value or "@{" in value or "//" in value:
        return False
    if any(ord(char) < 0x20 or ord(char) == 0x7F for char in value):
        return False
    if any(char in _FORBIDDEN_REF_CHARS for char in value):
        return False
    parts = value.split("/")
    if len(parts) < 2 or any(
        not part or part.startswith(".") or part.endswith(".lock") for part in parts
    ):
        return False
    return True


def is_sha(value: object) -> bool:
    return isinstance(value, str) and _SHA_RE.fullmatch(value) is not None


def load_secret(env: Mapping[str, str] | None = None) -> str:
    env = os.environ if env is None else env
    credentials = env.get("CREDENTIALS_DIRECTORY")
    if not credentials:
        raise RuntimeError("GITHUB_WEBHOOK_SECRET credential directory is not set")
    secret_file = os.path.join(credentials, DEFAULT_SECRET_CREDENTIAL)
    try:
        with open(secret_file, encoding="utf-8", errors="strict", newline="") as handle:
            data = handle.read()
    except OSError as error:
        raise RuntimeError(f"cannot read webhook secret credential: {error.strerror or error}") from error
    secret = data.rstrip("\r\n")
    if not secret or "\n" in secret or "\r" in secret:
        raise RuntimeError("webhook secret credential is empty or malformed")
    return secret


def _verify_signature(secret: str, body: bytes, signature: str) -> bool:
    expected = ("sha256=" + hmac.new(secret.encode("utf-8"), body, hashlib.sha256).hexdigest()).encode(
        "ascii"
    )
    try:
        provided = signature.strip().encode("ascii")
    except UnicodeEncodeError:
        return False
    return hmac.compare_digest(expected, provided)


def _write_trigger(spool: str, record: dict[str, object]) -> None:
    if not os.path.isdir(spool):
        raise FileNotFoundError(spool)
    final_name = f"{time.time_ns()}-{secrets.token_hex(8)}.json"
    final_path = os.path.join(spool, final_name)
    temp_path = os.path.join(spool, f".tmp-{uuid.uuid4().hex}")
    data = (json.dumps(record, sort_keys=True, separators=(",", ":")) + "\n").encode("utf-8")
    fd = os.open(temp_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o640)
    try:
        os.fchmod(fd, 0o640)
        with os.fdopen(fd, "wb", closefd=True) as handle:
            handle.write(data)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temp_path, final_path)
    except BaseException:
        try:
            os.unlink(temp_path)
        except FileNotFoundError:
            pass
        raise


class _DeadlineReader:
    """Binary reader enforcing one absolute deadline across headers and body."""

    def __init__(self, sock: socket.socket, deadline: float) -> None:
        self._sock = sock
        self._deadline = deadline
        self._buffer = bytearray()
        self._eof = False

    def _recv(self) -> bytes:
        if self._eof:
            return b""
        remaining = self._deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError("request deadline exceeded")
        readable, _, _ = select.select([self._sock], [], [], remaining)
        if not readable:
            raise TimeoutError("request deadline exceeded")
        chunk = self._sock.recv(_READ_CHUNK)
        if not chunk:
            self._eof = True
        return chunk

    def readline(self, size: int = -1) -> bytes:
        limit = _READ_CHUNK if size is None or size < 0 else size
        while True:
            newline = self._buffer.find(b"\n")
            if newline >= 0:
                end = min(newline + 1, limit)
                data = bytes(self._buffer[:end])
                del self._buffer[:end]
                return data
            if len(self._buffer) >= limit:
                data = bytes(self._buffer[:limit])
                del self._buffer[:limit]
                return data
            chunk = self._recv()
            if not chunk:
                data = bytes(self._buffer[:limit])
                self._buffer.clear()
                return data
            self._buffer.extend(chunk)

    def read(self, size: int = -1) -> bytes:
        if size is None or size < 0:
            data = bytearray(self._buffer)
            self._buffer.clear()
            while not self._eof:
                data.extend(self._recv())
            return bytes(data)
        while len(self._buffer) < size and not self._eof:
            self._buffer.extend(self._recv())
        data = bytes(self._buffer[:size])
        del self._buffer[:size]
        return data

    def close(self) -> None:
        pass


class WebhookHandler(BaseHTTPRequestHandler):
    server_version = "github-webhook/1"
    sys_version = ""
    timeout = REQUEST_DEADLINE_SECONDS

    def setup(self) -> None:
        super().setup()
        self.connection.settimeout(self.server.request_deadline)
        self._deadline = time.monotonic() + self.server.request_deadline
        self._base_rfile = self.rfile
        self.rfile = _DeadlineReader(self.connection, self._deadline)

    def finish(self) -> None:
        try:
            if hasattr(self, "_base_rfile"):
                self._base_rfile.close()
        finally:
            super().finish()

    def log_message(self, format: str, *args: object) -> None:
        self.server.log_fn(format % args)

    def _respond(self, status: int, text: str = "", *, allow: bool = False) -> None:
        body = text.encode("utf-8")
        try:
            self.send_response(status)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            if allow:
                self.send_header("Allow", "POST")
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(body)
        except OSError:
            pass

    def _method_not_allowed(self) -> None:
        self._respond(405, "method not allowed\n", allow=True)

    do_GET = _method_not_allowed
    do_HEAD = _method_not_allowed
    do_PUT = _method_not_allowed
    do_DELETE = _method_not_allowed
    do_PATCH = _method_not_allowed
    do_OPTIONS = _method_not_allowed

    def do_POST(self) -> None:
        if self.path != "/":
            self._respond(404, "not found\n")
            return

        signature = self.headers.get("X-Hub-Signature-256")
        if not signature:
            self._respond(401, "missing signature\n")
            return

        content_length = self.headers.get("Content-Length")
        if content_length is None:
            self._respond(411, "length required\n")
            return
        try:
            length = int(content_length, 10)
        except ValueError:
            self._respond(400, "bad content length\n")
            return
        if length < 0:
            self._respond(400, "bad content length\n")
            return
        if length > self.server.max_body_bytes:
            self.close_connection = True
            self._respond(413, "payload too large\n")
            return

        try:
            body = self.rfile.read(length)
        except TimeoutError:
            self.close_connection = True
            self._respond(408, "request timeout\n")
            return
        except OSError:
            self._respond(400, "bad request body\n")
            return
        if len(body) != length:
            self._respond(400, "incomplete request body\n")
            return

        if not _verify_signature(self.server.secret, body, signature):
            self._respond(401, "invalid signature\n")
            return

        event = self.headers.get("X-GitHub-Event", "")
        if event == "ping":
            self._respond(200, "pong\n")
            return
        if event != "push":
            self._respond(202, "ignored\n")
            return

        try:
            payload = json.loads(body.decode("utf-8"))
        except (UnicodeDecodeError, ValueError, RecursionError):
            self._respond(400, "invalid json\n")
            return
        if not isinstance(payload, dict):
            self._respond(400, "invalid payload\n")
            return

        repository = payload.get("repository")
        if not isinstance(repository, dict):
            self._respond(400, "invalid repository\n")
            return
        owner = repository.get("owner")
        if not isinstance(owner, dict) or not isinstance(owner.get("login"), str):
            self._respond(400, "invalid repository owner\n")
            return
        if owner["login"] != OWNER:
            self._respond(403, "foreign repository owner\n")
            return

        repo = repository.get("name")
        if not is_repo_name(repo):
            self._respond(400, "invalid repository name\n")
            return
        full_name = repository.get("full_name")
        if full_name != f"{OWNER}/{repo}":
            self._respond(400, "invalid repository full name\n")
            return
        ref = payload.get("ref")
        after = payload.get("after")
        if not is_safe_ref(ref) or not is_sha(after):
            self._respond(400, "invalid push ref or sha\n")
            return

        record: dict[str, object] = {
            "repo": repo,
            "ref": ref,
            "after": after,
        }
        default_branch = repository.get("default_branch")
        if default_branch is not None:
            if not isinstance(default_branch, str) or not is_safe_ref(f"refs/heads/{default_branch}"):
                self._respond(400, "invalid default branch\n")
                return
            record["default_branch"] = default_branch
        delivery = self.headers.get("X-GitHub-Delivery")
        if delivery and _DELIVERY_RE.fullmatch(delivery):
            record["delivery"] = delivery

        try:
            _write_trigger(self.server.spool, record)
        except FileNotFoundError:
            self._respond(503, "trigger spool unavailable\n")
            return
        except OSError as error:
            self.server.log_fn(f"github-webhook: failed to write trigger: {error.strerror or error}")
            self._respond(500, "trigger write failed\n")
            return
        self._respond(202, "accepted\n")


class WebhookServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True
    request_queue_size = MAX_CONCURRENT_REQUESTS

    spool: str
    secret: str
    max_body_bytes: int
    request_deadline: float
    log_fn: Callable[[str], None]
    request_slots: threading.BoundedSemaphore

    def process_request(self, request: socket.socket, client_address: tuple[str, int]) -> None:
        if not self.request_slots.acquire(blocking=False):
            try:
                request.sendall(
                    b"HTTP/1.0 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                )
            except OSError:
                pass
            finally:
                self.shutdown_request(request)
            return
        try:
            super().process_request(request, client_address)
        except BaseException:
            self.request_slots.release()
            try:
                self.shutdown_request(request)
            except OSError:
                pass
            raise

    def process_request_thread(self, request: socket.socket, client_address: tuple[str, int]) -> None:
        try:
            super().process_request_thread(request, client_address)
        finally:
            self.request_slots.release()


def create_server(
    host: str,
    port: int,
    spool: str | os.PathLike[str],
    secret: str,
    *,
    log: Callable[[str], None] | None = None,
    max_body_bytes: int = MAX_BODY_BYTES,
    request_deadline: float = REQUEST_DEADLINE_SECONDS,
    max_concurrent_requests: int = MAX_CONCURRENT_REQUESTS,
) -> WebhookServer:
    if not secret:
        raise ValueError("webhook secret is empty")
    if max_body_bytes <= 0 or request_deadline <= 0 or max_concurrent_requests <= 0:
        raise ValueError("server bounds must be positive")
    server = WebhookServer((host, port), WebhookHandler)
    server.spool = os.fspath(spool)
    server.secret = secret
    server.max_body_bytes = max_body_bytes
    server.request_deadline = request_deadline
    server.log_fn = log or _default_log
    server.request_slots = threading.BoundedSemaphore(max_concurrent_requests)
    return server


def main() -> int:
    try:
        secret = load_secret()
    except RuntimeError as error:
        print(f"github-webhook: {error}", file=sys.stderr)
        return 1
    host = os.environ.get("GITHUB_WEBHOOK_LISTEN", DEFAULT_LISTEN)
    try:
        port = int(os.environ.get("GITHUB_WEBHOOK_PORT", str(DEFAULT_PORT)), 10)
    except ValueError:
        print("github-webhook: GITHUB_WEBHOOK_PORT is not a valid port", file=sys.stderr)
        return 2
    if not 0 < port < 65536:
        print("github-webhook: GITHUB_WEBHOOK_PORT is out of range", file=sys.stderr)
        return 2
    spool = os.environ.get("GITHUB_WEBHOOK_SPOOL", DEFAULT_SPOOL)
    if not os.path.isdir(spool):
        print(f"github-webhook: trigger spool {spool} is not a directory", file=sys.stderr)
        return 1
    try:
        server = create_server(host, port, spool, secret)
    except OSError as error:
        print(f"github-webhook: cannot bind {host}:{port}: {error}", file=sys.stderr)
        return 1
    server.log_fn(f"github-webhook: listening on {host}:{port} spool={spool}")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
