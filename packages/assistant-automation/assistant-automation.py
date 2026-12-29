#!/usr/bin/env python3
"""Ensure the weekly assistant automation exists in the running OpenCode server.

The OpenCode automation API owns the schedule and deterministic session; this
convergent setup pass only creates the automation when it is missing. The server
password is read from a runtime credential file and never printed or placed on
argv.
"""

from __future__ import annotations

import base64
import json
import os
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

BASE = os.environ.get("ASSISTANT_SERVER_URL", "http://127.0.0.1:49376").rstrip("/")
HOME = os.environ.get("ASSISTANT_HOME", "/var/lib/state/agent/local").rstrip("/")
SESSION_ID = "ses_weekly_briefing"
AUTOMATION_NAME = "Weekly assistant briefing"
PROMPT = (
    f"Review the local sources mounted for this assistant (email and calendar "
    f"under {HOME}, plus /srv/files, /srv/finance, /srv/history and /srv/sdlc) "
    "for the weekly assistant briefing. Write the briefing as a dated Markdown "
    "note under /srv/files/notes/ and keep it concise and actionable."
)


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
                return json.loads(raw) if raw else None
            except (urllib.error.URLError, TimeoutError) as error:
                last_error = error
                if attempt + 1 < attempts:
                    time.sleep(2)
        raise SystemExit(
            f"assistant-automation: OpenCode API unavailable ({last_error})"
        )

    request("GET", "/api/info", attempts=30)
    session = {
        "id": SESSION_ID,
        "title": "Weekly assistant briefing",
        "location": {"directory": HOME},
    }
    request("POST", "/api/session", session)
    listed = request("GET", "/api/experimental/automation") or {}
    existing = [
        item for item in listed.get("data", []) if item.get("name") == AUTOMATION_NAME
    ]
    if existing:
        print("assistant-automation: weekly automation already present")
        return 0

    automation = {
        "name": AUTOMATION_NAME,
        "directory": HOME,
        "trigger": {"type": "cron", "cron": "0 8 * * 1", "tz": "America/New_York"},
        "action": {
            "type": "prompt",
            "prompt": PROMPT,
            "to": {"session": SESSION_ID},
        },
    }
    request("POST", "/api/experimental/automation", automation)
    print(
        "assistant-automation: weekly automation created (Monday 08:00 America/New_York)"
    )
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except KeyboardInterrupt:
        raise SystemExit(130)
