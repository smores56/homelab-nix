"""Unit tests for the DisplayPort EDID re-probe helper."""

from __future__ import annotations

import io
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import dp_edid_reprobe

EDID_OK = bytes.fromhex("00ffffffffffff00") + b"\x00" * 8


def connector(root: Path, name: str, *, status: str, edid: bytes) -> Path:
    path = root / name
    path.mkdir(parents=True)
    (path / "status").write_text(f"{status}\n", encoding="utf-8")
    (path / "edid").write_bytes(edid)
    return path


class FakeClock:
    def __init__(self) -> None:
        self.now = 0.0
        self.sleeps: list[float] = []

    def __call__(self) -> float:
        return self.now

    def sleep(self, seconds: float) -> None:
        self.sleeps.append(seconds)
        self.now += seconds


class DpEdidReprobeTests(unittest.TestCase):
    def test_connectors_lists_only_top_level_dp_connectors(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            first = connector(root, "card0-DP-1", status="connected", edid=EDID_OK)
            connector(root, "card0-DP-1-1", status="connected", edid=b"")
            connector(root, "card0-HDMI-A-1", status="connected", edid=EDID_OK)
            self.assertEqual(dp_edid_reprobe.connectors(root), [first])

    def test_leaves_connector_with_edid_alone(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            conn = connector(root, "card0-DP-1", status="connected", edid=EDID_OK)
            clock = FakeClock()
            self.assertEqual(
                dp_edid_reprobe.run(drm_root=root, clock=clock, sleeper=clock.sleep), 0
            )
            self.assertEqual(clock.sleeps, [])
            self.assertEqual(
                (conn / "status").read_text(encoding="utf-8"), "connected\n"
            )

    def test_probes_connector_and_fails_after_window(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            conn = connector(root, "card0-DP-1", status="connected", edid=b"")
            clock = FakeClock()
            stderr = io.StringIO()
            result = dp_edid_reprobe.run(
                drm_root=root,
                clock=clock,
                sleeper=clock.sleep,
                stderr=stderr,
                window=1,
                fast_for=1,
            )
            self.assertEqual(result, 1)
            self.assertEqual(
                (conn / "status").read_text(encoding="utf-8"), "detect\n"
            )
            self.assertIn("still has no EDID after 1s", stderr.getvalue())
            self.assertIn("restart greetd to retry", stderr.getvalue())

    def test_succeeds_when_edid_appears_after_probe(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            conn = connector(root, "card0-DP-1", status="connected", edid=b"")
            clock = FakeClock()
            wrote = False

            def sleeper(seconds: float) -> None:
                nonlocal wrote
                clock.sleep(seconds)
                if not wrote:
                    (conn / "edid").write_bytes(EDID_OK)
                    wrote = True

            self.assertEqual(
                dp_edid_reprobe.run(
                    drm_root=root,
                    clock=clock,
                    sleeper=sleeper,
                    stderr=io.StringIO(),
                    window=2,
                    fast_for=1,
                ),
                0,
            )
            self.assertEqual(clock.sleeps, [0.25])

    def test_ignores_undocked_connector(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            conn = connector(root, "card0-DP-1", status="disconnected", edid=b"")
            clock = FakeClock()
            self.assertEqual(
                dp_edid_reprobe.run(drm_root=root, clock=clock, sleeper=clock.sleep), 0
            )
            self.assertEqual(clock.sleeps, [])
            self.assertEqual(
                (conn / "status").read_text(encoding="utf-8"), "disconnected\n"
            )

    def test_script_honours_environment_overrides(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            conn = connector(root, "card0-DP-1", status="connected", edid=b"")
            env = {
                "DP_EDID_DRM_ROOT": str(root),
                "DP_EDID_WINDOW": "0.25",
                "DP_EDID_FAST_FOR": "1",
                "PATH": os.environ["PATH"],
            }
            proc = subprocess.run(
                [sys.executable, "dp_edid_reprobe.py"],
                env=env,
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 1, proc.stderr)
            self.assertIn("detect", (conn / "status").read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
