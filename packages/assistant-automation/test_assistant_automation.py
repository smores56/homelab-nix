from __future__ import annotations

import importlib.util
import os
import unittest
from pathlib import Path

SCRIPT = Path(os.environ["ASSISTANT_AUTOMATION_PY"])
spec = importlib.util.spec_from_file_location("assistant_automation", SCRIPT)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

HOME = "/var/lib/state/agent/local"
EXPECTED_PROMPT = (
    "Review the local sources mounted for this assistant (email and calendar "
    "under /var/lib/state/agent/local, plus /srv/files, /srv/finance, "
    "/srv/history and /srv/sdlc) for the weekly assistant briefing. Write the "
    "briefing as a dated Markdown note under /srv/files/notes/weekly-briefings/ "
    "and keep it concise and actionable."
)
EXPECTED_TRIGGER = {"type": "cron", "cron": "0 8 * * 1", "tz": "America/New_York"}


class FakeRequest:
    def __init__(self, session_location: str = HOME, automations=None, fail_create=False):
        self.session_location = session_location
        self.automations = [
            dict(item) if isinstance(item, dict) else item
            for item in (automations or [])
        ]
        self.calls = []
        self.next_id = 1
        self.fail_create = fail_create

    def _find(self, automation_id):
        for item in self.automations:
            if item.get("id") == automation_id:
                return item
        raise AssertionError(f"unknown automation {automation_id}")

    def __call__(self, method: str, path: str, data=None):
        self.calls.append((method, path, data))
        if method == "POST" and path == "/api/session":
            return {
                "data": {
                    "id": module.SESSION_ID,
                    "location": {"directory": self.session_location},
                }
            }
        if method == "POST" and path == f"/api/session/{module.SESSION_ID}/move":
            self.session_location = data["directory"]
            return {
                "data": {
                    "id": module.SESSION_ID,
                    "location": {"directory": self.session_location},
                }
            }
        if method == "GET" and path == "/api/experimental/automation":
            return {"data": list(self.automations)}
        if method == "POST" and path == "/api/experimental/automation":
            if self.fail_create:
                raise RuntimeError("create failed")
            created = {
                "id": f"aut_new_{self.next_id}",
                "status": "active",
                **data,
            }
            self.next_id += 1
            self.automations.append(created)
            return {"data": created}
        if method == "PATCH" and path.startswith("/api/experimental/automation/"):
            automation_id = path.rsplit("/", 1)[1]
            item = self._find(automation_id)
            for key, value in data.items():
                if key == "expires" and value is False:
                    item.pop("expires", None)
                else:
                    item[key] = value
            return {"data": item}
        if method == "POST" and path.endswith("/resume"):
            automation_id = path.rsplit("/", 2)[1]
            item = self._find(automation_id)
            item["status"] = "active"
            return {"data": item}
        if method == "DELETE" and path.startswith("/api/experimental/automation/"):
            automation_id = path.rsplit("/", 1)[1]
            self.automations = [
                item for item in self.automations if item.get("id") != automation_id
            ]
            return None
        raise AssertionError(f"unexpected request {method} {path}")


def current_automation(automation_id: str = "aut_ok", **overrides):
    item = {
        "id": automation_id,
        "status": "active",
        **module.desired_automation(HOME),
    }
    item.update(overrides)
    return item


class ReconcileTests(unittest.TestCase):
    def test_creates_missing_automation(self):
        request = FakeRequest()
        self.assertEqual(module.reconcile(request, HOME), "created")
        self.assertEqual(request.automations[0]["directory"], HOME)
        self.assertEqual(request.automations[0]["trigger"], EXPECTED_TRIGGER)
        self.assertEqual(
            request.automations[0]["action"]["prompt"], EXPECTED_PROMPT
        )
        self.assertFalse(any(path.endswith("/move") for _, path, _ in request.calls))

    def test_replaces_legacy_automation_without_gap_and_moves_session(self):
        old = current_automation(
            "aut_old",
            directory="/opt/data",
            action={
                "type": "prompt",
                "prompt": "old prompt",
                "to": {"session": module.SESSION_ID},
            },
        )
        request = FakeRequest(session_location="/opt/data", automations=[old])
        self.assertEqual(module.reconcile(request, HOME), "updated")
        moves = [c for c in request.calls if c[1].endswith("/move")]
        self.assertEqual(
            moves,
            [("POST", f"/api/session/{module.SESSION_ID}/move", {"directory": HOME})],
        )
        creates = [
            i
            for i, (method, path, _) in enumerate(request.calls)
            if method == "POST" and path == "/api/experimental/automation"
        ]
        deletes = [
            i
            for i, (method, path, _) in enumerate(request.calls)
            if method == "DELETE" and path.startswith("/api/experimental/automation/")
        ]
        self.assertEqual(len(creates), 1)
        self.assertEqual(len(deletes), 1)
        self.assertLess(creates[0], deletes[0])
        self.assertEqual(len(request.automations), 1)
        final = request.automations[0]
        self.assertEqual(final["name"], module.AUTOMATION_NAME)
        self.assertEqual(final["directory"], HOME)
        self.assertEqual(final["trigger"], EXPECTED_TRIGGER)
        self.assertEqual(final["action"]["prompt"], EXPECTED_PROMPT)
        self.assertEqual(final["status"], "active")

    def test_patches_matching_directory_in_place(self):
        old = current_automation(
            "aut_keep",
            trigger={"type": "cron", "cron": "0 9 * * 1", "tz": "America/New_York"},
            action={
                "type": "prompt",
                "prompt": "old prompt",
                "to": {"session": module.SESSION_ID},
            },
        )
        request = FakeRequest(automations=[old])
        self.assertEqual(module.reconcile(request, HOME), "updated")
        self.assertFalse(any(method == "DELETE" for method, _, _ in request.calls))
        self.assertFalse(
            any(
                method == "POST" and path == "/api/experimental/automation"
                for method, path, _ in request.calls
            )
        )
        self.assertTrue(
            any(method == "PATCH" for method, path, _ in request.calls if path.endswith("/aut_keep"))
        )
        self.assertEqual(len(request.automations), 1)
        final = request.automations[0]
        self.assertEqual(final["id"], "aut_keep")
        self.assertEqual(final["trigger"], EXPECTED_TRIGGER)
        self.assertEqual(final["action"]["prompt"], EXPECTED_PROMPT)

    def test_resumes_paused_automation(self):
        old = current_automation("aut_paused", status="paused")
        request = FakeRequest(automations=[old])
        self.assertEqual(module.reconcile(request, HOME), "updated")
        methods = [(method, path) for method, path, _ in request.calls]
        self.assertIn(("PATCH", "/api/experimental/automation/aut_paused"), methods)
        self.assertIn(("POST", "/api/experimental/automation/aut_paused/resume"), methods)
        self.assertFalse(any(method == "DELETE" for method, _, _ in request.calls))
        self.assertEqual(request.automations[0]["status"], "active")

    def test_removes_expiry(self):
        old = current_automation("aut_expiring", expires=123456)
        request = FakeRequest(automations=[old])
        self.assertEqual(module.reconcile(request, HOME), "updated")
        patches = [
            data
            for method, path, data in request.calls
            if method == "PATCH" and path == "/api/experimental/automation/aut_expiring"
        ]
        self.assertEqual(patches[0]["expires"], False)
        self.assertNotIn("expires", request.automations[0])

    def test_leaves_matching_automation_untouched(self):
        request = FakeRequest(automations=[current_automation()])
        self.assertEqual(module.reconcile(request, HOME), "exists")
        mutations = [
            (method, path)
            for method, path, _ in request.calls
            if method != "POST" and path != "/api/session"
        ]
        self.assertEqual(mutations, [("GET", "/api/experimental/automation")])

    def test_moves_session_when_automation_already_matches(self):
        request = FakeRequest(session_location="/opt/data", automations=[current_automation()])
        self.assertEqual(module.reconcile(request, HOME), "moved")
        moves = [c for c in request.calls if c[1].endswith("/move")]
        self.assertEqual(
            moves,
            [("POST", f"/api/session/{module.SESSION_ID}/move", {"directory": HOME})],
        )
        self.assertEqual(request.session_location, HOME)
        mutations = [
            (method, path)
            for method, path, _ in request.calls
            if method not in {"POST", "GET"} or (method == "POST" and path != "/api/session" and not path.endswith("/move"))
        ]
        self.assertEqual(mutations, [])

    def test_collapses_duplicate_automations(self):
        request = FakeRequest(
            automations=[
                current_automation("aut_one"),
                current_automation("aut_two"),
            ]
        )
        self.assertEqual(module.reconcile(request, HOME), "updated")
        self.assertEqual(len(request.automations), 1)
        self.assertEqual(request.automations[0]["name"], module.AUTOMATION_NAME)

    def test_ignores_unrelated_same_name_automation(self):
        other = {
            "id": "aut_other",
            "status": "active",
            "name": module.AUTOMATION_NAME,
            "directory": "/other",
            "trigger": EXPECTED_TRIGGER,
            "action": {
                "type": "prompt",
                "prompt": "other",
                "to": {"session": "ses_other"},
            },
        }
        request = FakeRequest(automations=[other])
        self.assertEqual(module.reconcile(request, HOME), "created")
        self.assertEqual(len(request.automations), 2)
        self.assertTrue(any(item["id"] == "aut_other" for item in request.automations))

    def test_create_failure_keeps_existing_automation(self):
        old = current_automation("aut_old", directory="/opt/data")
        request = FakeRequest(automations=[old], fail_create=True)
        with self.assertRaises(RuntimeError):
            module.reconcile(request, HOME)
        self.assertEqual([item["id"] for item in request.automations], ["aut_old"])
        self.assertFalse(any(method == "DELETE" for method, _, _ in request.calls))

    def test_tolerates_malformed_items(self):
        request = FakeRequest(
            automations=[
                None,
                "bad",
                {"name": module.AUTOMATION_NAME},
                {"name": module.AUTOMATION_NAME, "action": "bad"},
            ]
        )
        self.assertEqual(module.reconcile(request, HOME), "created")
        self.assertEqual(len(request.automations), 5)


if __name__ == "__main__":
    unittest.main()
