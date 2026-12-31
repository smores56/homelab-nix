#!/usr/bin/env python3
"""Fast-forward clean primary checkouts from the smortress GitHub mirror.

The updater scans only $HOME/Repos/github.com/smores56/<repo> primary
checkouts, fetches the matching branch from the internal mirror (never from
GitHub or origin), and fast-forwards only when HEAD is strictly behind the
mirror commit. Dirty, detached, divergent, or branch-mismatched checkouts are
left untouched and logged; initialized submodules are updated recursively
without --init.
"""

from __future__ import annotations

import contextlib
import fcntl
import os
import re
import subprocess
import sys
from pathlib import Path
from typing import Callable, Iterator

OWNER = "smores56"
DEFAULT_MIRROR = "/var/srv/github/github/repositories"
LOCK_NAME = "github-repo-sync.lock"
PENDING_NAME = "github-repo-sync.pending"
GIT_TIMEOUT = 300.0
SUBMODULE_TIMEOUT = 1800.0

_REPO_RE = re.compile(r"\A[A-Za-z0-9][A-Za-z0-9._-]{0,99}\Z")
_SHA_RE = re.compile(r"\A[0-9a-f]{40}\Z")
_STATUS_EXCLUDE_WORKTREES = [":(exclude,top).worktrees"]
_MISSING_MIRROR_MARKERS = (
    "repository not exported",
    "does not appear to be a git repository",
    "repository not found",
)


class SyncError(RuntimeError):
    pass


class RepoBusy(SyncError):
    pass


class MirrorMissing(SyncError):
    pass


def _default_log(message: str) -> None:
    print(f"github-repo-sync: {message}", file=sys.stderr, flush=True)


def is_repo_name(value: object) -> bool:
    return isinstance(value, str) and ".." not in value and _REPO_RE.fullmatch(value) is not None


def is_sha(value: object) -> bool:
    return isinstance(value, str) and _SHA_RE.fullmatch(value) is not None


def is_safe_branch(value: object) -> bool:
    return (
        isinstance(value, str)
        and bool(value)
        and not value.startswith("-")
        and ".." not in value
        and not any(ord(char) < 0x20 for char in value)
    )


def mirror_source(mirror: str, repo_name: str) -> str:
    if mirror.startswith("git://"):
        return f"{mirror.rstrip('/')}/{repo_name}/repository"
    if "://" in mirror:
        scheme = mirror.split("://", 1)[0]
        raise SyncError(f"unsupported mirror URL scheme {scheme!r}; use a local path or git://")
    return str(Path(mirror) / repo_name / "repository")


def mirror_transport_config(source: str) -> list[str]:
    """Pin git transport to the internal mirror and ignore foreign ownership.

    A read-only virtiofs mirror is owned by the host smores uid, not by the
    coding guest uid, so git needs an explicit safe.directory exception. The
    protocol allow-list also stops a checkout's local url.<base>.insteadOf
    configuration from rewriting the mirror source to GitHub.
    """
    if source.startswith("git://"):
        return ["protocol.allow=never", "protocol.git.allow=always"]
    return [
        f"safe.directory={source}",
        "protocol.allow=never",
        "protocol.file.allow=always",
    ]


def run_git(
    repo: Path,
    args: list[str],
    *,
    check: bool = True,
    timeout: float = GIT_TIMEOUT,
    config: list[str] | None = None,
) -> subprocess.CompletedProcess[str]:
    command = ["git", "-C", str(repo)]
    for entry in config or ():
        command.extend(["-c", entry])
    command.extend(args)
    try:
        completed = subprocess.run(
            command,
            capture_output=True,
            text=True,
            errors="replace",
            check=False,
            timeout=timeout,
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        raise SyncError(f"git {args[0]} could not run: {error}") from error
    if check and completed.returncode != 0:
        output = (completed.stderr or completed.stdout).strip().splitlines()
        detail = " | ".join(output[-3:]) if output else f"exit {completed.returncode}"
        raise SyncError(f"git {args[0]} failed ({completed.returncode}): {detail[:500]}")
    return completed


@contextlib.contextmanager
def repo_lock(repo: Path) -> Iterator[None]:
    lock_path = repo / ".git" / LOCK_NAME
    try:
        fd = os.open(lock_path, os.O_RDWR | os.O_CREAT | os.O_CLOEXEC, 0o600)
    except OSError as error:
        raise SyncError(f"cannot open repo lock {lock_path}: {error.strerror or error}") from error
    acquired = False
    try:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            acquired = True
        except BlockingIOError as error:
            raise RepoBusy("lock is held by another updater") from error
        yield
    finally:
        if acquired:
            fcntl.flock(fd, fcntl.LOCK_UN)
        os.close(fd)


def is_primary_checkout(repo: Path) -> bool:
    if repo.is_symlink() or not repo.is_dir():
        return False
    dotgit = repo / ".git"
    if dotgit.is_symlink() or not dotgit.is_dir():
        return False
    top = run_git(repo, ["rev-parse", "--show-toplevel"], check=False)
    if top.returncode != 0:
        return False
    try:
        return Path(top.stdout.strip()).resolve() == repo.resolve()
    except OSError:
        return False


def current_branch(repo: Path) -> str | None:
    branch = run_git(repo, ["symbolic-ref", "--quiet", "--short", "HEAD"], check=False)
    if branch.returncode != 0:
        return None
    value = branch.stdout.strip()
    if not is_safe_branch(value):
        raise SyncError("checked-out branch has an unsafe name")
    return value


def mirror_branch_sha(repo: Path, source: str, ref: str) -> str | None:
    listed = run_git(
        repo,
        ["ls-remote", "--heads", source, ref],
        check=False,
        config=mirror_transport_config(source),
    )
    if listed.returncode != 0:
        detail_lines = (listed.stderr or listed.stdout).strip().splitlines()
        detail = " | ".join(detail_lines[-3:]) if detail_lines else f"exit {listed.returncode}"
        lowered = detail.lower()
        if any(marker in lowered for marker in _MISSING_MIRROR_MARKERS):
            raise MirrorMissing(detail[:500])
        raise SyncError(f"mirror ls-remote failed: {detail[:500]}")
    for line in listed.stdout.splitlines():
        parts = line.split()
        if len(parts) == 2 and parts[1] == ref:
            if not is_sha(parts[0]):
                raise SyncError(f"mirror returned an invalid object id for {ref}")
            return parts[0]
    return None


def status_args(*, nul: bool = False) -> list[str]:
    args = ["status", "--porcelain"] if not nul else ["status", "--porcelain=v1", "-z"]
    return [*args, "--untracked-files=normal", "--", ".", *_STATUS_EXCLUDE_WORKTREES]


def repo_head(repo: Path) -> str | None:
    head = run_git(repo, ["rev-parse", "--verify", "--quiet", "HEAD^{commit}"], check=False)
    if head.returncode != 0:
        return None
    value = head.stdout.strip()
    if not is_sha(value):
        raise SyncError("HEAD is not a valid commit")
    return value


def read_pending(repo: Path) -> tuple[str, str, str] | None:
    path = repo / ".git" / PENDING_NAME
    try:
        content = path.read_text(encoding="utf-8")
    except FileNotFoundError:
        return None
    except OSError as error:
        raise SyncError(f"cannot read pending state {path}: {error.strerror or error}") from error
    lines = content.splitlines()
    if (
        len(lines) != 3
        or not is_sha(lines[0])
        or not is_safe_branch(lines[1])
        or not is_sha(lines[2])
    ):
        return None
    return lines[0], lines[1], lines[2]


def write_pending(repo: Path, target: str, branch: str, old_head: str) -> None:
    path = repo / ".git" / PENDING_NAME
    temp = path.with_name(f"{path.name}.tmp")
    try:
        temp.write_text(f"{target}\n{branch}\n{old_head}\n", encoding="utf-8")
        os.replace(temp, path)
    except OSError as error:
        try:
            temp.unlink()
        except OSError:
            pass
        raise SyncError(f"cannot write pending state {path}: {error.strerror or error}") from error


def clear_pending(repo: Path) -> None:
    path = repo / ".git" / PENDING_NAME
    try:
        path.unlink()
    except FileNotFoundError:
        return
    except OSError as error:
        raise SyncError(f"cannot remove pending state {path}: {error.strerror or error}") from error


def dirty_only_submodules(repo: Path, status_z: str | None = None) -> bool:
    if status_z is None:
        status = run_git(repo, status_args(nul=True), check=False)
        if status.returncode != 0:
            return False
        status_z = status.stdout
    entries = [entry for entry in status_z.split("\0") if entry]
    dirty_paths: list[str] = []
    for entry in entries:
        if len(entry) < 3 or entry[2] != " ":
            return False
        if entry[:2] != " M":
            return False
        relative = entry[3:]
        relative_path = Path(relative)
        if relative_path.is_absolute() or ".." in relative_path.parts:
            return False
        dirty_paths.append(relative)
    for relative in dirty_paths:
        submodule = repo / relative
        if submodule.is_symlink() or not submodule.is_dir():
            return False
        tree = run_git(repo, ["ls-tree", "HEAD", "--", relative], check=False)
        if tree.returncode != 0 or not tree.stdout.startswith("160000 "):
            return False
        inner = run_git(submodule, status_args(nul=True), check=False)
        if inner.returncode != 0 or not dirty_only_submodules(submodule, inner.stdout):
            return False
    return True


def sync_origin_ref(repo: Path, branch: str, target: str) -> None:
    ref = f"refs/remotes/origin/{branch}"
    current = run_git(repo, ["rev-parse", "--verify", "--quiet", ref], check=False)
    if current.returncode == 0 and current.stdout.strip() == target:
        return
    run_git(repo, ["update-ref", ref, target])


def update_submodules(repo: Path) -> None:
    submodules = run_git(
        repo,
        ["submodule", "update", "--recursive"],
        check=False,
        timeout=SUBMODULE_TIMEOUT,
    )
    if submodules.returncode != 0:
        output = (submodules.stderr or submodules.stdout).strip().splitlines()
        detail = " | ".join(output[-3:]) if output else f"exit {submodules.returncode}"
        raise SyncError(f"git submodule update failed ({submodules.returncode}): {detail[:500]}")


def rollback_head(repo: Path, branch: str, old_head: str) -> bool:
    if current_branch(repo) != branch:
        return False
    status = run_git(repo, status_args())
    if status.stdout and not dirty_only_submodules(repo):
        return False
    reset = run_git(repo, ["reset", "--hard", old_head], check=False)
    if reset.returncode != 0:
        return False
    submodules = run_git(
        repo,
        ["submodule", "update", "--recursive"],
        check=False,
        timeout=SUBMODULE_TIMEOUT,
    )
    if submodules.returncode != 0:
        return False
    try:
        if repo_head(repo) != old_head:
            return False
        return not run_git(repo, status_args()).stdout
    except SyncError:
        return False


def sync_repo(
    name: str,
    repo: Path,
    mirror: str,
    *,
    log: Callable[[str], None] = _default_log,
) -> str:
    with repo_lock(repo):
        branch = current_branch(repo)
        if branch is None:
            log(f"skipping {name}: detached HEAD")
            return "skipped"
        head = repo_head(repo)
        if head is None:
            log(f"skipping {name}: HEAD is unborn")
            return "skipped"

        pending = read_pending(repo)
        if pending is not None and (pending[1] != branch or pending[0] != head):
            clear_pending(repo)
            pending = None
        status = run_git(repo, status_args())
        if status.stdout:
            if pending is None or not dirty_only_submodules(repo):
                log(f"skipping {name}: working tree is dirty")
                return "skipped"
            try:
                update_submodules(repo)
            except Exception:
                if rollback_head(repo, branch, pending[2]):
                    clear_pending(repo)
                raise
            clear_pending(repo)
            pending = None
            status = run_git(repo, status_args())
            if status.stdout:
                log(f"skipping {name}: working tree is dirty")
                return "skipped"
        elif pending is not None:
            clear_pending(repo)
            pending = None

        source = mirror_source(mirror, name)
        if "://" not in source and not Path(source).is_dir():
            log(f"skipping {name}: mirror repository is missing")
            return "skipped"
        ref = f"refs/heads/{branch}"
        try:
            target = mirror_branch_sha(repo, source, ref)
        except MirrorMissing:
            log(f"skipping {name}: mirror repository is missing")
            return "skipped"
        if target is None:
            log(f"skipping {name}: mirror lacks branch {branch}")
            return "skipped"

        if head == target:
            sync_origin_ref(repo, branch, target)
            return "up-to-date"

        transport = mirror_transport_config(source)
        run_git(
            repo,
            ["fetch", "--no-tags", "--no-recurse-submodules", "--quiet", source, ref],
            config=transport,
        )
        fetched = run_git(repo, ["rev-parse", "--verify", "FETCH_HEAD^{commit}"])
        target = fetched.stdout.strip()
        if not is_sha(target):
            raise SyncError("fetched mirror commit is not a valid object id")
        if head == target:
            sync_origin_ref(repo, branch, target)
            return "up-to-date"

        behind = run_git(repo, ["merge-base", "--is-ancestor", head, target], check=False)
        if behind.returncode != 0:
            if behind.returncode == 1:
                ahead = run_git(repo, ["merge-base", "--is-ancestor", target, head], check=False)
                if ahead.returncode == 0:
                    log(f"skipping {name}: checkout is ahead of {branch}")
                elif ahead.returncode == 1:
                    base = run_git(repo, ["merge-base", head, target], check=False)
                    if base.returncode == 1:
                        log(f"skipping {name}: checkout and {branch} have unrelated histories")
                    else:
                        log(f"skipping {name}: checkout and {branch} have diverged")
                else:
                    raise SyncError(f"git merge-base failed ({ahead.returncode})")
            else:
                raise SyncError(f"git merge-base failed ({behind.returncode})")
            return "skipped"

        # Git and agents do not take the updater lock, so revalidate the
        # branch, HEAD, and clean tree immediately before moving the ref.
        write_pending(repo, target, branch, head)
        if current_branch(repo) != branch:
            clear_pending(repo)
            log(f"skipping {name}: checked-out branch changed before fast-forward")
            return "skipped"
        if repo_head(repo) != head:
            clear_pending(repo)
            log(f"skipping {name}: HEAD changed before fast-forward")
            return "skipped"
        status = run_git(repo, status_args())
        if status.stdout:
            clear_pending(repo)
            log(f"skipping {name}: working tree became dirty before fast-forward")
            return "skipped"

        try:
            run_git(repo, ["merge", "--ff-only", "--no-edit", target])
            merged = repo_head(repo)
            if merged != target:
                raise SyncError("fast-forward did not leave HEAD at the mirror commit")
            if current_branch(repo) != branch:
                raise SyncError("checked-out branch changed during fast-forward")
            sync_origin_ref(repo, branch, target)
            update_submodules(repo)
        except Exception as error:
            try:
                head_now = repo_head(repo)
            except Exception:
                head_now = None
            if head_now != target:
                clear_pending(repo)
            elif current_branch(repo) == branch and rollback_head(repo, branch, head):
                clear_pending(repo)
                raise SyncError(f"{error}; rolled back {branch} to {head[:12]}") from error
            raise
        clear_pending(repo)
        log(f"updated {name}: {branch} {head[:12]} -> {target[:12]}")
        return "updated"


def sync_home(
    home: Path,
    mirror: str,
    *,
    log: Callable[[str], None] = _default_log,
) -> int:
    repos_root = home / "Repos" / "github.com" / OWNER
    if not repos_root.is_dir():
        return 0
    failures = 0
    try:
        entries = sorted(repos_root.iterdir(), key=lambda entry: entry.name)
    except OSError as error:
        log(f"failed to scan {repos_root}: {error.strerror or error}")
        return 1
    for repo in entries:
        if not is_repo_name(repo.name):
            continue
        try:
            if not is_primary_checkout(repo):
                continue
            sync_repo(repo.name, repo, mirror, log=log)
        except RepoBusy as error:
            log(f"skipping {repo.name}: {error}")
        except Exception as error:
            failures += 1
            log(f"failed {repo.name}: {error}")
    return failures


def main() -> int:
    mirror = os.environ.get("GITHUB_REPO_SYNC_MIRROR", DEFAULT_MIRROR)
    home = Path(os.environ.get("HOME") or str(Path.home()))
    if not mirror:
        print("github-repo-sync: GITHUB_REPO_SYNC_MIRROR is empty", file=sys.stderr)
        return 2
    failures = sync_home(home, mirror)
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
