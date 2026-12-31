"""Checkout updater tests using local fixture repositories and mirrors."""

from __future__ import annotations

import fcntl
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from typing import Any


class RepoSyncCase(unittest.TestCase):
    maxDiff = None

    def setUp(self) -> None:
        self.assertTrue(os.environ.get("GITHUB_REPO_SYNC_BIN"), "GITHUB_REPO_SYNC_BIN is not set")
        self.assertTrue(os.environ.get("GITHUB_REPO_SYNC_LIBEXEC"), "GITHUB_REPO_SYNC_LIBEXEC is not set")
        self.bin = Path(os.environ["GITHUB_REPO_SYNC_BIN"])
        self.real_git = shutil.which("git")
        self.assertTrue(self.real_git, "git is not on PATH")
        self.tmp = Path(tempfile.mkdtemp(prefix="github-repo-sync-test-"))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.home = self.tmp / "home"
        self.home.mkdir()
        self.repos_root = self.home / "Repos" / "github.com" / "smores56"
        self.repos_root.mkdir(parents=True)
        self.mirror_root = self.tmp / "mirrors"
        self.mirror_root.mkdir()
        self.works = self.tmp / "upstreams"
        self.works.mkdir()

    def _git_env(self) -> dict[str, str]:
        env = dict(os.environ)
        env.update(
            {
                "GIT_CONFIG_GLOBAL": "/dev/null",
                "GIT_CONFIG_SYSTEM": "/dev/null",
                "GIT_CONFIG_COUNT": "1",
                "GIT_CONFIG_KEY_0": "protocol.file.allow",
                "GIT_CONFIG_VALUE_0": "always",
                "GIT_AUTHOR_NAME": "test",
                "GIT_AUTHOR_EMAIL": "test@example.com",
                "GIT_COMMITTER_NAME": "test",
                "GIT_COMMITTER_EMAIL": "test@example.com",
            }
        )
        return env

    def _git(self, args: list[str], cwd: Path | None = None, *, check: bool = True) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [self.real_git, *args],
            cwd=str(cwd) if cwd else None,
            env=self._git_env(),
            capture_output=True,
            text=True,
            check=check,
        )

    def _commit(self, work: Path, message: str, files: dict[str, str]) -> str:
        for name, content in files.items():
            path = work / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(content, encoding="utf-8")
        self._git(["add", "-A"], work)
        self._git(["commit", "-q", "-m", message], work)
        return self._git(["rev-parse", "HEAD"], work).stdout.strip()

    def _init_work(self, name: str, branch: str = "main") -> Path:
        work = self.works / name
        work.mkdir(parents=True)
        self._git(["init", "-q", "-b", branch], work)
        return work

    def _init_mirror(self, name: str, work: Path, branch: str = "main") -> Path:
        mirror = self.mirror_root / name / "repository"
        mirror.parent.mkdir(parents=True, exist_ok=True)
        self._git(["init", "-q", "--bare", f"--initial-branch={branch}", str(mirror)])
        self._git(["push", "-q", str(mirror), branch], work)
        return mirror

    def _checkout(self, name: str, mirror: Path, branch: str = "main", url: str | None = None) -> Path:
        checkout = self.repos_root / name
        self._git(["clone", "-q", "--no-local", "-b", branch, str(mirror), str(checkout)])
        self._git(["remote", "set-url", "origin", url or f"https://github.com/smores56/{name}.git"], checkout)
        return checkout

    def _make_repo(self, name: str, *, branch: str = "main") -> tuple[Path, Path, Path]:
        work = self._init_work(name, branch)
        self._commit(work, "initial", {"README.md": f"{name} v1\n", ".gitignore": ".worktrees/\n"})
        mirror = self._init_mirror(name, work, branch)
        checkout = self._checkout(name, mirror, branch)
        return work, mirror, checkout

    def _advance(self, work: Path, mirror: Path, message: str, files: dict[str, str], branch: str = "main") -> str:
        sha = self._commit(work, message, files)
        self._git(["push", "-q", str(mirror), branch], work)
        return sha

    def _env(self, **overrides: Any) -> dict[str, str]:
        env = self._git_env()
        env.update(
            {
                "HOME": str(self.home),
                "GITHUB_REPO_SYNC_MIRROR": str(self.mirror_root),
                "GIT_TERMINAL_PROMPT": "0",
            }
        )
        for key, value in overrides.items():
            env[key] = str(value)
        return env

    def _run(self, **overrides: Any) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [str(self.bin)],
            env=self._env(**overrides),
            capture_output=True,
            text=True,
            check=False,
            timeout=30,
        )

    def _head(self, repo: Path) -> str:
        return self._git(["rev-parse", "HEAD"], repo).stdout.strip()

    def _ref(self, repo: Path, ref: str) -> str:
        return self._git(["rev-parse", "--verify", ref], repo).stdout.strip()

    def _status(self, repo: Path) -> str:
        return self._git(["status", "--porcelain", "--untracked-files=normal"], repo).stdout

    def _start_git_daemon(self) -> tuple[subprocess.Popen[str], str]:
        with socket.socket() as probe:
            probe.bind(("127.0.0.1", 0))
            port = probe.getsockname()[1]
        process = subprocess.Popen(
            [
                self.real_git,
                "daemon",
                "--reuseaddr",
                "--export-all",
                "--enable=upload-pack",
                "--disable=receive-pack",
                f"--listen=127.0.0.1",
                f"--port={port}",
                f"--base-path={self.mirror_root}",
                str(self.mirror_root),
            ],
            env=self._git_env(),
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            text=True,
        )
        self.addCleanup(process.wait)
        self.addCleanup(process.terminate)
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            if process.poll() is not None:
                raise AssertionError(f"git daemon exited: {process.stderr.read() if process.stderr else ''}")
            try:
                with socket.create_connection(("127.0.0.1", port), timeout=0.2):
                    return process, f"git://127.0.0.1:{port}"
            except OSError:
                time.sleep(0.05)
        raise AssertionError("git daemon did not start listening")

    def test_clean_behind_checkout_fast_forwards_and_syncs_origin_ref(self) -> None:
        work, mirror, checkout = self._make_repo("alpha")
        old = self._head(checkout)
        self.assertEqual(self._ref(checkout, "refs/remotes/origin/main"), old)
        new = self._advance(work, mirror, "second", {"README.md": "alpha v2\n"})

        completed = self._run()
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertEqual(self._head(checkout), new)
        self.assertEqual((checkout / "README.md").read_text(encoding="utf-8"), "alpha v2\n")
        self.assertEqual(self._ref(checkout, "refs/remotes/origin/main"), new)
        self.assertEqual(
            self._git(["remote", "get-url", "origin"], checkout).stdout.strip(),
            "https://github.com/smores56/alpha.git",
        )
        self.assertEqual(self._status(checkout), "")
        self.assertIn("updated alpha: main", completed.stderr)

    def test_dirty_and_untracked_checkouts_are_skipped_and_other_repos_update(self) -> None:
        alpha_work, alpha_mirror, alpha = self._make_repo("alpha")
        beta_work, beta_mirror, beta = self._make_repo("beta")
        gamma_work, gamma_mirror, gamma = self._make_repo("gamma")
        alpha_old = self._head(alpha)
        beta_old = self._head(beta)
        alpha_new = self._advance(alpha_work, alpha_mirror, "second", {"README.md": "alpha v2\n"})
        beta_new = self._advance(beta_work, beta_mirror, "second", {"README.md": "beta v2\n"})
        gamma_new = self._advance(gamma_work, gamma_mirror, "second", {"README.md": "gamma v2\n"})
        (alpha / "README.md").write_text("modified\n", encoding="utf-8")
        (beta / "untracked.txt").write_text("new\n", encoding="utf-8")

        completed = self._run()
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertEqual(self._head(alpha), alpha_old)
        self.assertEqual(self._head(beta), beta_old)
        self.assertEqual(self._ref(alpha, "refs/remotes/origin/main"), alpha_old)
        self.assertEqual(self._ref(beta, "refs/remotes/origin/main"), beta_old)
        self.assertEqual(self._head(gamma), gamma_new)
        self.assertIn("skipping alpha: working tree is dirty", completed.stderr)
        self.assertIn("skipping beta: working tree is dirty", completed.stderr)
        self.assertIn("updated gamma: main", completed.stderr)
        self.assertNotEqual(alpha_new, alpha_old)
        self.assertNotEqual(beta_new, beta_old)

    def test_detached_and_master_only_branch_mismatches_are_skipped(self) -> None:
        alpha_work, alpha_mirror, alpha = self._make_repo("alpha")
        beta_work, beta_mirror, beta = self._make_repo("beta")
        gamma_work, gamma_mirror, gamma = self._make_repo("gamma")
        alpha_old = self._head(alpha)
        beta_old = self._head(beta)
        self._git(["checkout", "-q", "--detach", "HEAD"], alpha)
        self._git(["checkout", "-q", "-b", "feature"], beta)
        self._advance(alpha_work, alpha_mirror, "second", {"README.md": "alpha v2\n"})
        self._advance(beta_work, beta_mirror, "second", {"README.md": "beta v2\n"})
        gamma_new = self._advance(gamma_work, gamma_mirror, "second", {"README.md": "gamma v2\n"})

        completed = self._run()
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertEqual(self._head(alpha), alpha_old)
        self.assertEqual(self._head(beta), beta_old)
        self.assertEqual(self._head(gamma), gamma_new)
        self.assertIn("skipping alpha: detached HEAD", completed.stderr)
        self.assertIn("skipping beta: mirror lacks branch feature", completed.stderr)
        self.assertIn("updated gamma: main", completed.stderr)

    def test_matching_non_default_branch_updates_and_syncs_its_origin_ref(self) -> None:
        work = self._init_work("alpha")
        self._commit(work, "initial", {"README.md": "alpha main\n"})
        self._git(["checkout", "-q", "-b", "feature"], work)
        first = self._commit(work, "feature one", {"README.md": "feature v1\n"})
        mirror = self._init_mirror("alpha", work, "feature")
        self._git(["push", "-q", str(mirror), "main"], work)
        checkout = self._checkout("alpha", mirror, "feature")
        self.assertEqual(self._head(checkout), first)
        second = self._advance(work, mirror, "feature two", {"README.md": "feature v2\n"}, branch="feature")

        completed = self._run()
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertEqual(self._head(checkout), second)
        self.assertEqual(self._ref(checkout, "refs/remotes/origin/feature"), second)
        self.assertEqual(self._git(["symbolic-ref", "--short", "HEAD"], checkout).stdout.strip(), "feature")
        self.assertEqual((checkout / "README.md").read_text(encoding="utf-8"), "feature v2\n")

    def test_ahead_and_diverged_checkouts_are_skipped(self) -> None:
        alpha_work, alpha_mirror, alpha = self._make_repo("alpha")
        beta_work, beta_mirror, beta = self._make_repo("beta")
        self._commit(alpha, "local alpha change", {"local.txt": "alpha\n"})
        alpha_local = self._head(alpha)
        self._advance(alpha_work, alpha_mirror, "mirror alpha change", {"remote.txt": "alpha\n"})
        self._commit(beta, "local beta ahead", {"local.txt": "beta\n"})
        beta_local = self._head(beta)

        completed = self._run()
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertEqual(self._head(alpha), alpha_local)
        self.assertEqual(self._head(beta), beta_local)
        self.assertIn("skipping alpha: checkout and main have diverged", completed.stderr)
        self.assertIn("skipping beta: checkout is ahead of main", completed.stderr)
        self.assertNotEqual(alpha_mirror, beta_mirror)

    def test_linked_worktrees_are_untouched_and_missing_repos_are_not_cloned(self) -> None:
        alpha_work, alpha_mirror, alpha = self._make_repo("alpha")
        beta_work = self._init_work("beta")
        self._commit(beta_work, "initial", {"README.md": "beta v1\n"})
        self._init_mirror("beta", beta_work)
        old = self._head(alpha)
        worktree = alpha / ".worktrees" / "topic"
        self._git(["worktree", "add", "-q", "-b", "topic", str(worktree), old], alpha)
        new = self._advance(alpha_work, alpha_mirror, "second", {"README.md": "alpha v2\n"})

        completed = self._run()
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertEqual(self._head(alpha), new)
        self.assertEqual(self._head(worktree), old)
        self.assertEqual((worktree / "README.md").read_text(encoding="utf-8"), "alpha v1\n")
        self.assertFalse((self.repos_root / "beta").exists())

    def test_linked_worktree_without_gitignore_does_not_block_update(self) -> None:
        work = self._init_work("alpha")
        self._commit(work, "initial", {"README.md": "alpha v1\n"})
        mirror = self._init_mirror("alpha", work)
        checkout = self._checkout("alpha", mirror)
        old = self._head(checkout)
        worktree = checkout / ".worktrees" / "topic"
        self._git(["worktree", "add", "-q", "-b", "topic", str(worktree), old], checkout)
        new = self._advance(work, mirror, "second", {"README.md": "alpha v2\n"})
        self.assertIn("?? .worktrees/", self._status(checkout))

        completed = self._run()
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertEqual(self._head(checkout), new)
        self.assertEqual(self._head(worktree), old)
        self.assertEqual((worktree / "README.md").read_text(encoding="utf-8"), "alpha v1\n")
        self.assertIn("updated alpha: main", completed.stderr)

    def test_missing_local_mirror_repo_is_skipped_and_other_repos_update(self) -> None:
        _, alpha_mirror, alpha = self._make_repo("alpha")
        beta_work, beta_mirror, beta = self._make_repo("beta")
        alpha_old = self._head(alpha)
        beta_new = self._advance(beta_work, beta_mirror, "second", {"README.md": "beta v2\n"})
        shutil.rmtree(alpha_mirror)

        completed = self._run()
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertEqual(self._head(alpha), alpha_old)
        self.assertEqual(self._head(beta), beta_new)
        self.assertIn("skipping alpha: mirror repository is missing", completed.stderr)
        self.assertIn("updated beta: main", completed.stderr)

    def test_missing_owner_root_is_a_noop(self) -> None:
        shutil.rmtree(self.repos_root)
        completed = self._run()
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertFalse(self.repos_root.exists())

    def test_repo_lock_skips_locked_repo_and_continues(self) -> None:
        alpha_work, alpha_mirror, alpha = self._make_repo("alpha")
        beta_work, beta_mirror, beta = self._make_repo("beta")
        alpha_old = self._head(alpha)
        beta_new = self._advance(beta_work, beta_mirror, "second", {"README.md": "beta v2\n"})
        alpha_new = self._advance(alpha_work, alpha_mirror, "second", {"README.md": "alpha v2\n"})
        lock_path = alpha / ".git" / "github-repo-sync.lock"
        lock_fd = os.open(lock_path, os.O_RDWR | os.O_CREAT, 0o600)
        fcntl.flock(lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        try:
            completed = self._run()
        finally:
            fcntl.flock(lock_fd, fcntl.LOCK_UN)
            os.close(lock_fd)
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertEqual(self._head(alpha), alpha_old)
        self.assertEqual(self._head(beta), beta_new)
        self.assertIn("skipping alpha: lock is held", completed.stderr)
        self.assertIn("updated beta: main", completed.stderr)

        completed = self._run()
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertEqual(self._head(alpha), alpha_new)

    def test_initialized_submodule_updates_recursively_without_init(self) -> None:
        sub_work = self._init_work("sub")
        sub_first = self._commit(sub_work, "sub one", {"file.txt": "sub v1\n"})
        super_work = self._init_work("alpha")
        self._commit(super_work, "base", {"README.md": "alpha\n"})
        self._git(
            ["-c", "protocol.file.allow=always", "submodule", "add", "-q", str(sub_work), "sub"],
            super_work,
        )
        super_first = self._commit(super_work, "add submodule", {"README.md": "alpha\n"})
        mirror = self._init_mirror("alpha", super_work)
        checkout = self._checkout("alpha", mirror)
        self._git(["config", "protocol.file.allow", "always"], checkout)
        self._git(["submodule", "update", "-q", "--init"], checkout)
        self.assertEqual(self._head(checkout), super_first)
        self.assertEqual(self._head(checkout / "sub"), sub_first)

        sub_second = self._commit(sub_work, "sub two", {"file.txt": "sub v2\n"})
        self._git(["fetch", "-q", "origin"], super_work / "sub")
        self._git(["reset", "--hard", "-q", sub_second], super_work / "sub")
        super_second = self._commit(super_work, "advance submodule", {"README.md": "alpha\n"})
        self._git(["push", "-q", str(mirror), "main"], super_work)

        completed = self._run()
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertEqual(self._head(checkout), super_second)
        self.assertEqual(self._head(checkout / "sub"), sub_second)
        self.assertEqual((checkout / "sub" / "file.txt").read_text(encoding="utf-8"), "sub v2\n")
        self.assertIn("updated alpha: main", completed.stderr)

    def test_uninitialized_submodule_stays_uninitialized(self) -> None:
        sub_work = self._init_work("sub")
        sub_first = self._commit(sub_work, "sub one", {"file.txt": "sub v1\n"})
        super_work = self._init_work("alpha")
        self._commit(super_work, "base", {"README.md": "alpha\n"})
        self._git(
            ["-c", "protocol.file.allow=always", "submodule", "add", "-q", str(sub_work), "sub"],
            super_work,
        )
        first = self._commit(super_work, "add submodule", {"README.md": "alpha\n"})
        mirror = self._init_mirror("alpha", super_work)
        checkout = self._checkout("alpha", mirror)
        self.assertEqual(self._head(checkout), first)
        self.assertFalse((checkout / ".git" / "modules" / "sub").exists())

        sub_second = self._commit(sub_work, "sub two", {"file.txt": "sub v2\n"})
        self._git(
            ["update-index", "--cacheinfo", f"160000,{sub_second},sub"],
            super_work,
        )
        second = self._commit(super_work, "advance submodule", {"README.md": "alpha v2\n"})
        self._git(["push", "-q", str(mirror), "main"], super_work)

        completed = self._run()
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertEqual(self._head(checkout), second)
        self.assertFalse((checkout / ".git" / "modules" / "sub").exists())
        self.assertFalse((checkout / "sub" / ".git").exists())
        self.assertNotEqual(sub_first, sub_second)

    def test_up_to_date_checkout_repairs_stale_origin_tracking_ref(self) -> None:
        work, mirror, checkout = self._make_repo("alpha")
        old = self._head(checkout)
        new = self._advance(work, mirror, "second", {"README.md": "alpha v2\n"})
        completed = self._run()
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertEqual(self._head(checkout), new)
        self._git(["update-ref", "refs/remotes/origin/main", old], checkout)
        self.assertEqual(self._ref(checkout, "refs/remotes/origin/main"), old)

        completed = self._run()
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertEqual(self._head(checkout), new)
        self.assertEqual(self._ref(checkout, "refs/remotes/origin/main"), new)
        self.assertEqual(self._status(checkout), "")

    def _submodule_checkout(self) -> tuple[Path, Path, str, str, str, Path]:
        sub_work = self._init_work("sub")
        sub_first = self._commit(sub_work, "sub one", {"file.txt": "sub v1\n"})
        super_work = self._init_work("alpha")
        self._commit(super_work, "base", {"README.md": "alpha\n"})
        self._git(
            ["-c", "protocol.file.allow=always", "submodule", "add", "-q", str(sub_work), "sub"],
            super_work,
        )
        first = self._commit(super_work, "add submodule", {"README.md": "alpha\n"})
        mirror = self._init_mirror("alpha", super_work)
        checkout = self._checkout("alpha", mirror)
        self._git(["config", "protocol.file.allow", "always"], checkout)
        self._git(["submodule", "update", "-q", "--init"], checkout)
        self.assertEqual(self._head(checkout), first)
        self.assertEqual(self._head(checkout / "sub"), sub_first)

        sub_second = self._commit(sub_work, "sub two", {"file.txt": "sub v2\n"})
        self._git(["fetch", "-q", "origin"], super_work / "sub")
        self._git(["reset", "--hard", "-q", sub_second], super_work / "sub")
        second = self._commit(super_work, "advance submodule", {"README.md": "alpha\n"})
        self._git(["push", "-q", str(mirror), "main"], super_work)
        return sub_work, checkout, first, second, sub_second, mirror

    def test_failed_submodule_update_rolls_back_and_retries(self) -> None:
        sub_work, checkout, first, second, sub_second, _ = self._submodule_checkout()
        hidden = sub_work.with_name("sub-hidden")
        sub_work.rename(hidden)
        try:
            failed = self._run()
        finally:
            hidden.rename(sub_work)
        self.assertNotEqual(failed.returncode, 0)
        self.assertIn("git submodule update failed", failed.stderr)
        self.assertIn("rolled back main", failed.stderr)
        self.assertEqual(self._head(checkout), first)
        self.assertNotEqual(self._head(checkout / "sub"), sub_second)
        self.assertEqual(self._status(checkout), "")
        self.assertFalse((checkout / ".git" / "github-repo-sync.pending").exists())

        recovered = self._run()
        self.assertEqual(recovered.returncode, 0, recovered.stderr)
        self.assertEqual(self._head(checkout), second)
        self.assertEqual(self._head(checkout / "sub"), sub_second)
        self.assertEqual((checkout / "sub" / "file.txt").read_text(encoding="utf-8"), "sub v2\n")
        self.assertEqual(self._ref(checkout, "refs/remotes/origin/main"), second)
        self.assertFalse((checkout / ".git" / "github-repo-sync.pending").exists())
        self.assertEqual(self._status(checkout), "")

    def test_pending_submodule_recovery_updates_and_clears_state(self) -> None:
        sub_work, checkout, first, second, sub_second, _ = self._submodule_checkout()
        self._git(["fetch", "-q", str(self.mirror_root / "alpha" / "repository"), "main"], checkout)
        self._git(["merge", "--ff-only", "-q", second], checkout)
        pending = checkout / ".git" / "github-repo-sync.pending"
        pending.write_text(f"{second}\nmain\n{first}\n", encoding="utf-8")
        self.assertIn(" M sub", self._status(checkout))

        completed = self._run()
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertEqual(self._head(checkout), second)
        self.assertEqual(self._head(checkout / "sub"), sub_second)
        self.assertFalse(pending.exists())
        self.assertEqual(self._status(checkout), "")
        self.assertEqual(self._ref(checkout, "refs/remotes/origin/main"), second)

    def test_pending_recovery_skips_when_worktree_has_unrelated_changes(self) -> None:
        sub_work, checkout, first, second, sub_second, _ = self._submodule_checkout()
        self._git(["fetch", "-q", str(self.mirror_root / "alpha" / "repository"), "main"], checkout)
        self._git(["merge", "--ff-only", "-q", second], checkout)
        pending = checkout / ".git" / "github-repo-sync.pending"
        pending.write_text(f"{second}\nmain\n{first}\n", encoding="utf-8")
        (checkout / "README.md").write_text("local edit\n", encoding="utf-8")

        skipped = self._run()
        self.assertEqual(skipped.returncode, 0, skipped.stderr)
        self.assertIn("skipping alpha: working tree is dirty", skipped.stderr)
        self.assertEqual(self._head(checkout), second)
        self.assertNotEqual(self._head(checkout / "sub"), sub_second)
        self.assertTrue(pending.exists())

    def test_unrelated_histories_are_skipped(self) -> None:
        work, mirror, checkout = self._make_repo("alpha")
        old = self._head(checkout)
        self._git(["checkout", "-q", "--orphan", "replacement"], work)
        self._git(["rm", "-q", "-rf", "."], work)
        replacement = self._commit(work, "replacement", {"README.md": "replacement\n"})
        self._git(["push", "-q", "--force", str(mirror), "replacement:main"], work)
        self.assertNotEqual(replacement, old)

        completed = self._run()
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertEqual(self._head(checkout), old)
        self.assertIn("skipping alpha: checkout and main have unrelated histories", completed.stderr)

    def test_git_daemon_mirror_updates_and_skips_missing_repo(self) -> None:
        alpha_work, alpha_mirror, alpha = self._make_repo("alpha")
        beta_work, beta_mirror, beta = self._make_repo("beta")
        alpha_new = self._advance(alpha_work, alpha_mirror, "second", {"README.md": "alpha v2\n"})
        beta_old = self._head(beta)
        shutil.rmtree(beta_mirror.parent)
        _, url = self._start_git_daemon()

        completed = self._run(GITHUB_REPO_SYNC_MIRROR=url)
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertEqual(self._head(alpha), alpha_new)
        self.assertEqual(self._head(beta), beta_old)
        self.assertIn("updated alpha: main", completed.stderr)
        self.assertIn("skipping beta: mirror repository is missing", completed.stderr)

    def test_mirror_transport_config_pins_protocols_and_safe_directory(self) -> None:
        sys.path.insert(0, os.environ["GITHUB_REPO_SYNC_LIBEXEC"])
        import github_repo_sync

        local = github_repo_sync.mirror_transport_config("/srv/github/alpha/repository")
        self.assertIn("safe.directory=/srv/github/alpha/repository", local)
        self.assertIn("protocol.allow=never", local)
        self.assertIn("protocol.file.allow=always", local)
        self.assertNotIn("protocol.git.allow=always", local)

        remote = github_repo_sync.mirror_transport_config("git://mirror.example/alpha/repository")
        self.assertIn("protocol.allow=never", remote)
        self.assertIn("protocol.git.allow=always", remote)
        self.assertNotIn("protocol.file.allow=always", remote)
        self.assertFalse(any(entry.startswith("safe.directory=") for entry in remote))

    def test_checkout_local_url_rewrite_cannot_redirect_mirror_fetch(self) -> None:
        work, mirror, checkout = self._make_repo("alpha")
        old = self._head(checkout)
        self._advance(work, mirror, "second", {"README.md": "alpha v2\n"})
        self._git(
            [
                "config",
                "url.https://example.invalid/.insteadOf",
                str(self.mirror_root) + "/",
            ],
            checkout,
        )

        completed = self._run()
        self.assertNotEqual(completed.returncode, 0)
        self.assertEqual(self._head(checkout), old)
        self.assertIn("failed alpha", completed.stderr)
        self.assertNotIn("https://example.invalid", completed.stdout + completed.stderr)

    def test_unsupported_mirror_scheme_fails_without_touching_origin(self) -> None:
        _, _, checkout = self._make_repo("alpha")
        old = self._head(checkout)
        completed = self._run(GITHUB_REPO_SYNC_MIRROR="https://github.com/smores56")
        self.assertNotEqual(completed.returncode, 0)
        self.assertIn("unsupported mirror URL scheme", completed.stderr)
        self.assertEqual(self._head(checkout), old)
        self.assertEqual(
            self._git(["remote", "get-url", "origin"], checkout).stdout.strip(),
            "https://github.com/smores56/alpha.git",
        )


if __name__ == "__main__":
    unittest.main()
