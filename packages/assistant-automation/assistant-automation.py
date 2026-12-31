#!/usr/bin/env python3
"""Ensure the weekly assistant automation matches the current guest layout.

The OpenCode automation API owns the schedule and deterministic session; this
convergent setup pass creates or repairs the automation and moves the session
when restored state still points at the pre-NixOS container directory. The
server password is read from a runtime credential file and never printed or
placed on argv.
"""

from __future__ import annotations

import base64
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

BASE = os.environ.get("ASSISTANT_SERVER_URL", "http://127.0.0.1:49376").rstrip("/")
HOME = os.environ.get("ASSISTANT_HOME", "/var/lib/state/agent/local").rstrip("/")
SESSION_ID = "ses_weekly_briefing"
AUTOMATION_NAME = "Weekly assistant briefing"
CRON = "0 8 * * 1"
TIMEZONE = "America/New_York"


def prompt(home: str) -> str:
    return (
        f"Review the local sources mounted for this assistant (email and calendar "
        f"under {home}, plus /srv/files, /srv/finance, /srv/history and /srv/sdlc) "
        "for the weekly assistant briefing. Write the briefing as a dated Markdown "
        "note under /srv/files/notes/weekly-briefings/ and keep it concise and "
        "actionable."
    )


def desired_automation(home: str) -> dict:
    return {
        "name": AUTOMATION_NAME,
        "directory": home,
        "trigger": {"type": "cron", "cron": CRON, "tz": TIMEZONE},
        "action": {
            "type": "prompt",
            "prompt": prompt(home),
            "to": {"session": SESSION_ID},
        },
    }


def unwrap_data(payload):
    if isinstance(payload, dict) and "data" in payload:
        return payload["data"]
    return payload


def automation_matches(item, home: str) -> bool:
    if not isinstance(item, dict):
        return False
    desired = desired_automation(home)
    return (
        item.get("status") == "active"
        and item.get("expires") is None
        and item.get("name") == desired["name"]
        and item.get("directory") == desired["directory"]
        and item.get("trigger") == desired["trigger"]
        and item.get("action") == desired["action"]
    )


def belongs_to_us(item, home: str) -> bool:
    if not isinstance(item, dict):
        return False
    action = item.get("action")
    target = action.get("to") if isinstance(action, dict) else None
    target = target if isinstance(target, dict) else {}
    return target.get("session") == SESSION_ID or (
        item.get("name") == AUTOMATION_NAME and item.get("directory") == home
    )


def reconcile(request, home: str) -> str:
    session = unwrap_data(
        request(
            "POST",
            "/api/session",
            {
                "id": SESSION_ID,
                "title": "Weekly assistant briefing",
                "location": {"directory": home},
            },
        )
    )
    moved = False
    location = None
    if isinstance(session, dict):
        location_value = session.get("location")
        if isinstance(location_value, dict):
            location = location_value.get("directory")
    if location != home:
        request("POST", f"/api/session/{SESSION_ID}/move", {"directory": home})
        moved = True

    listed = unwrap_data(request("GET", "/api/experimental/automation"))
    items = listed if isinstance(listed, list) else []
    existing = [item for item in items if belongs_to_us(item, home)]
    if len(existing) == 1 and automation_matches(existing[0], home):
        return "moved" if moved else "exists"

    desired = desired_automation(home)
    if len(existing) == 1:
        item = existing[0]
        item_id = item.get("id")
        status = item.get("status")
        if (
            item.get("directory") == home
            and isinstance(item_id, str)
            and status in ("active", "paused")
        ):
            path = f"/api/experimental/automation/{urllib.parse.quote(item_id, safe='')}"
            request(
                "PATCH",
                path,
                {
                    "name": desired["name"],
                    "trigger": desired["trigger"],
                    "action": desired["action"],
                    "expires": False,
                },
            )
            if status == "paused":
                request("POST", f"{path}/resume")
            return "updated"

    if not existing:
        request("POST", "/api/experimental/automation", desired)
        return "created"

    # The API cannot change an automation's directory in place. Create the
    # replacement under a temporary name first so a failed create leaves the
    # old automation intact, then delete old entries and restore the name.
    replacement = dict(desired)
    replacement["name"] = f"{AUTOMATION_NAME} (reconciling)"
    created = unwrap_data(
        request("POST", "/api/experimental/automation", replacement)
    )
    for item in existing:
        item_id = item.get("id")
        if isinstance(item_id, str):
            request(
                "DELETE",
                f"/api/experimental/automation/{urllib.parse.quote(item_id, safe='')}",
            )
    new_id = created.get("id") if isinstance(created, dict) else None
    if not isinstance(new_id, str):
        raise SystemExit("assistant-automation: created automation is missing its id")
    request(
        "PATCH",
        f"/api/experimental/automation/{urllib.parse.quote(new_id, safe='')}",
        {"name": desired["name"]},
    )
    return "updated"


def read_password() -> str:
    password_file = os.environ.get("ASSISTANT_PASSWORD_FILE")
    if not password_file:
        credentials = os.environ.get("CREDENTIALS_DIRECTORY")
        if not credentials:
            raise SystemExit(
                "assistant-automation: no runtime credential directory is available"
            )
        credential = os.environ.get(
            "ASSISTANT_PASSWORD_CREDENTIAL", "OPENCODE_SERVER_PASSWORD"
        )
        password_file = os.path.join(credentials, credential)
    try:
        password = Path(password_file).read_text(encoding="utf-8").rstrip("\n")
    except OSError as error:
        raise SystemExit(
            f"assistant-automation: the assistant password credential is unavailable: {error.strerror or error}"
        ) from error
    if not password:
        raise SystemExit("assistant-automation: the assistant password credential is empty")
    return password


def main() -> int:
    password = read_password()
    auth = "Basic " + base64.b64encode(("opencode:" + password).encode()).decode()

    def request(method: str, path: str, data=None, attempts: int = 1):
        body = None if data is None else json.dumps(data).encode()
        headers = {
            "Authorization": auth,
            "Accept": "application/json",
            "Content-Type": "application/json",
        }
        last_error = None
        for attempt in range(attempts):
            req = urllib.request.Request(
                BASE + path, data=body, headers=headers, method=method
            )
            try:
                with urllib.request.urlopen(req, timeout=30) as response:
                    raw = response.read()
                try:
                    return json.loads(raw) if raw else None
                except json.JSONDecodeError as error:
                    raise SystemExit(
                        "assistant-automation: OpenCode API returned invalid JSON"
                    ) from error
            except urllib.error.HTTPError as error:
                raise SystemExit(
                    f"assistant-automation: OpenCode API returned HTTP {error.code}"
                ) from error
            except (urllib.error.URLError, TimeoutError) as error:
                last_error = error
                if attempt + 1 < attempts:
                    time.sleep(2)
        raise SystemExit(
            f"assistant-automation: OpenCode API unavailable ({last_error})"
        )

    request("GET", "/api/info", attempts=30)
    result = reconcile(request, HOME)
    if result == "exists":
        print("assistant-automation: weekly automation already present")
    elif result == "moved":
        print(f"assistant-automation: weekly automation present; session moved to {HOME}")
    elif result == "updated":
        print("assistant-automation: weekly automation updated")
    else:
        print(f"assistant-automation: weekly automation created ({CRON} {TIMEZONE})")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except KeyboardInterrupt:
        raise SystemExit(130)
