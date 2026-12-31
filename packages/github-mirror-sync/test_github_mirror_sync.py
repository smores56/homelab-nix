"""Mirror sync tests using local fixture bare repositories."""

from __future__ import annotations

import fcntl
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from typing import Any

TOKEN = "ghp_mirror_sync_test_token"


class MirrorSyncCase(unittest.TestCase):
    maxDiff = None

    def setUp(self) -> None:
        libexec = os.environ.get("GITHUB_MIRROR_SYNC_LIBEXEC")
        self.assertTrue(libexec, "GITHUB_MIRROR_SYNC_LIBEXEC is not set")
        self.libexec = Path(libexec)
        self.script = self.libexec / "github_mirror_sync.py"
        self.shim_dir = self.libexec / "shim"
        self.askpass = self.shim_dir / "askpass"
        self.bin = Path(os.environ.get("GITHUB_MIRROR_SYNC_BIN", self.libexec.parent.parent / "bin/github-mirror-sync"))
        self.real_git = shutil.which("git")
        self.assertTrue(self.real_git, "git is not on PATH")
        self.tmp = tempfile.TemporaryDirectory(prefix="github-mirror-sync-test-")
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.spool = self.root / "triggers"
        self.spool.mkdir()
        self.mirror_root = self.root / "mirrors"
        self.mirror_root.mkdir()
        self.upstream_root = self.root / "upstream"
        self.lock_file = self.root / "mirror.lock"
        self.credentials = self.root / "credentials"
        self.credentials.mkdir()
        self.token_file = self.credentials / "github-token"
        self.token_file.write_text(TOKEN + "\n", encoding="utf-8")
        self.recorder_log = self.root / "git-argv.jsonl"
        self.recorder = self._write_recorder()
        self._trigger_counter = 0

    def _write_exe(self, path: Path, content: str) -> Path:
        path.write_text(content, encoding="utf-8")
        path.chmod(0o755)
        return path

    def _write_recorder(self) -> Path:
        return self._write_exe(
            self.root / "record-git",
            """#!{python}
import json
import os
import sys

with open(os.environ["GIT_ARGV_LOG"], "a", encoding="utf-8") as handle:
    handle.write(json.dumps(sys.argv[1:]) + "\\n")
sequence_raw = os.environ.get("GIT_ON_FETCH_TRIGGER_SEQUENCE")
if "fetch" in sys.argv[1:] and sequence_raw:
    sequence = json.loads(sequence_raw)
    counter_path = os.environ["GIT_ON_FETCH_TRIGGER_COUNTER"]
    try:
        index = int(open(counter_path, encoding="utf-8").read())
    except (OSError, ValueError):
        index = 0
    if index < len(sequence):
        entry = sequence[index]
        with open(entry[0], "x", encoding="utf-8") as handle:
            handle.write(entry[1])
        open(counter_path, "w", encoding="utf-8").write(str(index + 1))
elif "fetch" in sys.argv[1:] and os.environ.get("GIT_ON_FETCH_TRIGGER_PATH"):
    marker = os.environ["GIT_ON_FETCH_TRIGGER_MARKER"]
    if not os.path.exists(marker):
        with open(os.environ["GIT_ON_FETCH_TRIGGER_PATH"], "x", encoding="utf-8") as handle:
            handle.write(os.environ["GIT_ON_FETCH_TRIGGER_BODY"])
        open(marker, "w", encoding="utf-8").close()
real = os.environ["GIT_REAL_ACTUAL"]
os.execv(real, [real, *sys.argv[1:]])
""".format(python=sys.executable),
        )

    def _git(self, args: list[str], cwd: Path | None = None, *, check: bool = True) -> subprocess.CompletedProcess[str]:
        env = dict(os.environ)
        env.update(
            {
                "GIT_CONFIG_GLOBAL": "/dev/null",
                "GIT_CONFIG_SYSTEM": "/dev/null",
                "GIT_AUTHOR_NAME": "test",
                "GIT_AUTHOR_EMAIL": "test@example.com",
                "GIT_COMMITTER_NAME": "test",
                "GIT_COMMITTER_EMAIL": "test@example.com",
            }
        )
        return subprocess.run(
            [self.real_git, *args],
            cwd=str(cwd) if cwd else None,
            env=env,
            capture_output=True,
            text=True,
            check=check,
        )

    def _env(self, **overrides: Any) -> dict[str, str]:
        env = dict(os.environ)
        env.update(
            {
                "PATH": f"{self.shim_dir}:{env.get('PATH', '')}",
                "GIT_REAL": self.real_git,
                "GIT_ASKPASS": str(self.askpass),
                "GIT_TERMINAL_PROMPT": "0",
                "GIT_CONFIG_GLOBAL": "/dev/null",
                "GIT_CONFIG_SYSTEM": "/dev/null",
                "GITHUB_CAPTURE_TOKEN_FILE": str(self.token_file),
                "GITHUB_MIRROR_SPOOL": str(self.spool),
                "GITHUB_MIRROR_ROOT": str(self.mirror_root),
                "GITHUB_MIRROR_OWNER": "smores56",
                "GITHUB_MIRROR_BASE_URL": self.upstream_root.as_uri(),
                "GITHUB_MIRROR_LOCK": str(self.lock_file),
                "GITHUB_MIRROR_ATTEMPTS": "1",
                "GITHUB_MIRROR_RETRY_DELAY": "0",
            }
        )
        for key, value in overrides.items():
            env[key] = str(value)
        return env

    def _run_sync(self, **overrides: Any) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, str(self.script)],
            env=self._env(**overrides),
            capture_output=True,
            text=True,
            check=False,
            timeout=15,
        )

    def _create_upstream(self, name: str) -> tuple[Path, Path, str]:
        bare = self.upstream_root / "smores56" / f"{name}.git"
        bare.parent.mkdir(parents=True, exist_ok=True)
        self._git(["init", "--bare", "--initial-branch=main", str(bare)])
        work = self.root / "work" / name
        work.mkdir(parents=True)
        self._git(["init", "-b", "main"], work)
        (work / "README.md").write_text(f"{name}\n", encoding="utf-8")
        self._git(["add", "README.md"], work)
        self._git(["commit", "-q", "-m", "initial"], work)
        sha = self._git(["rev-parse", "HEAD"], work).stdout.strip()
        self._git(["remote", "add", "origin", str(bare)], work)
        self._git(["push", "-q", "-u", "origin", "main"], work)
        return bare, work, sha

    def _write_trigger(
        self,
        repo: str,
        *,
        ref: str = "refs/heads/main",
        after: str = "a" * 40,
        name: str | None = None,
        payload: dict[str, Any] | None = None,
        raw: str | None = None,
        delivery: str = "delivery-1",
    ) -> Path:
        if name is None:
            self._trigger_counter += 1
            name = f"{self._trigger_counter:06d}-{time.time_ns()}.json"
        path = self.spool / name
        if raw is not None:
            path.write_text(raw, encoding="utf-8")
        else:
            record = payload if payload is not None else {"repo": repo, "ref": ref, "after": after}
            if delivery is not None and "delivery" not in record:
                record = {**record, "delivery": delivery}
            path.write_text(json.dumps(record), encoding="utf-8")
        return path

    def _git_argv(self) -> list[list[str]]:
        if not self.recorder_log.exists():
            return []
        return [json.loads(line) for line in self.recorder_log.read_text(encoding="utf-8").splitlines() if line]

    def _use_recorder(self, env: dict[str, str]) -> dict[str, str]:
        env.update(
            {
                "GIT_REAL": str(self.recorder),
                "GIT_REAL_ACTUAL": self.real_git,
                "GIT_ARGV_LOG": str(self.recorder_log),
            }
        )
        return env

    def _mirror_ref(self, repo: str, ref: str) -> subprocess.CompletedProcess[str]:
        return self._git(
            ["-C", str(self.mirror_root / repo / "repository"), "rev-parse", "--verify", ref],
            check=False,
        )

    def test_new_repo_initializes_bare_mirror_layout_and_drains_trigger(self) -> None:
        _, work, sha = self._create_upstream("alpha")
        self._git(["tag", "v1", sha], work)
        self._git(["push", "-q", "origin", "refs/tags/v1"], work)

        trigger = self._write_trigger("alpha")
        completed = self._run_sync()
        self.assertEqual(completed.returncode, 0, completed.stderr)
        mirror = self.mirror_root / "alpha" / "repository"
        self.assertTrue((mirror / "HEAD").is_file())
        self.assertEqual(self._git(["-C", str(mirror), "rev-parse", "--is-bare-repository"]).stdout.strip(), "true")
        self.assertEqual(self._mirror_ref("alpha", "refs/heads/main").stdout.strip(), sha)
        self.assertEqual(self._mirror_ref("alpha", "refs/tags/v1").stdout.strip(), sha)
        self.assertEqual(
            self._git(["-C", str(mirror), "config", "--local", "--get", "remote.origin.url"]).stdout.strip(),
            (self.upstream_root / "smores56/alpha.git").as_uri(),
        )
        self.assertFalse(trigger.exists())
        self.assertEqual(list(self.mirror_root.glob(".tmp-*")), [])
        self.assertIn("updated alpha", completed.stderr)

    def test_existing_mirror_updates_force_and_prunes_deleted_refs(self) -> None:
        _, work, sha_a = self._create_upstream("alpha")
        self._git(["branch", "old"], work)
        self._git(["push", "-q", "origin", "old"], work)
        self._git(["tag", "v1"], work)
        self._git(["push", "-q", "origin", "refs/tags/v1"], work)
        self._write_trigger("alpha")
        self.assertEqual(self._run_sync().returncode, 0)

        (work / "README.md").write_text("updated\n", encoding="utf-8")
        self._git(["add", "README.md"], work)
        self._git(["commit", "-q", "-m", "second"], work)
        sha_b = self._git(["rev-parse", "HEAD"], work).stdout.strip()
        self._git(["push", "-q", "origin", "main"], work)
        self._write_trigger("alpha")
        completed = self._run_sync()
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertEqual(self._mirror_ref("alpha", "refs/heads/main").stdout.strip(), sha_b)
        self.assertEqual(self._mirror_ref("alpha", "refs/heads/old").stdout.strip(), sha_a)
        self.assertEqual(self._mirror_ref("alpha", "refs/tags/v1").stdout.strip(), sha_a)

        self._git(["reset", "--hard", sha_a], work)
        self._git(["push", "-q", "--force", "origin", "main"], work)
        self._git(["push", "-q", "origin", ":refs/heads/old"], work)
        self._git(["push", "-q", "origin", ":refs/tags/v1"], work)
        self._git(["tag", "v2", sha_b], work)
        self._git(["push", "-q", "origin", "refs/tags/v2"], work)
        self._write_trigger("alpha")
        completed = self._run_sync()
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertEqual(self._mirror_ref("alpha", "refs/heads/main").stdout.strip(), sha_a)
        self.assertNotEqual(self._mirror_ref("alpha", "refs/heads/old").returncode, 0)
        self.assertNotEqual(self._mirror_ref("alpha", "refs/tags/v1").returncode, 0)
        self.assertEqual(self._mirror_ref("alpha", "refs/tags/v2").stdout.strip(), sha_b)

    def test_invalid_and_non_regular_triggers_are_dropped_without_touching_mirrors(self) -> None:
        bad_json = self._write_trigger("", name="bad.json", raw="{not json")
        traversal = self._write_trigger("../evil", name="traversal.json")
        bad_ref = self._write_trigger("alpha", ref="refs/heads/a?b", name="badref.json")
        bad_branch = self._write_trigger(
            "alpha",
            name="badbranch.json",
            payload={
                "repo": "alpha",
                "ref": "refs/heads/main",
                "after": "a" * 40,
                "default_branch": "../escape",
            },
        )
        deep = self._write_trigger("", name="deep.json", raw="[" * 2000)
        target = self.root / "outside.json"
        target.write_text(json.dumps({"repo": "alpha", "ref": "refs/heads/main", "after": "a" * 40}), encoding="utf-8")
        link = self.spool / "link.json"
        os.symlink(target, link)
        in_progress = self.spool / ".tmp-in-progress"
        in_progress.write_text("partial", encoding="utf-8")

        completed = self._run_sync()
        self.assertEqual(completed.returncode, 0, completed.stderr)
        for path in (bad_json, traversal, bad_ref, bad_branch, deep, link):
            self.assertFalse(path.exists(), path)
        self.assertTrue(target.exists())
        self.assertTrue(in_progress.exists())
        self.assertEqual(list(self.mirror_root.iterdir()), [])
        self.assertIn("dropping invalid trigger", completed.stderr)

    def test_duplicate_triggers_for_same_repo_are_coalesced_and_other_repos_still_sync(self) -> None:
        self._create_upstream("alpha")
        self._create_upstream("beta")
        self._write_trigger("alpha")
        self._write_trigger("beta")
        self.assertEqual(self._run_sync().returncode, 0)
        self.recorder_log.unlink(missing_ok=True)

        first = self._write_trigger("alpha", name="001-alpha.json")
        second = self._write_trigger("alpha", name="002-alpha.json", ref="refs/heads/other")
        third = self._write_trigger("alpha", name="003-alpha.json")
        beta = self._write_trigger("beta", name="004-beta.json")
        env = self._use_recorder(self._env())
        completed = subprocess.run(
            [sys.executable, str(self.script)],
            env=env,
            capture_output=True,
            text=True,
            check=False,
            timeout=15,
        )
        self.assertEqual(completed.returncode, 0, completed.stderr)
        for path in (first, second, third, beta):
            self.assertFalse(path.exists(), path)
        fetch_alpha = 0
        fetch_beta = 0
        for argv in self._git_argv():
            if "fetch" not in argv:
                continue
            if any("alpha/repository" in arg for arg in argv):
                fetch_alpha += 1
            if any("beta/repository" in arg for arg in argv):
                fetch_beta += 1
        self.assertEqual(fetch_alpha, 1)
        self.assertEqual(fetch_beta, 1)

    def test_fetch_failure_preserves_last_good_refs_and_other_repos_still_sync(self) -> None:
        bare, _, sha_a = self._create_upstream("alpha")
        self._create_upstream("beta")
        self._write_trigger("alpha")
        self.assertEqual(self._run_sync().returncode, 0)
        self.assertEqual(self._mirror_ref("alpha", "refs/heads/main").stdout.strip(), sha_a)
        bare.rename(bare.with_name("alpha-missing.git"))

        alpha_trigger = self._write_trigger("alpha", name="001-alpha.json")
        beta_trigger = self._write_trigger("beta", name="002-beta.json")
        completed = self._run_sync(GITHUB_MIRROR_ATTEMPTS="2")
        self.assertNotEqual(completed.returncode, 0)
        self.assertEqual(self._mirror_ref("alpha", "refs/heads/main").stdout.strip(), sha_a)
        self.assertTrue((self.mirror_root / "beta" / "repository" / "HEAD").is_file())
        self.assertFalse(alpha_trigger.exists())
        self.assertFalse(beta_trigger.exists())
        self.assertIn("attempt 1/2", completed.stderr)
        self.assertIn("attempt 2/2", completed.stderr)
        self.assertIn("dropped trigger(s) for alpha after 2 failed attempts", completed.stderr)
        self.assertIn("updated beta", completed.stderr)

    def test_initialization_failure_leaves_no_partial_mirror(self) -> None:
        trigger = self._write_trigger("gamma")
        completed = self._run_sync(GITHUB_MIRROR_ATTEMPTS="2")
        self.assertNotEqual(completed.returncode, 0)
        self.assertFalse((self.mirror_root / "gamma").exists())
        self.assertEqual(list(self.mirror_root.glob(".tmp-*")), [])
        self.assertFalse(trigger.exists())
        self.assertIn("dropped trigger(s) for gamma after 2 failed attempts", completed.stderr)

    def test_mirror_lock_serializes_updates(self) -> None:
        self._create_upstream("alpha")
        self._write_trigger("alpha")
        lock_fd = os.open(self.lock_file, os.O_RDWR | os.O_CREAT, 0o640)
        fcntl.flock(lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        proc = subprocess.Popen(
            [sys.executable, str(self.script)],
            env=self._env(),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        try:
            time.sleep(0.3)
            self.assertIsNone(proc.poll(), "sync should wait for the held mirror lock")
            self.assertFalse((self.mirror_root / "alpha").exists())
        finally:
            fcntl.flock(lock_fd, fcntl.LOCK_UN)
            os.close(lock_fd)
        stdout, stderr = proc.communicate(timeout=10)
        self.assertEqual(proc.returncode, 0, stderr)
        self.assertTrue((self.mirror_root / "alpha" / "repository" / "HEAD").is_file())
        self.assertIn("updated alpha", stderr)

    def test_token_never_appears_in_git_argv_logs_or_config(self) -> None:
        self._create_upstream("alpha")
        self._write_trigger("alpha")
        env = self._use_recorder(self._env())
        completed = subprocess.run(
            [sys.executable, str(self.script)],
            env=env,
            capture_output=True,
            text=True,
            check=False,
            timeout=15,
        )
        self.assertEqual(completed.returncode, 0, completed.stderr)
        argv_text = self.recorder_log.read_text(encoding="utf-8")
        self.assertTrue(argv_text)
        self.assertNotIn(TOKEN, argv_text)
        self.assertNotIn(TOKEN, completed.stdout + completed.stderr)
        config = (self.mirror_root / "alpha" / "repository" / "config").read_text(encoding="utf-8")
        self.assertNotIn(TOKEN, config)
        for path in (self.mirror_root / "alpha" / "repository").rglob("*"):
            if path.is_file():
                self.assertNotIn(TOKEN.encode(), path.read_bytes(), str(path))

    def test_symlinked_spool_directory_is_refused_without_touching_target(self) -> None:
        real_spool = self.root / "outside-spool"
        real_spool.mkdir()
        victim = real_spool / "victim.json"
        victim.write_text(
            json.dumps({"repo": "alpha", "ref": "refs/heads/main", "after": "a" * 40}),
            encoding="utf-8",
        )
        link = self.root / "spool-link"
        os.symlink(real_spool, link)
        completed = self._run_sync(GITHUB_MIRROR_SPOOL=str(link))
        self.assertNotEqual(completed.returncode, 0)
        self.assertTrue(victim.exists())
        self.assertIn("trigger spool", completed.stderr)
        self.assertEqual(list(self.mirror_root.iterdir()), [])

    def test_existing_non_git_repository_directory_is_reinitialized(self) -> None:
        _, _, sha = self._create_upstream("alpha")
        bad = self.mirror_root / "alpha" / "repository"
        bad.mkdir(parents=True)
        (bad / "partial").write_text("broken", encoding="utf-8")
        trigger = self._write_trigger("alpha")
        completed = self._run_sync()
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertFalse(trigger.exists())
        mirror = self.mirror_root / "alpha" / "repository"
        self.assertEqual(self._git(["-C", str(mirror), "rev-parse", "--is-bare-repository"]).stdout.strip(), "true")
        self.assertEqual(self._mirror_ref("alpha", "refs/heads/main").stdout.strip(), sha)

    def test_stale_hidden_temp_directories_are_cleaned(self) -> None:
        _, _, sha = self._create_upstream("alpha")
        stale = self.mirror_root / ".tmp-alpha-dead"
        (stale / "repository").mkdir(parents=True)
        backup = self.mirror_root / "alpha" / ".repository.invalid-old"
        backup.mkdir(parents=True)
        self._write_trigger("alpha")
        completed = self._run_sync()
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertFalse(stale.exists())
        self.assertFalse(backup.exists())
        self.assertEqual(self._mirror_ref("alpha", "refs/heads/main").stdout.strip(), sha)

    def test_lock_timeout_leaves_triggers_pending(self) -> None:
        self._create_upstream("alpha")
        trigger = self._write_trigger("alpha")
        lock_fd = os.open(self.lock_file, os.O_RDWR | os.O_CREAT, 0o640)
        fcntl.flock(lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        try:
            completed = self._run_sync(GITHUB_MIRROR_LOCK_TIMEOUT="0.2", GITHUB_MIRROR_ATTEMPTS="1")
        finally:
            fcntl.flock(lock_fd, fcntl.LOCK_UN)
            os.close(lock_fd)
        self.assertNotEqual(completed.returncode, 0)
        self.assertTrue(trigger.exists())
        self.assertFalse((self.mirror_root / "alpha").exists())
        self.assertIn("mirror busy", completed.stderr)

    def test_repo_budget_defers_later_repos(self) -> None:
        self._create_upstream("alpha")
        self._create_upstream("beta")
        alpha_trigger = self._write_trigger("alpha", name="001-alpha.json")
        beta_trigger = self._write_trigger("beta", name="002-beta.json")
        completed = self._run_sync(GITHUB_MIRROR_MAX_REPOS="1")
        self.assertNotEqual(completed.returncode, 0)
        self.assertFalse(alpha_trigger.exists())
        self.assertTrue(beta_trigger.exists())
        self.assertTrue((self.mirror_root / "alpha" / "repository" / "HEAD").is_file())
        self.assertFalse((self.mirror_root / "beta").exists())
        self.assertIn("run budget", completed.stderr)
        completed = self._run_sync()
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertFalse(beta_trigger.exists())
        self.assertTrue((self.mirror_root / "beta" / "repository" / "HEAD").is_file())

    def test_trigger_removal_failure_is_reported(self) -> None:
        bad_dir = self.spool / "bad-dir.json"
        bad_dir.mkdir()
        completed = self._run_sync()
        self.assertNotEqual(completed.returncode, 0)
        self.assertIn("failed to remove trigger", completed.stderr)
        self.assertTrue(bad_dir.exists())

    def test_duplicate_trigger_arriving_during_fetch_is_coalesced(self) -> None:
        _, _, _ = self._create_upstream("alpha")
        self._write_trigger("alpha")
        self.assertEqual(self._run_sync().returncode, 0)
        self.recorder_log.unlink(missing_ok=True)
        env = self._use_recorder(self._env())
        first = self._write_trigger("alpha", name="001-first.json")
        during = self.spool / "002-during.json"
        marker = self.root / "during-marker"
        duplicate = json.dumps({"repo": "alpha", "ref": "refs/heads/main", "after": "a" * 40})
        env.update(
            {
                "GIT_ON_FETCH_TRIGGER_PATH": str(during),
                "GIT_ON_FETCH_TRIGGER_MARKER": str(marker),
                "GIT_ON_FETCH_TRIGGER_BODY": duplicate,
            }
        )
        completed = subprocess.run(
            [sys.executable, str(self.script)],
            env=env,
            capture_output=True,
            text=True,
            check=False,
            timeout=15,
        )
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertFalse(first.exists())
        self.assertFalse(during.exists())
        fetch_alpha = sum(
            1
            for argv in self._git_argv()
            if "fetch" in argv and any("alpha/repository" in arg for arg in argv)
        )
        self.assertEqual(fetch_alpha, 1)
        self.assertIn("dropping duplicate trigger", completed.stderr)

    def test_acl_repair_runs_after_successful_mirror_update(self) -> None:
        self._create_upstream("alpha")
        self._write_trigger("alpha")
        log = self.root / "acl-repair.log"
        repair = self.root / "acl-repair"
        repair.write_text(
            "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$ACL_REPAIR_LOG\"\n",
            encoding="utf-8",
        )
        repair.chmod(0o755)
        completed = self._run_sync(
            GITHUB_MIRROR_ACL_REPAIR=str(repair),
            GITHUB_MIRROR_ACL_TARGET="/var/srv/github",
            GITHUB_MIRROR_ACL_MARKER="/var/srv/github/.github-acl-repair.marker",
            GITHUB_MIRROR_ACL_EXTRA_USER="github-mirror",
            ACL_REPAIR_LOG=str(log),
        )
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertEqual(
            log.read_text(encoding="utf-8").splitlines(),
            ["/var/srv/github", "/var/srv/github/.github-acl-repair.marker", "github-mirror"],
        )

    def test_acl_repair_runs_once_for_multi_repo_batch(self) -> None:
        self._create_upstream("alpha")
        self._create_upstream("beta")
        self._write_trigger("alpha")
        self._write_trigger("beta")
        log = self.root / "acl-repair.log"
        repair = self.root / "acl-repair"
        repair.write_text(
            "#!/bin/sh\nprintf 'run\\n' >> \"$ACL_REPAIR_LOG\"\n",
            encoding="utf-8",
        )
        repair.chmod(0o755)
        completed = self._run_sync(
            GITHUB_MIRROR_ACL_REPAIR=str(repair),
            GITHUB_MIRROR_ACL_TARGET="/var/srv/github",
            GITHUB_MIRROR_ACL_MARKER="/var/srv/github/.github-acl-repair.marker",
            ACL_REPAIR_LOG=str(log),
        )
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertEqual(log.read_text(encoding="utf-8").splitlines(), ["run"])

    def test_acl_repair_failure_marks_sync_failed_after_consuming_trigger(self) -> None:
        self._create_upstream("alpha")
        trigger = self._write_trigger("alpha")
        marker = self.root / "github-acl.marker"
        pending = self.root / "github-acl.marker.pending"
        repair = self.root / "acl-repair-fail"
        repair.write_text("#!/bin/sh\nexit 1\n", encoding="utf-8")
        repair.chmod(0o755)
        completed = self._run_sync(
            GITHUB_MIRROR_ACL_REPAIR=str(repair),
            GITHUB_MIRROR_ACL_TARGET=str(self.root),
            GITHUB_MIRROR_ACL_MARKER=str(marker),
            GITHUB_MIRROR_ATTEMPTS="2",
        )
        self.assertNotEqual(completed.returncode, 0)
        self.assertIn("failed to repair GitHub ACLs after mirror sync", completed.stderr)
        self.assertIn("ACL repair failed", completed.stderr)
        self.assertNotIn("attempt 2/2", completed.stderr)
        self.assertFalse(trigger.exists())
        self.assertTrue((self.mirror_root / "alpha" / "repository").is_dir())
        self.assertTrue(pending.exists())

        repair.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        retried = self._run_sync(
            GITHUB_MIRROR_ACL_REPAIR=str(repair),
            GITHUB_MIRROR_ACL_TARGET=str(self.root),
            GITHUB_MIRROR_ACL_MARKER=str(marker),
        )
        self.assertEqual(retried.returncode, 0, retried.stderr)
        self.assertFalse(pending.exists())

    def test_acl_repair_timeout_kills_process_group(self) -> None:
        sys.path.insert(0, str(self.libexec))
        import github_mirror_sync

        pid_file = self.root / "acl-child.pid"
        repair = self._write_exe(
            self.root / "acl-hang",
            f"#!{sys.executable}\n"
            "import os, time\n"
            "child = os.fork()\n"
            "if child == 0:\n"
            "    time.sleep(30)\n"
            "    os._exit(0)\n"
            f"open({str(pid_file)!r}, 'w').write(str(child))\n"
            "time.sleep(30)\n",
        )
        with self.assertRaisesRegex(github_mirror_sync.MirrorError, "timed out"):
            github_mirror_sync.repair_acl(
                str(repair),
                "/var/srv/github",
                "/var/srv/github/.github-acl-repair.marker",
                timeout=0.5,
            )
        child = int(pid_file.read_text(encoding="utf-8"))
        deadline = time.monotonic() + 2
        while time.monotonic() < deadline:
            try:
                os.kill(child, 0)
            except ProcessLookupError:
                break
            time.sleep(0.05)
        else:
            self.fail("ACL repair timeout left a child process alive")

    def test_run_budget_still_drops_repo_after_bounded_failed_attempts(self) -> None:
        trigger = self._write_trigger("alpha")
        completed = self._run_sync(
            GITHUB_MIRROR_RUN_TIMEOUT="0.5",
            GITHUB_MIRROR_RETRY_DELAY="1.0",
            GITHUB_MIRROR_ATTEMPTS="2",
        )
        self.assertNotEqual(completed.returncode, 0)
        self.assertFalse(trigger.exists())
        self.assertFalse((self.mirror_root / "alpha").exists())
        self.assertIn("attempt 1/2", completed.stderr)
        self.assertIn("attempt 2/2", completed.stderr)
        self.assertIn("dropped trigger(s) for alpha after 2 failed attempts", completed.stderr)

    def test_same_batch_superseded_commit_revisit_is_not_dropped(self) -> None:
        _, _, sha = self._create_upstream("alpha")
        self._write_trigger("alpha")
        self.assertEqual(self._run_sync().returncode, 0)
        self.recorder_log.unlink(missing_ok=True)

        first = self._write_trigger("alpha", name="001-old.json", after=sha)
        second = self._write_trigger("alpha", name="002-new.json", after="b" * 40)
        third = self.spool / "003-old-again.json"
        third_body = json.dumps({"repo": "alpha", "ref": "refs/heads/main", "after": sha})
        counter = self.root / "fetch-sequence-counter-superseded"
        env = self._use_recorder(self._env())
        env.update(
            {
                "GIT_ON_FETCH_TRIGGER_SEQUENCE": json.dumps([[str(third), third_body]]),
                "GIT_ON_FETCH_TRIGGER_COUNTER": str(counter),
            }
        )
        completed = subprocess.run(
            [sys.executable, str(self.script)],
            env=env,
            capture_output=True,
            text=True,
            check=False,
            timeout=15,
        )
        self.assertEqual(completed.returncode, 0, completed.stderr)
        for path in (first, second, third):
            self.assertFalse(path.exists(), path)
        fetch_alpha = sum(
            1
            for argv in self._git_argv()
            if "fetch" in argv and any("alpha/repository" in arg for arg in argv)
        )
        self.assertEqual(fetch_alpha, 2)
        self.assertNotIn("dropping duplicate trigger", completed.stderr)

    def test_revisited_commit_after_newer_fetch_is_not_dropped_as_duplicate(self) -> None:
        _, _, sha = self._create_upstream("alpha")
        self._write_trigger("alpha")
        self.assertEqual(self._run_sync().returncode, 0)
        self.recorder_log.unlink(missing_ok=True)

        first = self._write_trigger("alpha", name="001-a.json", after=sha)
        second = self.spool / "002-b.json"
        third = self.spool / "003-a-again.json"
        second_body = json.dumps({"repo": "alpha", "ref": "refs/heads/main", "after": "b" * 40})
        third_body = json.dumps({"repo": "alpha", "ref": "refs/heads/main", "after": sha})
        counter = self.root / "fetch-sequence-counter"
        env = self._use_recorder(self._env())
        env.update(
            {
                "GIT_ON_FETCH_TRIGGER_SEQUENCE": json.dumps(
                    [[str(second), second_body], [str(third), third_body]]
                ),
                "GIT_ON_FETCH_TRIGGER_COUNTER": str(counter),
            }
        )
        completed = subprocess.run(
            [sys.executable, str(self.script)],
            env=env,
            capture_output=True,
            text=True,
            check=False,
            timeout=15,
        )
        self.assertEqual(completed.returncode, 0, completed.stderr)
        for path in (first, second, third):
            self.assertFalse(path.exists(), path)
        fetch_alpha = sum(
            1
            for argv in self._git_argv()
            if "fetch" in argv and any("alpha/repository" in arg for arg in argv)
        )
        self.assertEqual(fetch_alpha, 3)
        self.assertNotIn("dropping duplicate trigger", completed.stderr)

    def test_dangling_symlink_repo_parent_is_rejected(self) -> None:
        target = self.root / "missing-target"
        link = self.mirror_root / "alpha"
        os.symlink(target, link)
        trigger = self._write_trigger("alpha")
        completed = self._run_sync()
        self.assertNotEqual(completed.returncode, 0)
        self.assertTrue(link.is_symlink())
        self.assertFalse(target.exists())
        self.assertFalse(trigger.exists())
        self.assertIn("symlink", completed.stderr)

    def test_push_default_branch_updates_head_even_when_old_branch_exists(self) -> None:
        _, work, sha = self._create_upstream("alpha")
        self._git(["branch", "trunk"], work)
        self._git(["push", "-q", "origin", "trunk"], work)
        self._write_trigger(
            "alpha",
            payload={
                "repo": "alpha",
                "ref": "refs/heads/main",
                "after": sha,
                "default_branch": "trunk",
            },
        )
        completed = self._run_sync()
        self.assertEqual(completed.returncode, 0, completed.stderr)
        mirror = self.mirror_root / "alpha" / "repository"
        self.assertEqual(self._git(["-C", str(mirror), "symbolic-ref", "HEAD"]).stdout.strip(), "refs/heads/trunk")
        self.assertEqual(self._mirror_ref("alpha", "refs/heads/main").stdout.strip(), sha)

    def test_mirror_head_recovers_after_default_branch_rename(self) -> None:
        bare, work, sha = self._create_upstream("alpha")
        self._write_trigger("alpha")
        self.assertEqual(self._run_sync().returncode, 0)
        self.assertEqual(
            self._git(["-C", str(self.mirror_root / "alpha" / "repository"), "symbolic-ref", "HEAD"]).stdout.strip(),
            "refs/heads/main",
        )
        self._git(["checkout", "-q", "-b", "trunk"], work)
        self._git(["push", "-q", "origin", "trunk"], work)
        self._git(["symbolic-ref", "HEAD", "refs/heads/trunk"], bare)
        self._git(["push", "-q", "origin", ":refs/heads/main"], work)
        self._write_trigger("alpha")
        completed = self._run_sync()
        self.assertEqual(completed.returncode, 0, completed.stderr)
        mirror = self.mirror_root / "alpha" / "repository"
        self.assertEqual(self._git(["-C", str(mirror), "symbolic-ref", "HEAD"]).stdout.strip(), "refs/heads/trunk")
        self.assertEqual(self._mirror_ref("alpha", "refs/heads/trunk").stdout.strip(), sha)
        self.assertNotEqual(self._mirror_ref("alpha", "refs/heads/main").returncode, 0)

    def test_installed_wrapper_runs_sync_and_askpass_uses_credentials_directory(self) -> None:
        self.assertTrue(self.bin.is_file(), f"{self.bin} is missing")
        wrapper = self.bin.read_text(encoding="utf-8")
        self.assertIn(str(self.shim_dir), wrapper)
        self.assertIn("GIT_ASKPASS", wrapper)
        self.assertIn("GIT_REAL", wrapper)

        _, _, sha = self._create_upstream("wrapped")
        trigger = self._write_trigger("wrapped")
        completed = subprocess.run(
            [str(self.bin)],
            env=self._env(),
            capture_output=True,
            text=True,
            check=False,
            timeout=15,
        )
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertFalse(trigger.exists())
        self.assertEqual(self._mirror_ref("wrapped", "refs/heads/main").stdout.strip(), sha)

        env = dict(os.environ)
        env.pop("GITHUB_CAPTURE_TOKEN_FILE", None)
        env["CREDENTIALS_DIRECTORY"] = str(self.credentials)
        password = subprocess.run(
            [str(self.askpass), "Password for 'https://github.com': "],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(password.returncode, 0, password.stderr)
        self.assertEqual(password.stdout.strip(), TOKEN)
        username = subprocess.run(
            [str(self.askpass), "Username for 'https://github.com': "],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(username.returncode, 0, username.stderr)
        self.assertEqual(username.stdout.strip(), "x-access-token")


if __name__ == "__main__":
    unittest.main()
