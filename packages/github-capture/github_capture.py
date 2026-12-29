"""Credential-isolating git and askpass helpers for github-backup.

The driver puts the git shim ahead of the real git in PATH so the token
github-backup embeds in a clone URL never reaches .git/config. The askpass
helper answers git's prompt from the service's systemd credential file; the
token is written only to stdout, as git's credential contract requires.
"""

from __future__ import annotations

import os
import sys


def _strip_credentials(argument: str) -> str:
    scheme_end = argument.find("://")
    if scheme_end < 0:
        return argument
    at = argument.find("@", scheme_end + 3)
    if at < 0:
        return argument
    return f"{argument[:scheme_end]}://{argument[at + 1 :]}"


def _token_file() -> str:
    override = os.environ.get("GITHUB_CAPTURE_TOKEN_FILE")
    if override:
        return override
    return f"{os.environ.get('CREDENTIALS_DIRECTORY') or ''}/github-token"


def github_backup_git(argv: list[str]) -> int:
    args = [_strip_credentials(argument) for argument in argv]
    git_bin = os.environ.get("GIT_REAL") or "git"
    try:
        os.execvp(git_bin, [git_bin, *args])
    except OSError as error:
        print(f"{git_bin}: {error.strerror}", file=sys.stderr)
        return 127
    return 0


def github_backup_askpass(argv: list[str]) -> int:
    prompt = argv[0] if argv else ""
    token_file = _token_file()

    # A PAT goes in the password field; the username GitHub wants alongside it
    # is a fixed string, and git only asks because the URL no longer carries one.
    if "username" in prompt or "Username" in prompt:
        print("x-access-token")
        return 0

    try:
        with open(token_file, encoding="utf-8", errors="surrogateescape", newline="") as handle:
            line = handle.readline()
    except OSError:
        print(
            f"askpass: {token_file} is unreadable; the unit's LoadCredential did not run",
            file=sys.stderr,
        )
        return 1
    token = line[:-1] if line.endswith("\n") else line
    if not token:
        print(f"askpass: {token_file} is empty", file=sys.stderr)
        return 1
    print(token)
    return 0


def main(argv: list[str]) -> int:
    if not argv:
        print("usage: github_capture.py {git|askpass} [args...]", file=sys.stderr)
        return 2
    command, rest = argv[0], argv[1:]
    if command == "git":
        return github_backup_git(rest)
    if command == "askpass":
        return github_backup_askpass(rest)
    print(f"github_capture.py: unknown command: {command}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
