"""The family-password verifier: scrypt bounds, tamper behaviour and CLI guard."""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from homelab.recovery.credentials import (
    CredentialError,
    hash_password,
    password_strength_error,
    read_secret_file,
    read_verifier,
    verify_password,
    write_verifier,
)

STRONG = "correct horse battery staple anchor window"
FAST = {"name": "scrypt", "n": 16384, "r": 8, "p": 1}


class VerifierTests(unittest.TestCase):
    def test_round_trip(self) -> None:
        verifier = hash_password(STRONG, kdf=FAST)
        self.assertTrue(verify_password(verifier, STRONG))
        self.assertFalse(verify_password(verifier, "correct horse battery staple anchor windox"))
        self.assertEqual(verifier["version"], 1)
        self.assertEqual(verifier["kdf"]["name"], "scrypt")
        self.assertNotIn(STRONG, json.dumps(verifier))

    def test_tampered_hash_fails_closed(self) -> None:
        verifier = hash_password(STRONG, kdf=FAST)
        verifier["hash"] = verifier["hash"][:-4]
        with self.assertRaises(CredentialError):
            verify_password(verifier, STRONG)

    def test_tampered_kdf_fails_closed(self) -> None:
        verifier = hash_password(STRONG, kdf=FAST)
        verifier["kdf"]["n"] = 32768
        self.assertFalse(verify_password(verifier, STRONG))

    def test_kdf_bounds_are_checked_before_allocation(self) -> None:
        verifier = hash_password(STRONG, kdf=FAST)
        verifier["kdf"]["n"] = 2**30
        with self.assertRaises(CredentialError):
            verify_password(verifier, STRONG)

    def test_every_kdf_component_is_bounded(self) -> None:
        for field, value in (("n", 2), ("r", 64), ("p", 3)):
            with self.subTest(field=field):
                verifier = hash_password(STRONG, kdf=FAST)
                verifier["kdf"][field] = value
                with self.assertRaises(CredentialError):
                    verify_password(verifier, STRONG)

    def test_unknown_kdf_field_is_refused(self) -> None:
        with self.assertRaises(CredentialError):
            hash_password(STRONG, kdf={**FAST, "extra": 1})

    def test_kdf_without_salt_gets_one(self) -> None:
        verifier = hash_password(STRONG, kdf=FAST)
        self.assertIn("salt", verifier["kdf"])
        self.assertTrue(verify_password(verifier, STRONG))

    def test_unknown_version_is_refused(self) -> None:
        verifier = hash_password(STRONG, kdf=FAST)
        verifier["version"] = 2
        with self.assertRaises(CredentialError):
            verify_password(verifier, STRONG)

    def test_default_kdf_is_strong(self) -> None:
        verifier = hash_password(STRONG)
        self.assertEqual(verifier["kdf"]["n"], 131072)
        self.assertEqual(verifier["kdf"]["r"], 8)
        self.assertEqual(verifier["kdf"]["p"], 1)

    def test_salt_is_fresh(self) -> None:
        first = hash_password(STRONG, kdf=FAST)
        second = hash_password(STRONG, kdf=FAST)
        self.assertNotEqual(first["kdf"]["salt"], second["kdf"]["salt"])

    def test_write_read_round_trip(self) -> None:
        verifier = hash_password(STRONG, kdf=FAST)
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "family-password-hash"
            write_verifier(path, verifier)
            self.assertEqual(read_verifier(path), verifier)
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
            self.assertEqual(list(Path(tmp).glob(".family-password-hash.*")), [])

    def test_invalid_json_is_refused(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "family-password-hash"
            path.write_text("not json")
            with self.assertRaises(CredentialError):
                read_verifier(path)

    def test_large_verifier_is_refused(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "family-password-hash"
            path.write_bytes(b"x" * ((1 << 16) + 1))
            with self.assertRaises(CredentialError):
                read_verifier(path)

    def test_secret_file_reads_first_line_and_never_leaks_value(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "restic-password"
            path.write_text("synthetic-value\n")
            self.assertEqual(read_secret_file(path, "restic-password"), "synthetic-value")
            path.write_text("")
            with self.assertRaises(CredentialError) as raised:
                read_secret_file(path, "restic-password")
            self.assertNotIn("synthetic-value", str(raised.exception))


class PasswordTests(unittest.TestCase):
    def test_weak_passwords_are_refused(self) -> None:
        for password in (
            "short",
            "a" * 24,
            "only five words here",
            "one two three four five six",
            "aaa bbb ccc ddd eee fff",
            "password1 password2 password3 password4 password5 password6",
        ):
            with self.subTest(password=password):
                self.assertIsNotNone(password_strength_error(password))

    def test_six_words_are_accepted(self) -> None:
        self.assertIsNone(password_strength_error(STRONG))

    def test_24_distinct_characters_are_accepted(self) -> None:
        self.assertIsNone(password_strength_error("Tr0ub4dor&3CorrectHorse!"))

    def test_hash_refuses_a_weak_password(self) -> None:
        with self.assertRaises(CredentialError):
            hash_password("short", kdf=FAST)


class CliTests(unittest.TestCase):
    def test_cli_writes_a_verifier_without_printing_the_password(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            password_file = tmp_path / "password"
            password_file.write_text(STRONG + "\n", encoding="utf-8")
            password_file.chmod(0o600)
            out = tmp_path / "family-password-hash"
            result = subprocess.run(
                [
                    sys.executable,
                    "-m",
                    "homelab.recovery.credentials",
                    "--password-file",
                    str(password_file),
                    "--out",
                    str(out),
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertNotIn(STRONG, result.stdout + result.stderr)
            self.assertTrue(out.exists())
            self.assertTrue(verify_password(read_verifier(out), STRONG))

    def test_cli_refuses_weak_password_file(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            password_file = tmp_path / "password"
            password_file.write_text("short\n", encoding="utf-8")
            password_file.chmod(0o600)
            out = tmp_path / "family-password-hash"
            result = subprocess.run(
                [
                    sys.executable,
                    "-m",
                    "homelab.recovery.credentials",
                    "--password-file",
                    str(password_file),
                    "--out",
                    str(out),
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("six distinct words", result.stderr)
            self.assertFalse(out.exists())


if __name__ == "__main__":
    unittest.main()
