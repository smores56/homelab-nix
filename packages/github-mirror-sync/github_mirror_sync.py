#!/usr/bin/env python3
"""Consume validated GitHub webhook triggers and update bare mirrors.

Triggers come from the narrow webhook spool. This host job owns the GitHub PAT
through its systemd credential and the credential-isolating git shim; it
fetches each pushed repository once into the existing bare mirror layout and
serializes mirror writes with the weekly github-capture lock.
"""

from __future__ import annotations

import contextlib
import fcntl
import json
import os
import re
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path
from typing import Callable, Iterator

OWNER = "smores56"
DEFAULT_SPOOL = "/var/lib/state/github-webhook/triggers"
DEFAULT_MIRROR_ROOT = "/var/srv/github/github/repositories"
DEFAULT_LOCK = "/var/srv/github/.mirror-write.lock"
DEFAULT_BASE_URL = "https://github.com"
DEFAULT_ATTEMPTS = 3
DEFAULT_RETRY_DELAY = 5.0
DEFAULT_GIT_TIMEOUT = 300.0
DEFAULT_CLONE_TIMEOUT = 600.0
DEFAULT_LOCK_TIMEOUT = 60.0
DEFAULT_RUN_TIMEOUT = 600.0
DEFAULT_MAX_REPOS = 16
DEFAULT_MAX_TRIGGERS = 256
TRIGGER_SCAN_BATCH = 64
DEFAULT_ACL_REPAIR_TIMEOUT = 600.0
MAX_TRIGGER_BYTES = 65536

_REPO_RE = re.compile(r"\A[A-Za-z0-9][A-Za-z0-9._-]{0,99}\Z")
_SHA_RE = re.compile(r"\A[0-9a-f]{40}\Z")
_FORBIDDEN_REF_CHARS = frozenset(" ~^:?*[\\")


class MirrorError(RuntimeError):
    pass


class TriggerError(ValueError):
    pass


class LockBusy(MirrorError):
    pass


def _default_log(message: str) -> None:
    print(f"github-mirror-sync: {message}", file=sys.stderr, flush=True)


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


def open_spool(spool: Path) -> int:
    """Open the spool directory itself, refusing symlinks and path swaps."""
    try:
        return os.open(spool, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)
    except OSError as error:
        raise MirrorError(f"trigger spool {spool} is unavailable: {error.strerror or error}") from error


def list_trigger_names(
    spool_fd: int,
    limit: int = TRIGGER_SCAN_BATCH,
    exclude: frozenset[str] | set[str] = frozenset(),
) -> list[str]:
    try:
        os.lseek(spool_fd, 0, os.SEEK_SET)
        names: list[str] = []
        with os.scandir(spool_fd) as entries:
            for entry in entries:
                name = entry.name
                if name in exclude or name.startswith(".") or not name.endswith(".json"):
                    continue
                names.append(name)
                if len(names) >= limit:
                    break
    except OSError as error:
        raise MirrorError(f"cannot read trigger spool: {error.strerror or error}") from error
    return sorted(names)


def _read_bounded(fd: int, limit: int) -> bytes:
    chunks: list[bytes] = []
    total = 0
    while total <= limit:
        chunk = os.read(fd, min(65536, limit + 1 - total))
        if not chunk:
            break
        chunks.append(chunk)
        total += len(chunk)
    return b"".join(chunks)


def parse_trigger(spool_fd: int, name: str) -> dict[str, object]:
    try:
        info = os.lstat(name, dir_fd=spool_fd)
    except OSError as error:
        raise TriggerError(f"cannot stat trigger: {error.strerror or error}") from error
    if not stat.S_ISREG(info.st_mode):
        raise TriggerError("trigger is not a regular file")
    if info.st_size > MAX_TRIGGER_BYTES:
        raise TriggerError("trigger is too large")
    try:
        fd = os.open(
            name,
            os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC,
            dir_fd=spool_fd,
        )
    except OSError as error:
        raise TriggerError(f"cannot open trigger: {error.strerror or error}") from error
    try:
        opened = os.fstat(fd)
        if not stat.S_ISREG(opened.st_mode):
            raise TriggerError("trigger is not a regular file")
        if opened.st_size > MAX_TRIGGER_BYTES:
            raise TriggerError("trigger is too large")
        raw = _read_bounded(fd, MAX_TRIGGER_BYTES)
    except OSError as error:
        raise TriggerError(f"cannot read trigger: {error.strerror or error}") from error
    finally:
        os.close(fd)
    if len(raw) > MAX_TRIGGER_BYTES:
        raise TriggerError("trigger is too large")
    try:
        data = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, ValueError, RecursionError) as error:
        raise TriggerError(f"invalid trigger JSON: {error}") from error
    if not isinstance(data, dict):
        raise TriggerError("trigger must be a JSON object")
    repo = data.get("repo")
    ref = data.get("ref")
    after = data.get("after")
    if not is_repo_name(repo):
        raise TriggerError("invalid repository name")
    if not is_safe_ref(ref):
        raise TriggerError("invalid push ref")
    if not is_sha(after):
        raise TriggerError("invalid push sha")
    record: dict[str, object] = {"repo": repo, "ref": ref, "after": after}
    default_branch = data.get("default_branch")
    if default_branch is not None:
        if not isinstance(default_branch, str) or not is_safe_ref(f"refs/heads/{default_branch}"):
            raise TriggerError("invalid default branch")
        record["default_branch"] = default_branch
    return record


def run_git(
    args: list[str],
    *,
    check: bool = True,
    timeout: float = DEFAULT_GIT_TIMEOUT,
) -> subprocess.CompletedProcess[str]:
    try:
        completed = subprocess.run(
            ["git", *args],
            capture_output=True,
            text=True,
            check=False,
            timeout=timeout,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        raise MirrorError(f"git {args[0]} could not run: {error}") from error
    if check and completed.returncode != 0:
        output = (completed.stderr or completed.stdout).strip().splitlines()
        detail = " | ".join(output[-3:]) if output else f"exit {completed.returncode}"
        raise MirrorError(f"git {args[0]} failed ({completed.returncode}): {detail[:500]}")
    return completed


def ensure_origin(repo_path: Path, upstream: str, *, git_timeout: float = DEFAULT_GIT_TIMEOUT) -> None:
    current = run_git(
        ["-C", str(repo_path), "remote", "get-url", "origin"],
        check=False,
        timeout=git_timeout,
    )
    if current.returncode != 0:
        run_git(["-C", str(repo_path), "remote", "add", "origin", upstream], timeout=git_timeout)
    elif current.stdout.strip() != upstream:
        run_git(["-C", str(repo_path), "remote", "set-url", "origin", upstream], timeout=git_timeout)
    run_git(
        ["-C", str(repo_path), "config", "--local", "remote.origin.fetch", "+refs/*:refs/*"],
        timeout=git_timeout,
    )


def fetch_mirror(repo_path: Path, *, git_timeout: float = DEFAULT_GIT_TIMEOUT) -> None:
    run_git(
        [
            "-C",
            str(repo_path),
            "fetch",
            "--atomic",
            "--prune",
            "--force",
            "--quiet",
            "origin",
            "+refs/*:refs/*",
        ],
        timeout=git_timeout,
    )


def repair_head(
    repo_path: Path,
    *,
    default_branch: str | None = None,
    git_timeout: float = DEFAULT_GIT_TIMEOUT,
) -> None:
    if default_branch is not None:
        target = f"refs/heads/{default_branch}"
        verify = run_git(
            ["-C", str(repo_path), "rev-parse", "--verify", "-q", target],
            check=False,
            timeout=git_timeout,
        )
        if verify.returncode == 0:
            run_git(["-C", str(repo_path), "symbolic-ref", "HEAD", target], timeout=git_timeout)
            return
    head = run_git(
        ["-C", str(repo_path), "symbolic-ref", "-q", "HEAD"],
        check=False,
        timeout=git_timeout,
    )
    target = head.stdout.strip() if head.returncode == 0 else ""
    if target:
        verify = run_git(
            ["-C", str(repo_path), "rev-parse", "--verify", "-q", target],
            check=False,
            timeout=git_timeout,
        )
        if verify.returncode == 0:
            return
    refs = run_git(
        ["-C", str(repo_path), "for-each-ref", "--format=%(refname)", "refs/heads"],
        check=False,
        timeout=git_timeout,
    )
    branches = [line.strip() for line in refs.stdout.splitlines() if line.strip()]
    for candidate in ("refs/heads/main", "refs/heads/master"):
        if candidate in branches:
            run_git(["-C", str(repo_path), "symbolic-ref", "HEAD", candidate], timeout=git_timeout)
            return
    if branches:
        run_git(["-C", str(repo_path), "symbolic-ref", "HEAD", branches[0]], timeout=git_timeout)


def initialize_mirror(
    mirror_root: Path,
    parent: Path,
    repo_path: Path,
    upstream: str,
    *,
    git_timeout: float = DEFAULT_GIT_TIMEOUT,
    clone_timeout: float = DEFAULT_CLONE_TIMEOUT,
) -> None:
    temp_parent = Path(tempfile.mkdtemp(prefix=f".tmp-{repo_path.parent.name}-", dir=str(mirror_root)))
    temp_repo = temp_parent / "repository"
    try:
        run_git(["clone", "--mirror", "--quiet", upstream, str(temp_repo)], timeout=clone_timeout)
        run_git(
            ["-C", str(temp_repo), "remote", "set-url", "origin", upstream],
            timeout=git_timeout,
        )
        if parent.exists():
            if parent.is_symlink() or not parent.is_dir():
                raise MirrorError(f"mirror path {parent} is not a directory")
            os.rename(temp_repo, repo_path)
        else:
            os.rename(temp_parent, parent)
            temp_parent = None
    finally:
        if temp_parent is not None and temp_parent.exists():
            shutil.rmtree(temp_parent, ignore_errors=True)


def _remove_path(path: Path) -> None:
    if path.is_symlink() or not path.is_dir():
        path.unlink()
    else:
        shutil.rmtree(path)


def cleanup_stale_temps(mirror_root: Path) -> None:
    if not mirror_root.is_dir():
        return
    try:
        entries = list(os.scandir(mirror_root))
    except OSError:
        return
    for entry in entries:
        try:
            if entry.name.startswith(".tmp-"):
                path = Path(entry.path)
                _remove_path(path)
            elif entry.is_dir(follow_symlinks=False):
                for child in os.scandir(entry.path):
                    if child.name.startswith(".repository.invalid-"):
                        _remove_path(Path(child.path))
        except OSError:
            pass


def sync_repo(
    repo: str,
    mirror_root: Path,
    owner: str = OWNER,
    base_url: str = DEFAULT_BASE_URL,
    *,
    default_branch: str | None = None,
    git_timeout: float = DEFAULT_GIT_TIMEOUT,
    clone_timeout: float = DEFAULT_CLONE_TIMEOUT,
) -> None:
    if not is_repo_name(repo):
        raise MirrorError("invalid repository name")
    parent = mirror_root / repo
    repo_path = parent / "repository"
    upstream = f"{base_url.rstrip('/')}/{owner}/{repo}.git"
    try:
        mirror_root.mkdir(parents=True, exist_ok=True)
    except OSError as error:
        raise MirrorError(f"cannot create mirror root {mirror_root}: {error.strerror or error}") from error
    if parent.is_symlink():
        raise MirrorError(f"mirror path {parent} is a symlink")
    if repo_path.is_symlink():
        repo_path.unlink()
    if repo_path.exists():
        if not repo_path.is_dir():
            raise MirrorError(f"mirror path {repo_path} is not a directory")
        valid = run_git(
            ["-C", str(repo_path), "rev-parse", "--git-dir"],
            check=False,
            timeout=git_timeout,
        )
        if valid.returncode == 0:
            ensure_origin(repo_path, upstream, git_timeout=git_timeout)
            fetch_mirror(repo_path, git_timeout=git_timeout)
            repair_head(repo_path, default_branch=default_branch, git_timeout=git_timeout)
            return
        backup = parent / f".repository.invalid-{uuid.uuid4().hex}"
        os.rename(repo_path, backup)
        try:
            initialize_mirror(
                mirror_root,
                parent,
                repo_path,
                upstream,
                git_timeout=git_timeout,
                clone_timeout=clone_timeout,
            )
        except BaseException:
            if not repo_path.exists() and backup.exists():
                os.rename(backup, repo_path)
            raise
        _remove_path(backup)
        repair_head(repo_path, default_branch=default_branch, git_timeout=git_timeout)
        return
    initialize_mirror(
        mirror_root,
        parent,
        repo_path,
        upstream,
        git_timeout=git_timeout,
        clone_timeout=clone_timeout,
    )
    repair_head(repo_path, default_branch=default_branch, git_timeout=git_timeout)


@contextlib.contextmanager
def mirror_lock(lock_path: Path, timeout: float = DEFAULT_LOCK_TIMEOUT) -> Iterator[None]:
    try:
        fd = os.open(lock_path, os.O_RDWR | os.O_CREAT, 0o640)
    except OSError as error:
        raise MirrorError(f"cannot open mirror lock {lock_path}: {error.strerror or error}") from error
    deadline = time.monotonic() + timeout
    acquired = False
    try:
        while True:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                acquired = True
                break
            except BlockingIOError:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise LockBusy(f"mirror lock {lock_path} is busy")
                time.sleep(min(0.2, remaining))
        yield
    finally:
        if acquired:
            fcntl.flock(fd, fcntl.LOCK_UN)
        os.close(fd)


def _unlink_quietly(spool_fd: int, name: str, log: Callable[[str], None]) -> bool:
    try:
        os.unlink(name, dir_fd=spool_fd)
        return True
    except FileNotFoundError:
        return True
    except OSError as error:
        log(f"failed to remove trigger {name}: {error.strerror or error}")
        return False


def repair_acl(
    command: str | None,
    target: str | None,
    marker: str | None,
    *,
    extra_user: str | None = None,
    timeout: float = DEFAULT_ACL_REPAIR_TIMEOUT,
) -> None:
    if not command:
        return
    if not target or not marker:
        raise MirrorError("ACL repair command is set but its target or marker is missing")
    argv = [command, target, marker]
    if extra_user:
        argv.append(extra_user)
    try:
        process = subprocess.Popen(
            argv,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            errors="replace",
            start_new_session=True,
        )
    except OSError as error:
        raise MirrorError(f"ACL repair could not run: {error}") from error
    try:
        stdout, stderr = process.communicate(timeout=timeout)
    except subprocess.TimeoutExpired as error:
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        process.communicate()
        raise MirrorError(f"ACL repair timed out after {timeout:g}s") from error
    if process.returncode != 0:
        output = (stderr or stdout).strip().splitlines()
        detail = " | ".join(output[-3:]) if output else f"exit {process.returncode}"
        raise MirrorError(f"ACL repair failed ({process.returncode}): {detail[:500]}")


def process_spool(
    spool: Path,
    mirror_root: Path,
    *,
    owner: str = OWNER,
    base_url: str = DEFAULT_BASE_URL,
    lock_path: Path = Path(DEFAULT_LOCK),
    attempts: int = DEFAULT_ATTEMPTS,
    retry_delay: float = DEFAULT_RETRY_DELAY,
    git_timeout: float = DEFAULT_GIT_TIMEOUT,
    clone_timeout: float = DEFAULT_CLONE_TIMEOUT,
    lock_timeout: float = DEFAULT_LOCK_TIMEOUT,
    run_timeout: float = DEFAULT_RUN_TIMEOUT,
    max_repos: int = DEFAULT_MAX_REPOS,
    max_triggers: int = DEFAULT_MAX_TRIGGERS,
    acl_repair: str | None = None,
    acl_target: str | None = None,
    acl_marker: str | None = None,
    acl_extra_user: str | None = None,
    log: Callable[[str], None] = _default_log,
) -> int:
    if attempts < 1:
        raise MirrorError("attempts must be at least 1")
    if retry_delay < 0:
        raise MirrorError("retry delay must not be negative")
    if git_timeout <= 0 or clone_timeout <= 0 or lock_timeout <= 0 or run_timeout <= 0:
        raise MirrorError("timeouts must be positive")
    if max_repos < 1 or max_triggers < 1:
        raise MirrorError("budgets must be at least 1")
    log_path = Path(lock_path)
    run_deadline = time.monotonic() + run_timeout
    failures = 0
    processed_repos = 0
    processed_triggers = 0
    deferred = False
    mirror_updated = False
    pending_path = Path(f"{acl_marker}.pending") if acl_repair and acl_marker else None
    repair_needed = pending_path is not None and pending_path.exists()
    handled: set[str] = set()
    duplicate_keys: set[tuple[str, str, str]] = set()
    spool_fd = open_spool(spool)
    try:
        while True:
            remaining_triggers = max_triggers - processed_triggers
            scan_limit = min(TRIGGER_SCAN_BATCH, max(remaining_triggers, 1))
            names = list_trigger_names(spool_fd, scan_limit, handled)
            if not names:
                break
            if (
                remaining_triggers <= 0
                or time.monotonic() >= run_deadline
                or processed_repos >= max_repos
            ):
                log(f"deferring {len(names)} trigger(s): run budget reached")
                deferred = True
                break
            current_duplicates = duplicate_keys
            duplicate_keys = set()
            processed_triggers += len(names)
            groups: dict[str, list[tuple[str, dict[str, object]]]] = {}
            for name in names:
                try:
                    record = parse_trigger(spool_fd, name)
                except TriggerError as error:
                    log(f"dropping invalid trigger {name}: {error}")
                    if not _unlink_quietly(spool_fd, name, log):
                        failures += 1
                    handled.add(name)
                    continue
                key = (str(record["repo"]), str(record["ref"]), str(record["after"]))
                if key in current_duplicates:
                    log(f"dropping duplicate trigger {name} for {record['repo']}")
                    if not _unlink_quietly(spool_fd, name, log):
                        failures += 1
                    handled.add(name)
                    continue
                groups.setdefault(str(record["repo"]), []).append((name, record))
            if not groups:
                continue
            stop = False
            for repo in sorted(groups):
                if time.monotonic() >= run_deadline or processed_repos >= max_repos:
                    log(f"deferring trigger(s) for {repo} and later repos: run budget reached")
                    deferred = True
                    stop = True
                    break
                entries = groups[repo]
                default_branch = next(
                    (
                        str(record["default_branch"])
                        for _, record in reversed(entries)
                        if "default_branch" in record
                    ),
                    None,
                )
                success = False
                leave_pending = False
                for attempt in range(1, attempts + 1):
                    try:
                        with mirror_lock(log_path, lock_timeout):
                            cleanup_stale_temps(mirror_root)
                            sync_repo(
                                repo,
                                mirror_root,
                                owner,
                                base_url,
                                default_branch=default_branch,
                                git_timeout=git_timeout,
                                clone_timeout=clone_timeout,
                            )
                        success = True
                        break
                    except LockBusy as error:
                        log(f"mirror busy; leaving trigger(s) for {repo} pending: {error}")
                        deferred = True
                        leave_pending = True
                        break
                    except Exception as error:
                        log(f"failed to update {repo} (attempt {attempt}/{attempts}): {error}")
                        if attempt < attempts and retry_delay > 0:
                            delay = retry_delay * (2 ** (attempt - 1))
                            time.sleep(delay)
                if leave_pending:
                    stop = True
                    break
                if success:
                    mirror_updated = True
                    log(f"updated {repo} from {len(entries)} trigger(s)")
                    latest_by_ref: dict[str, dict[str, object]] = {}
                    for _, record in entries:
                        latest_by_ref[str(record["ref"])] = record
                    for record in latest_by_ref.values():
                        duplicate_keys.add(
                            (str(record["repo"]), str(record["ref"]), str(record["after"]))
                        )
                else:
                    failures += 1
                    log(f"dropped trigger(s) for {repo} after {attempts} failed attempts")
                for name, _ in entries:
                    if not _unlink_quietly(spool_fd, name, log):
                        failures += 1
                    handled.add(name)
                processed_repos += 1
            if stop:
                break
        if acl_repair and (mirror_updated or repair_needed):
            try:
                with mirror_lock(log_path, lock_timeout):
                    repair_acl(
                        acl_repair,
                        acl_target,
                        acl_marker,
                        extra_user=acl_extra_user,
                    )
                    if pending_path is not None:
                        pending_path.unlink(missing_ok=True)
            except Exception as error:
                failures += 1
                if pending_path is not None:
                    try:
                        pending_path.touch()
                    except OSError as pending_error:
                        log(f"failed to record pending ACL repair: {pending_error}")
                log(f"failed to repair GitHub ACLs after mirror sync: {error}")
    finally:
        os.close(spool_fd)
    return failures + (1 if deferred else 0)


def main() -> int:
    spool = Path(os.environ.get("GITHUB_MIRROR_SPOOL", DEFAULT_SPOOL))
    mirror_root = Path(os.environ.get("GITHUB_MIRROR_ROOT", DEFAULT_MIRROR_ROOT))
    owner = os.environ.get("GITHUB_MIRROR_OWNER", OWNER)
    base_url = os.environ.get("GITHUB_MIRROR_BASE_URL", DEFAULT_BASE_URL)
    lock_path = Path(os.environ.get("GITHUB_MIRROR_LOCK", DEFAULT_LOCK))
    acl_repair = os.environ.get("GITHUB_MIRROR_ACL_REPAIR") or None
    acl_target = os.environ.get("GITHUB_MIRROR_ACL_TARGET") or None
    acl_marker = os.environ.get("GITHUB_MIRROR_ACL_MARKER") or None
    acl_extra_user = os.environ.get("GITHUB_MIRROR_ACL_EXTRA_USER") or None
    if acl_extra_user is not None and not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_.-]*", acl_extra_user):
        print("github-mirror-sync: invalid ACL extra user setting", file=sys.stderr)
        return 2
    try:
        attempts = int(os.environ.get("GITHUB_MIRROR_ATTEMPTS", str(DEFAULT_ATTEMPTS)), 10)
        retry_delay = float(os.environ.get("GITHUB_MIRROR_RETRY_DELAY", str(DEFAULT_RETRY_DELAY)))
        git_timeout = float(os.environ.get("GITHUB_MIRROR_GIT_TIMEOUT", str(DEFAULT_GIT_TIMEOUT)))
        clone_timeout = float(os.environ.get("GITHUB_MIRROR_CLONE_TIMEOUT", str(DEFAULT_CLONE_TIMEOUT)))
        lock_timeout = float(os.environ.get("GITHUB_MIRROR_LOCK_TIMEOUT", str(DEFAULT_LOCK_TIMEOUT)))
        run_timeout = float(os.environ.get("GITHUB_MIRROR_RUN_TIMEOUT", str(DEFAULT_RUN_TIMEOUT)))
        max_repos = int(os.environ.get("GITHUB_MIRROR_MAX_REPOS", str(DEFAULT_MAX_REPOS)), 10)
        max_triggers = int(os.environ.get("GITHUB_MIRROR_MAX_TRIGGERS", str(DEFAULT_MAX_TRIGGERS)), 10)
    except ValueError:
        print("github-mirror-sync: invalid numeric setting", file=sys.stderr)
        return 2
    try:
        failures = process_spool(
            spool,
            mirror_root,
            owner=owner,
            base_url=base_url,
            lock_path=lock_path,
            attempts=attempts,
            retry_delay=retry_delay,
            git_timeout=git_timeout,
            clone_timeout=clone_timeout,
            lock_timeout=lock_timeout,
            run_timeout=run_timeout,
            max_repos=max_repos,
            max_triggers=max_triggers,
            acl_repair=acl_repair,
            acl_target=acl_target,
            acl_marker=acl_marker,
            acl_extra_user=acl_extra_user,
        )
    except MirrorError as error:
        _default_log(str(error))
        return 1
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
