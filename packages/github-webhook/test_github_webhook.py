"""HTTP receiver tests for github-webhook."""

from __future__ import annotations

import hashlib
import hmac
import http.client
import importlib.util
import json
import os
import socket
import stat
import tempfile
import threading
import time
import unittest
from pathlib import Path
from typing import Any

SECRET = "test-webhook-secret"
OWNER = "smores56"


def _load_module() -> Any:
    path = os.environ.get("GITHUB_WEBHOOK_PY") or str(Path(__file__).with_name("github_webhook.py"))
    spec = importlib.util.spec_from_file_location("github_webhook", path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"cannot load {path}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _signature(body: bytes, secret: str = SECRET) -> str:
    return "sha256=" + hmac.new(secret.encode(), body, hashlib.sha256).hexdigest()


class WebhookCase(unittest.TestCase):
    maxDiff = None

    def setUp(self) -> None:
        self.module = _load_module()
        self.tmp = tempfile.TemporaryDirectory(prefix="github-webhook-test-")
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.spool = self.root / "triggers"
        self.spool.mkdir()
        self.logs: list[str] = []
        self.server = self.module.create_server(
            "127.0.0.1",
            0,
            self.spool,
            SECRET,
            log=self.logs.append,
        )
        self.thread = threading.Thread(
            target=self.server.serve_forever,
            kwargs={"poll_interval": 0.01},
            daemon=True,
        )
        self.thread.start()
        self.addCleanup(self._stop_server, self.server, self.thread)
        self.port = self.server.server_address[1]

    def _stop_server(self, server: Any, thread: threading.Thread) -> None:
        server.shutdown()
        server.server_close()
        thread.join(timeout=5)

    def _request(
        self,
        method: str,
        path: str,
        body: bytes = b"",
        headers: dict[str, str] | None = None,
        *,
        port: int | None = None,
        content_length: bool = True,
    ) -> tuple[int, bytes]:
        conn = http.client.HTTPConnection("127.0.0.1", port or self.port, timeout=5)
        try:
            if content_length:
                conn.request(method, path, body=body, headers=headers or {})
            else:
                conn.putrequest(method, path)
                for key, value in (headers or {}).items():
                    conn.putheader(key, value)
                conn.endheaders()
                if body:
                    conn.send(body)
            response = conn.getresponse()
            return response.status, response.read()
        finally:
            conn.close()

    def _push_payload(
        self,
        repo: str = "homelab-nix",
        owner: str = OWNER,
        ref: str = "refs/heads/main",
        after: str = "a" * 40,
        full_name: str | None = None,
    ) -> dict[str, Any]:
        return {
            "ref": ref,
            "after": after,
            "repository": {
                "name": repo,
                "full_name": full_name if full_name is not None else f"{owner}/{repo}",
                "owner": {"login": owner},
            },
        }

    def _post(
        self,
        payload: dict[str, Any] | bytes,
        *,
        event: str = "push",
        signature: str | None = None,
        delivery: str | None = "delivery-123",
        extra_headers: dict[str, str] | None = None,
        port: int | None = None,
    ) -> tuple[int, bytes]:
        body = payload if isinstance(payload, bytes) else json.dumps(payload).encode()
        headers = {
            "Content-Type": "application/json",
            "X-GitHub-Event": event,
        }
        if delivery is not None:
            headers["X-GitHub-Delivery"] = delivery
        if signature is None:
            signature = _signature(body)
        if signature:
            headers["X-Hub-Signature-256"] = signature
        if extra_headers:
            headers.update(extra_headers)
        return self._request("POST", "/", body, headers, port=port)

    def _trigger_files(self) -> list[Path]:
        return sorted(self.spool.iterdir())

    def _assert_empty_spool(self) -> None:
        self.assertEqual(self._trigger_files(), [])
        self.assertEqual(list(self.root.rglob("*.json")), [])

    def test_valid_push_writes_one_atomic_trigger_without_leaking_secrets(self) -> None:
        body_payload = self._push_payload(repo="my.repo_1")
        status, _ = self._post(body_payload)
        self.assertEqual(status, 202)

        files = self._trigger_files()
        self.assertEqual(len(files), 1)
        trigger = files[0]
        self.assertEqual(trigger.suffix, ".json")
        self.assertFalse(trigger.name.startswith("."))
        self.assertEqual(stat.S_IMODE(trigger.stat().st_mode), 0o640)
        record = json.loads(trigger.read_text(encoding="utf-8"))
        self.assertEqual(
            record,
            {
                "repo": "my.repo_1",
                "ref": "refs/heads/main",
                "after": "a" * 40,
                "delivery": "delivery-123",
            },
        )

        body = json.dumps(body_payload).encode()
        signature = _signature(body)
        combined_logs = "\n".join(self.logs)
        self.assertNotIn(SECRET, combined_logs)
        self.assertNotIn(signature, combined_logs)

    def test_valid_push_without_delivery_header_writes_optional_delivery_absent(self) -> None:
        status, _ = self._post(self._push_payload(), delivery=None)
        self.assertEqual(status, 202)
        files = self._trigger_files()
        self.assertEqual(len(files), 1)
        record = json.loads(files[0].read_text(encoding="utf-8"))
        self.assertNotIn("delivery", record)

    def test_push_default_branch_is_carried_when_validated(self) -> None:
        payload = self._push_payload()
        payload["repository"]["default_branch"] = "trunk/release"
        status, _ = self._post(payload)
        self.assertEqual(status, 202)
        record = json.loads(self._trigger_files()[0].read_text(encoding="utf-8"))
        self.assertEqual(record["default_branch"], "trunk/release")

        invalid = self._push_payload()
        invalid["repository"]["default_branch"] = "../escape"
        before = len(self._trigger_files())
        status, _ = self._post(invalid)
        self.assertEqual(status, 400)
        self.assertEqual(len(self._trigger_files()), before)

    def test_missing_and_invalid_signatures_have_no_side_effects(self) -> None:
        body = json.dumps(self._push_payload()).encode()
        cases = [
            "",
            "sha256=" + "0" * 64,
            "sha256=not-a-digest",
            _signature(body, "wrong-secret"),
            _signature(body + b" "),
        ]
        for signature in cases:
            with self.subTest(signature=signature):
                headers = {
                    "Content-Type": "application/json",
                    "X-GitHub-Event": "push",
                    "X-GitHub-Delivery": "delivery-bad",
                }
                if signature:
                    headers["X-Hub-Signature-256"] = signature
                status, _ = self._request("POST", "/", body, headers)
                self.assertEqual(status, 401)
        self._assert_empty_spool()
        combined_logs = "\n".join(self.logs)
        self.assertNotIn(SECRET, combined_logs)
        self.assertNotIn("sha256=", combined_logs)

    def test_ping_is_accepted_without_a_trigger(self) -> None:
        status, _ = self._post({"zen": "Keep it logically awesome."}, event="ping")
        self.assertEqual(status, 200)
        self._assert_empty_spool()

    def test_ping_requires_a_valid_signature(self) -> None:
        status, _ = self._post({"zen": "unsigned"}, event="ping", signature="")
        self.assertEqual(status, 401)
        status, _ = self._post({"zen": "wrong"}, event="ping", signature="sha256=" + "0" * 64)
        self.assertEqual(status, 401)
        self._assert_empty_spool()

    def test_non_ascii_signature_is_rejected_cleanly(self) -> None:
        body = json.dumps(self._push_payload()).encode()
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        try:
            conn.putrequest("POST", "/")
            conn.putheader("Content-Type", "application/json")
            conn.putheader("Content-Length", str(len(body)))
            conn.putheader("X-GitHub-Event", "push")
            conn.putheader("X-Hub-Signature-256", "sha256=\xe9")
            conn.endheaders()
            conn.send(body)
            response = conn.getresponse()
            self.assertEqual(response.status, 401)
            response.read()
        finally:
            conn.close()
        self._assert_empty_spool()

    def test_non_push_events_are_ignored_without_a_trigger(self) -> None:
        for event in ("issues", "pull_request", "release", ""):
            with self.subTest(event=event):
                status, _ = self._post(self._push_payload(), event=event)
                self.assertEqual(status, 202)
        self._assert_empty_spool()

    def test_foreign_owner_and_inconsistent_repository_are_rejected(self) -> None:
        foreign = self._push_payload(owner="someoneelse")
        status, _ = self._post(foreign)
        self.assertEqual(status, 403)

        inconsistent = self._push_payload(full_name="someoneelse/homelab-nix")
        status, _ = self._post(inconsistent)
        self.assertEqual(status, 400)

        missing_owner = self._push_payload()
        del missing_owner["repository"]["owner"]
        status, _ = self._post(missing_owner)
        self.assertEqual(status, 400)

        self._assert_empty_spool()

    def test_invalid_repo_ref_and_sha_are_rejected_without_traversal_or_writes(self) -> None:
        invalid_payloads = [
            self._push_payload(repo="../evil", full_name=f"{OWNER}/../evil"),
            self._push_payload(repo="..", full_name=f"{OWNER}/.."),
            self._push_payload(repo="repo/sub", full_name=f"{OWNER}/repo/sub"),
            self._push_payload(repo=".hidden"),
            self._push_payload(repo="a" * 101),
            self._push_payload(ref="refs/heads/../../etc/passwd"),
            self._push_payload(ref="refs/heads/main\n"),
            self._push_payload(ref="main"),
            self._push_payload(ref="refs/heads/.hidden"),
            self._push_payload(ref="refs/heads/main.lock"),
            self._push_payload(ref="refs/heads/a b"),
            self._push_payload(ref="refs/heads/a@{b"),
            self._push_payload(ref="refs/heads/a~b"),
            self._push_payload(ref="refs//heads/main"),
            self._push_payload(ref="refs/heads/main/"),
            self._push_payload(after="not-a-sha"),
            self._push_payload(after="a" * 39),
            self._push_payload(after="a" * 41),
        ]
        for payload in invalid_payloads:
            with self.subTest(payload=payload):
                status, _ = self._post(payload)
                self.assertEqual(status, 400)
        self._assert_empty_spool()

    def test_legitimate_git_ref_characters_are_accepted(self) -> None:
        for index, ref in enumerate(
            [
                "refs/heads/fix/#42",
                "refs/heads/release@2",
                "refs/heads/feature/über",
                "refs/tags/v1.0.0",
            ]
        ):
            with self.subTest(ref=ref):
                status, _ = self._post(self._push_payload(ref=ref))
                self.assertEqual(status, 202)
                self.assertEqual(len(self._trigger_files()), index + 1)
        self.assertEqual(
            [json.loads(path.read_text(encoding="utf-8"))["ref"] for path in self._trigger_files()],
            [
                "refs/heads/fix/#42",
                "refs/heads/release@2",
                "refs/heads/feature/über",
                "refs/tags/v1.0.0",
            ],
        )

    def test_malformed_json_and_wrong_method_or_path_have_no_side_effects(self) -> None:
        status, _ = self._post(b"{not json")
        self.assertEqual(status, 400)

        status, _ = self._post(b"[" * 2000)
        self.assertEqual(status, 400)

        status, _ = self._request("GET", "/")
        self.assertEqual(status, 405)

        body = json.dumps(self._push_payload()).encode()
        headers = {
            "Content-Type": "application/json",
            "X-GitHub-Event": "push",
            "X-Hub-Signature-256": _signature(body),
        }
        status, _ = self._request("POST", "/other", body, headers)
        self.assertEqual(status, 404)

        self._assert_empty_spool()

    def test_oversized_or_unbounded_body_is_rejected(self) -> None:
        limited = self.module.create_server(
            "127.0.0.1",
            0,
            self.spool,
            SECRET,
            log=self.logs.append,
            max_body_bytes=64,
        )
        thread = threading.Thread(
            target=limited.serve_forever,
            kwargs={"poll_interval": 0.01},
            daemon=True,
        )
        thread.start()
        self.addCleanup(self._stop_server, limited, thread)
        port = limited.server_address[1]
        payload = self._push_payload(repo="x" * 80)
        body = json.dumps(payload).encode()
        self.assertGreater(len(body), 64)
        status, _ = self._post(payload, port=port, signature=_signature(body))
        self.assertEqual(status, 413)

        headers = {
            "Content-Type": "application/json",
            "X-GitHub-Event": "push",
            "X-Hub-Signature-256": _signature(body),
        }
        status, _ = self._request("POST", "/", body, headers, content_length=False)
        self.assertEqual(status, 411)
        self._assert_empty_spool()

    def test_malformed_content_length_and_incomplete_body_are_rejected(self) -> None:
        body = json.dumps(self._push_payload()).encode()
        signature = _signature(body)
        for length in ("abc", "-1"):
            with self.subTest(length=length):
                conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
                try:
                    conn.putrequest("POST", "/")
                    conn.putheader("Content-Type", "application/json")
                    conn.putheader("Content-Length", length)
                    conn.putheader("X-GitHub-Event", "push")
                    conn.putheader("X-Hub-Signature-256", signature)
                    conn.endheaders()
                    response = conn.getresponse()
                    self.assertEqual(response.status, 400)
                    response.read()
                finally:
                    conn.close()

        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        try:
            conn.putrequest("POST", "/")
            conn.putheader("Content-Type", "application/json")
            conn.putheader("Content-Length", str(len(body) + 10))
            conn.putheader("X-GitHub-Event", "push")
            conn.putheader("X-Hub-Signature-256", signature)
            conn.endheaders()
            conn.send(body)
            conn.sock.shutdown(socket.SHUT_WR)
            response = conn.getresponse()
            self.assertEqual(response.status, 400)
            response.read()
        finally:
            conn.close()
        self._assert_empty_spool()

    def test_request_deadline_bounds_slow_body(self) -> None:
        limited = self.module.create_server(
            "127.0.0.1",
            0,
            self.spool,
            SECRET,
            log=self.logs.append,
            request_deadline=0.3,
        )
        thread = threading.Thread(
            target=limited.serve_forever,
            kwargs={"poll_interval": 0.01},
            daemon=True,
        )
        thread.start()
        self.addCleanup(self._stop_server, limited, thread)
        body = json.dumps(self._push_payload()).encode()
        conn = http.client.HTTPConnection(
            "127.0.0.1", limited.server_address[1], timeout=3
        )
        try:
            conn.putrequest("POST", "/")
            conn.putheader("Content-Type", "application/json")
            conn.putheader("Content-Length", str(len(body)))
            conn.putheader("X-GitHub-Event", "push")
            conn.putheader("X-Hub-Signature-256", _signature(body))
            conn.endheaders()
            conn.send(b"{")
            started = time.monotonic()
            response = conn.getresponse()
            elapsed = time.monotonic() - started
            self.assertEqual(response.status, 408)
            self.assertLess(elapsed, 2.5)
            response.read()
        finally:
            conn.close()
        self._assert_empty_spool()
        status, _ = self._post(self._push_payload(), port=limited.server_address[1])
        self.assertEqual(status, 202)
        self.assertEqual(len(self._trigger_files()), 1)

    def test_concurrency_limit_rejects_excess_requests(self) -> None:
        limited = self.module.create_server(
            "127.0.0.1",
            0,
            self.spool,
            SECRET,
            log=self.logs.append,
            request_deadline=2,
            max_concurrent_requests=1,
        )
        thread = threading.Thread(
            target=limited.serve_forever,
            kwargs={"poll_interval": 0.01},
            daemon=True,
        )
        thread.start()
        self.addCleanup(self._stop_server, limited, thread)
        port = limited.server_address[1]
        body = json.dumps(self._push_payload()).encode()
        slow = socket.create_connection(("127.0.0.1", port), timeout=5)
        try:
            slow.sendall(
                (
                    "POST / HTTP/1.0\r\n"
                    "Host: localhost\r\n"
                    "Content-Type: application/json\r\n"
                    f"Content-Length: {len(body)}\r\n"
                    "X-GitHub-Event: push\r\n"
                    f"X-Hub-Signature-256: {_signature(body)}\r\n"
                    "\r\n"
                ).encode()
            )
            time.sleep(0.2)
            status, _ = self._post(self._push_payload(), port=port)
            self.assertEqual(status, 503)
        finally:
            slow.close()
        self._assert_empty_spool()

    def test_unwritable_spool_returns_500_without_partial_files(self) -> None:
        locked = self.root / "locked-spool"
        locked.mkdir()
        locked.chmod(0o500)
        self.addCleanup(locked.chmod, 0o700)
        server = self.module.create_server(
            "127.0.0.1",
            0,
            locked,
            SECRET,
            log=self.logs.append,
            max_body_bytes=64 * 1024,
        )
        thread = threading.Thread(
            target=server.serve_forever,
            kwargs={"poll_interval": 0.01},
            daemon=True,
        )
        thread.start()
        self.addCleanup(self._stop_server, server, thread)
        if os.geteuid() == 0:
            self.skipTest("permission test is not meaningful as root")
        status, _ = self._post(self._push_payload(), port=server.server_address[1])
        self.assertEqual(status, 500)
        self.assertEqual(list(locked.iterdir()), [])

    def test_missing_spool_directory_refuses_to_write(self) -> None:
        missing = self.root / "absent-spool"
        server = self.module.create_server(
            "127.0.0.1",
            0,
            missing,
            SECRET,
            log=self.logs.append,
        )
        thread = threading.Thread(
            target=server.serve_forever,
            kwargs={"poll_interval": 0.01},
            daemon=True,
        )
        thread.start()
        self.addCleanup(self._stop_server, server, thread)
        status, _ = self._post(self._push_payload(), port=server.server_address[1])
        self.assertEqual(status, 503)
        self.assertFalse(missing.exists())

    def test_load_secret_fails_closed_without_credential(self) -> None:
        secret_file = self.root / "GITHUB_WEBHOOK_SECRET"
        with self.assertRaises(RuntimeError):
            self.module.load_secret({"CREDENTIALS_DIRECTORY": str(self.root)})
        secret_file.write_text("", encoding="utf-8")
        with self.assertRaises(RuntimeError):
            self.module.load_secret({"CREDENTIALS_DIRECTORY": str(self.root)})
        secret_file.write_text(SECRET + "\n", encoding="utf-8")
        self.assertEqual(self.module.load_secret({"CREDENTIALS_DIRECTORY": str(self.root)}), SECRET)


if __name__ == "__main__":
    unittest.main()
