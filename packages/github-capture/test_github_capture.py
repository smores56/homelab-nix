"""Driver, shim, askpass and manifest tests for github-capture."""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any

TOKEN = "ghp_testtoken"
VERSION = "0.69.1"


def _write_exe(path: Path, content: str) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")
    path.chmod(0o755)
    return path


def _python_exe(script: str) -> str:
    return f"#!{sys.executable}\n{script}"


TYPE_STUB = _python_exe(
    """\
import sys
print(" ".join(sys.argv[1:]))
"""
)

TOOL_STUB = _python_exe(
    """\
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

args = sys.argv[1:]
Path(os.environ["STUB_ARGV"]).write_text("\\n".join(args) + "\\n", encoding="utf-8")
Path(os.environ["STUB_PATH"]).write_text(os.environ.get("PATH", ""), encoding="utf-8")
Path(os.environ["STUB_ENV"]).write_text(json.dumps({
    key: os.environ.get(key)
    for key in ("GIT_ASKPASS", "GIT_TERMINAL_PROMPT", "GIT_CONFIG_GLOBAL", "GIT_CONFIG_SYSTEM", "CREDENTIALS_DIRECTORY")
}), encoding="utf-8")

out = Path(".")
index = 0
while index < len(args):
    if args[index] in ("-o", "--output-directory"):
        out = Path(args[index + 1])
        index += 2
    else:
        index += 1

token = os.environ["STUB_TOKEN"]
print(f"Updating alpha from https://{token}:x-oauth-basic@github.com/smores56/alpha.git")
repos = os.environ.get("STUB_REPOS", "alpha beta").split()
mode = os.environ.get("STUB_MODE", "ok")
if mode == "skip":
    repos = ["alpha"]
    print("Skipping beta (repository not accessible - may be empty, private, or credentials invalid)")
if mode == "skipwiki":
    print("Skipping alpha wiki (wiki is enabled but has no content)")
if mode == "incremental":
    print("Skipping issue 7 because it wasn't modified")
if mode == "skipresource":
    print("Skipping remaining resources for smores56/alpha")
if mode == "gitfailed":
    print("git returned 128:\\n\\tfetch --all --force --tags --prune")
if mode == "emptycapture":
    repos = []
if mode == "wronguser":
    print("Authenticated user is different from user being backed up, thus private repositories cannot be accessed")
for name in repos:
    directory = out / "repositories" / name
    directory.mkdir(parents=True, exist_ok=True)
    (directory / "issues").mkdir(exist_ok=True)
    if mode == "badrepo":
        (directory / "repository").mkdir(exist_ok=True)
        continue
    work = Path(os.environ["STUB_OUT"]) / f"work-{name}"
    if work.exists():
        shutil.rmtree(work)
    repo = directory / "repository"
    if repo.exists():
        shutil.rmtree(repo)
    subprocess.run(["git", "init", "-q", str(work)], check=True)
    if mode != "empty" and name != "beta":
        subprocess.run(
            ["git", "-C", str(work), "commit", "-q", "--allow-empty", "-m", "capture"],
            check=True,
            env=dict(
                os.environ,
                GIT_AUTHOR_NAME="t",
                GIT_AUTHOR_EMAIL="t@example.com",
                GIT_COMMITTER_NAME="t",
                GIT_COMMITTER_EMAIL="t@example.com",
            ),
        )
    subprocess.run(
        ["git", "clone", "-q", "--bare", str(work), str(repo)],
        check=True,
        stderr=subprocess.DEVNULL,
    )
"""
)

RECORD_GIT = _python_exe(
    """\
import os
import sys
from pathlib import Path

Path(os.environ["STUB_ARGV"]).write_text("\\n".join(sys.argv[1:]) + "\\n", encoding="utf-8")
"""
)


class CaptureCase(unittest.TestCase):
    maxDiff = None

    def setUp(self) -> None:
        self.assertTrue(os.environ.get("GITHUB_CAPTURE_BIN"), "GITHUB_CAPTURE_BIN is not set")
        self.assertTrue(os.environ.get("GITHUB_CAPTURE_LIBEXEC"), "GITHUB_CAPTURE_LIBEXEC is not set")
        self.bin = Path(os.environ["GITHUB_CAPTURE_BIN"])
        self.libexec = Path(os.environ["GITHUB_CAPTURE_LIBEXEC"])
        self.tmp = Path(tempfile.mkdtemp(prefix="github-capture-test-"))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.real_git = shutil.which("git")
        self.assertTrue(self.real_git)

    def _setup_capture(self, extra_env: dict[str, str] | None = None) -> dict[str, Any]:
        tmp = Path(tempfile.mkdtemp(dir=self.tmp))
        creds = tmp / "creds"
        root = tmp / "archive"
        bin_dir = tmp / "bin"
        out = tmp / "out"
        mountinfo = tmp / "mountinfo"
        for directory in (creds, root, bin_dir, out):
            directory.mkdir(parents=True, exist_ok=True)
        (creds / "github-token").write_text(TOKEN + "\n", encoding="utf-8")
        mountinfo.write_text(
            f"1 0 8:1 / {root} rw - zfs tank/raw/github rw\n", encoding="utf-8"
        )
        version_file = tmp / "version"
        version_file.write_text(VERSION + "\n", encoding="utf-8")
        tool_path = _write_exe(bin_dir / "github-backup", TOOL_STUB)
        argv_path = tmp / "argv"
        path_path = tmp / "path"
        env_path = tmp / "tool-env"
        record_git = _write_exe(tmp / "record-git", RECORD_GIT)
        env = {
            **os.environ,
            "STUB_TOKEN": TOKEN,
            "STUB_ARGV": str(argv_path),
            "STUB_PATH": str(path_path),
            "STUB_ENV": str(env_path),
            "STUB_OUT": str(out),
            "STUB_REPOS": "alpha beta",
            "STUB_MODE": "ok",
            "GITHUB_CAPTURE_ROOT": str(root),
            "GITHUB_CAPTURE_RAW_ROOT": str(tmp / "raw"),
            "GITHUB_CAPTURE_MOUNTINFO": str(mountinfo),
            "GITHUB_CAPTURE_TOKEN_FILE": str(creds / "github-token"),
            "GITHUB_CAPTURE_PATH": str(tool_path),
            "GITHUB_CAPTURE_VERSION_FILE": str(version_file),
            "GITHUB_CAPTURE_STAT": "stat",
        }
        if extra_env:
            env.update(extra_env)
        return {
            "env": env,
            "tmp": tmp,
            "creds": creds,
            "root": root,
            "bin": bin_dir,
            "mountinfo": mountinfo,
            "tool": tool_path,
            "version": version_file,
            "argv": argv_path,
            "path": path_path,
            "tool_env": env_path,
            "record_git": record_git,
        }

    def _capture(self, spec: dict[str, Any], **overrides: str) -> subprocess.CompletedProcess[str]:
        env = dict(spec["env"])
        env.update(overrides)
        return subprocess.run(
            [str(self.bin)],
            env=env,
            cwd=spec["tmp"],
            capture_output=True,
            text=True,
            check=False,
        )

    def _manifest_path(self, spec: dict[str, Any]) -> Path:
        return spec["root"] / "github" / "manifest.json"

    def test_shims_strip_credentials_and_preserve_arguments(self) -> None:
        spec = self._setup_capture()
        shim = self.libexec / "shim" / "git"
        env = dict(spec["env"])
        env["GIT_REAL"] = str(spec["record_git"])
        for args, sentinel in (
            (
                [
                    "clone",
                    "--mirror",
                    f"https://{TOKEN}:x-oauth-basic@github.com/smores56/alpha.git",
                    str(spec["tmp"] / "mirror"),
                ],
                "https://github.com/smores56/alpha.git",
            ),
            (
                [
                    "remote",
                    "set-url",
                    "origin",
                    f"https://oauth2:{TOKEN}@github.com/smores56/alpha.git",
                ],
                "https://github.com/smores56/alpha.git",
            ),
            (
                [
                    "clone",
                    f"https://x-access-token:{TOKEN}@github.com/smores56/alpha.git",
                    str(spec["tmp"] / "m2"),
                ],
                "https://github.com/smores56/alpha.git",
            ),
        ):
            completed = subprocess.run(
                [str(shim), *args], env=env, capture_output=True, text=True, check=False
            )
            self.assertEqual(completed.returncode, 0, completed.stderr)
            recorded = spec["argv"].read_text(encoding="utf-8").splitlines()
            self.assertIn(sentinel, recorded)
            self.assertFalse(any(TOKEN in line for line in recorded))

        completed = subprocess.run(
            [str(shim), "--git-dir=/tmp/x", "rev-parse", "--git-dir"],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(completed.returncode, 0)
        self.assertEqual(
            spec["argv"].read_text(encoding="utf-8").splitlines(),
            ["--git-dir=/tmp/x", "rev-parse", "--git-dir"],
        )
        completed = subprocess.run(
            [str(shim), "ls-remote", "git@github.com:smores56/alpha.git"],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(completed.returncode, 0)
        self.assertEqual(
            spec["argv"].read_text(encoding="utf-8").splitlines(),
            ["ls-remote", "git@github.com:smores56/alpha.git"],
        )

        repo = spec["tmp"] / "repo"
        subprocess.run(["git", "init", "-q", str(repo)], check=True)
        env["GIT_REAL"] = self.real_git
        added = subprocess.run(
            [
                str(shim),
                "-C",
                str(repo),
                "remote",
                "add",
                "origin",
                f"https://{TOKEN}:x-oauth-basic@github.com/smores56/alpha.git",
            ],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(added.returncode, 0, added.stderr)
        config = (repo / ".git" / "config").read_text(encoding="utf-8")
        self.assertNotIn(TOKEN, config)
        self.assertIn("url = https://github.com/smores56/alpha.git", config)

    def test_askpass_answers_password_and_username_and_fails_closed(self) -> None:
        spec = self._setup_capture()
        askpass = self.libexec / "askpass"
        env = dict(spec["env"])
        password = subprocess.run(
            [str(askpass), "Password for 'https://github.com': "],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(password.returncode, 0, password.stderr)
        self.assertEqual(password.stdout.strip(), TOKEN)
        username = subprocess.run(
            [str(askpass), "Username for 'https://github.com': "],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(username.returncode, 0, username.stderr)
        self.assertEqual(username.stdout.strip(), "x-access-token")

        missing = dict(env, GITHUB_CAPTURE_TOKEN_FILE=str(spec["creds"] / "missing"))
        failed = subprocess.run(
            [str(askpass), "Password for 'https://github.com': "],
            env=missing,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(failed.returncode, 0)
        self.assertIn("unreadable", failed.stderr)

        empty_file = spec["creds"] / "empty-token"
        empty_file.write_text("", encoding="utf-8")
        empty = subprocess.run(
            [str(askpass), "Password for 'https://github.com': "],
            env=dict(env, GITHUB_CAPTURE_TOKEN_FILE=str(empty_file)),
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(empty.returncode, 0)
        self.assertIn("is empty", empty.stderr)

    def test_driver_refuses_without_tool_or_mount(self) -> None:
        spec = self._setup_capture()
        no_tool = self._capture(spec, GITHUB_CAPTURE_PATH="")
        self.assertNotEqual(no_tool.returncode, 0)
        self.assertIn("GITHUB_CAPTURE_PATH is unset", no_tool.stderr)
        self.assertFalse(spec["argv"].exists())

        unmounted = self._setup_capture()
        unmounted["mountinfo"].write_text(
            "1 0 8:1 / /elsewhere rw - zfs other rw\n", encoding="utf-8"
        )
        refused = self._capture(unmounted)
        self.assertNotEqual(refused.returncode, 0)
        self.assertIn("is not a mountpoint", refused.stderr)

        raw_mounted = self._setup_capture()
        raw = raw_mounted["tmp"] / "raw"
        raw_root = raw / "github"
        raw_root.mkdir(parents=True, exist_ok=True)
        raw_mounted["mountinfo"].write_text(
            f"1 0 8:1 / {raw} rw - zfs tank/raw rw\n", encoding="utf-8"
        )
        accepted = self._capture(
            raw_mounted,
            GITHUB_CAPTURE_ROOT=str(raw_root),
            GITHUB_CAPTURE_RAW_ROOT=str(raw),
        )
        self.assertEqual(accepted.returncode, 0, accepted.stderr)

    def test_driver_refuses_root_owned_or_unwritable_dataset(self) -> None:
        spec = self._setup_capture()
        root = spec["root"]
        root.chmod(0o555)
        try:
            refused = self._capture(spec)
        finally:
            root.chmod(0o755)
        self.assertNotEqual(refused.returncode, 0)
        self.assertIn("is not writable by its owner", refused.stderr)

        root_owned = self._setup_capture()
        stat_stub = _write_exe(root_owned["tmp"] / "stat", _python_exe("print('0 0 750')\n"))
        refused = self._capture(root_owned, GITHUB_CAPTURE_STAT=str(stat_stub))
        self.assertNotEqual(refused.returncode, 0)
        self.assertIn("is owned by root", refused.stderr)

    def test_driver_missing_or_empty_token_fails_closed(self) -> None:
        spec = self._setup_capture()
        missing = self._capture(
            spec, GITHUB_CAPTURE_TOKEN_FILE=str(spec["creds"] / "missing")
        )
        self.assertNotEqual(missing.returncode, 0)
        self.assertIn("LoadCredential did not run", missing.stderr)
        self.assertFalse(spec["argv"].exists())

        empty = self._setup_capture()
        (empty["creds"] / "github-token").write_text("\n", encoding="utf-8")
        failed = self._capture(empty)
        self.assertNotEqual(failed.returncode, 0)
        self.assertIn("is empty", failed.stderr)
        self.assertFalse(empty["argv"].exists())

    def test_capture_invocation_redaction_and_manifest(self) -> None:
        spec = self._setup_capture()
        completed = self._capture(spec)
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertNotIn(TOKEN, completed.stdout + completed.stderr)
        self.assertNotIn(TOKEN, spec["argv"].read_text(encoding="utf-8"))
        self.assertIn("<redacted>", completed.stdout)
        self.assertFalse((spec["root"] / "github" / "github-token").exists())

        argv = spec["argv"].read_text(encoding="utf-8").splitlines()
        self.assertIn(f"file://{spec['creds'] / 'github-token'}", argv)
        for flag in (
            "-P",
            "-F",
            "--repositories",
            "--bare",
            "--lfs",
            "--gists",
            "--wikis",
            "--issues",
            "--issue-comments",
            "--pulls",
            "--pull-comments",
            "--releases",
            "--discussions",
            "--incremental",
        ):
            self.assertIn(flag, argv)
        self.assertIn("--token", argv)
        self.assertNotIn("--token-fine", argv)

        manifest = json.loads(self._manifest_path(spec).read_text(encoding="utf-8"))
        self.assertEqual(manifest["repo_count"], 2)
        self.assertEqual(manifest["tool"], VERSION)
        alpha_head = subprocess.run(
            [
                "git",
                "-C",
                str(spec["root"] / "github" / "repositories" / "alpha" / "repository"),
                "rev-parse",
                "HEAD",
            ],
            capture_output=True,
            text=True,
            check=True,
        ).stdout.strip()
        self.assertEqual(manifest["repos"]["alpha"]["head"], alpha_head)
        self.assertEqual(manifest["repos"]["alpha"]["refs"], 1)
        self.assertIsNone(manifest["repos"]["beta"]["head"])
        self.assertEqual(manifest["repos"]["beta"]["refs"], 0)
        self.assertEqual(list(self._manifest_path(spec).parent.glob("manifest.json.*")), [])

        fine = self._setup_capture()
        fine["env"]["STUB_TOKEN"] = "github_pat_testtoken"
        (fine["creds"] / "github-token").write_text("github_pat_testtoken\n", encoding="utf-8")
        completed_fine = self._capture(fine)
        self.assertEqual(completed_fine.returncode, 0, completed_fine.stderr)
        fine_argv = fine["argv"].read_text(encoding="utf-8").splitlines()
        self.assertIn("--token-fine", fine_argv)
        self.assertNotIn("--token", fine_argv)
        self.assertFalse(any("github_pat_testtoken" in line for line in fine_argv))

    def test_installed_tool_wrapper_places_shim_first_and_sets_git_env(self) -> None:
        wrapper = (self.libexec / "github-backup").read_text(encoding="utf-8")
        shim = str(self.libexec / "shim")
        self.assertIn(shim, wrapper)
        self.assertIn("export GIT_ASKPASS=", wrapper)
        self.assertIn("export GIT_REAL=", wrapper)
        self.assertIn("export GIT_TERMINAL_PROMPT='0'", wrapper)
        self.assertIn("export GIT_CONFIG_GLOBAL='/dev/null'", wrapper)
        self.assertIn("export GIT_CONFIG_SYSTEM='/dev/null'", wrapper)
        version = (self.libexec / "version").read_text(encoding="utf-8").strip()
        self.assertEqual(version, VERSION)
        completed = subprocess.run(
            [str(self.libexec / "github-backup"), "--version"],
            env={**os.environ, "HOME": str(self.tmp)},
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertIn(VERSION, completed.stdout + completed.stderr)

    def test_acl_repair_runs_after_successful_capture(self) -> None:
        spec = self._setup_capture()
        log = spec["tmp"] / "acl-repair.log"
        repair = _write_exe(
            spec["tmp"] / "acl-repair",
            f"#!/bin/sh\nprintf '%s\\n' \"$@\" > {log}\n",
        )
        target = spec["root"]
        marker = target / ".github-acl-repair.marker"
        completed = self._capture(
            spec,
            GITHUB_CAPTURE_ACL_REPAIR=str(repair),
            GITHUB_CAPTURE_ACL_TARGET=str(target),
            GITHUB_CAPTURE_ACL_MARKER=str(marker),
            GITHUB_CAPTURE_ACL_EXTRA_USER="github-mirror",
        )
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertEqual(
            log.read_text(encoding="utf-8").splitlines(),
            [str(target), str(marker), "github-mirror"],
        )

    def test_acl_repair_runs_after_failed_capture(self) -> None:
        spec = self._setup_capture(extra_env={"STUB_MODE": "gitfailed"})
        log = spec["tmp"] / "acl-repair.log"
        repair = _write_exe(
            spec["tmp"] / "acl-repair",
            f"#!/bin/sh\nprintf '%s\\n' \"$@\" >> {log}\n",
        )
        target = spec["root"]
        marker = target / ".github-acl-repair.marker"
        completed = self._capture(
            spec,
            GITHUB_CAPTURE_ACL_REPAIR=str(repair),
            GITHUB_CAPTURE_ACL_TARGET=str(target),
            GITHUB_CAPTURE_ACL_MARKER=str(marker),
            GITHUB_CAPTURE_ACL_EXTRA_USER="github-mirror",
        )
        self.assertNotEqual(completed.returncode, 0)
        self.assertIn("a git command failed", completed.stderr)
        self.assertEqual(
            log.read_text(encoding="utf-8").splitlines(),
            [str(target), str(marker), "github-mirror"],
        )

    def test_capture_failure_modes(self) -> None:
        cases = [
            ("skip", False, "skipped a resource"),
            ("skipresource", False, "skipped a resource"),
            ("gitfailed", False, "a git command failed"),
            ("emptycapture", False, "found no repositories"),
            ("badrepo", False, "not a git repository"),
            ("wronguser", False, "private repositories were not captured"),
            ("skipwiki", True, ""),
            ("incremental", True, ""),
        ]
        for mode, succeeds, needle in cases:
            with self.subTest(mode=mode):
                spec = self._setup_capture(extra_env={"STUB_MODE": mode})
                completed = self._capture(spec)
                self.assertEqual(completed.returncode == 0, succeeds, completed.stderr)
                if needle:
                    self.assertIn(needle, completed.stdout + completed.stderr)
                self.assertNotIn(TOKEN, completed.stdout + completed.stderr)

    def test_manifest_regression_guard_and_atomic_replace(self) -> None:
        spec = self._setup_capture()
        first = self._capture(spec)
        self.assertEqual(first.returncode, 0, first.stderr)
        manifest = self._manifest_path(spec)
        before = manifest.read_text(encoding="utf-8")

        emptied = self._capture(spec, STUB_MODE="empty")
        self.assertNotEqual(emptied.returncode, 0)
        self.assertIn("refusing to replace the previous manifest", emptied.stderr)
        self.assertEqual(manifest.read_text(encoding="utf-8"), before)
        self.assertEqual(list(manifest.parent.glob("manifest.json.*")), [])

        shutil.rmtree(spec["root"] / "github" / "repositories" / "beta")
        fell = self._capture(spec, STUB_REPOS="alpha")
        self.assertNotEqual(fell.returncode, 0)
        self.assertIn("refusing to replace the previous manifest", fell.stderr)
        self.assertEqual(manifest.read_text(encoding="utf-8"), before)

    def test_manifest_records_empty_repositories_and_unknown_tool(self) -> None:
        spec = self._setup_capture(extra_env={"STUB_MODE": "empty"})
        completed = self._capture(
            spec, GITHUB_CAPTURE_VERSION_FILE=str(spec["tmp"] / "missing-version")
        )
        self.assertEqual(completed.returncode, 0, completed.stderr)
        manifest = json.loads(self._manifest_path(spec).read_text(encoding="utf-8"))
        self.assertEqual(manifest["tool"], "unknown")
        self.assertEqual(manifest["repo_count"], 2)
        for name in ("alpha", "beta"):
            self.assertIsNone(manifest["repos"][name]["head"])
            self.assertEqual(manifest["repos"][name]["refs"], 0)


if __name__ == "__main__":
    unittest.main()
