"""The family-password verifier and runtime credential files.

The edge never stores the family password. A scrypt verifier (salt, cost
parameters and derived hash) is supplied at runtime through a systemd
credential or root-only file, and the restic password and read-only R2 keys
arrive as separate runtime credential files. Nothing here reads a secret from
the Nix store or logs a secret value.
"""

from __future__ import annotations

import argparse
import base64
import binascii
import getpass
import hashlib
import hmac
import json
import os
import re
import stat
import sys
import tempfile
from pathlib import Path
from typing import Any

VERSION = 1
KDF_NAME = "scrypt"
KEY_BYTES = 32
SALT_BYTES = 32

# 2^17 with r=8 is about 128 MiB and roughly a second per attempt. The bounds
# are the intended format, not a range to experiment in: a tampered verifier
# may not ask the reader for more memory or CPU than production uses.
DEFAULT_KDF: dict[str, Any] = {"name": KDF_NAME, "n": 131072, "r": 8, "p": 1}
KDF_BOUNDS = {"n": (2**14, 2**17), "r": (1, 8), "p": (1, 2)}
KDF_FIELDS = frozenset({"name", "n", "r", "p", "salt"})
SCRYPT_MAXMEM = 256 * 1024 * 1024
MAX_VERIFIER_BYTES = 1 << 16
NUMBER_WORDS = ("one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten")


class CredentialError(Exception):
    """A verifier or runtime credential file the reader must refuse."""


def _looks_like_sequence(words: list[str]) -> bool:
    """Reject obvious ordered phrases and repeated character runs."""
    lowered = [word.lower() for word in words]
    for start in range(len(NUMBER_WORDS) - len(lowered) + 1):
        if tuple(lowered) == NUMBER_WORDS[start : start + len(lowered)]:
            return True
    repeated = sum(1 for word in lowered if len(word) >= 3 and len(set(word)) == 1)
    if repeated >= 3:
        return True
    stems: dict[str, int] = {}
    for word in lowered:
        match = re.fullmatch(r"([a-z]{4,})(\d+)", word)
        if match:
            stems[match.group(1)] = stems.get(match.group(1), 0) + 1
    return any(count >= 4 for count in stems.values())


def password_strength_error(password: str) -> str | None:
    """Why this password is too weak to protect the edge gate, or None."""
    if _looks_like_sequence(password.split()):
        return "password is a predictable sequence; use a generated passphrase"
    words = password.split()
    if (
        len(words) >= 6
        and len({word.lower() for word in words}) >= 6
        and all(len(word) >= 3 for word in words)
    ):
        return None
    if len(password) >= 24 and len(set(password)) >= 12:
        return None
    return (
        "password must be six distinct words or at least 24 characters with 12 distinct characters"
    )


def _b64encode(value: bytes) -> str:
    return base64.b64encode(value).decode("ascii")


def _b64decode(value: Any, field: str) -> bytes:
    if not isinstance(value, str):
        raise CredentialError(f"{field} must be base64 text")
    try:
        return base64.b64decode(value.encode("ascii"), validate=True)
    except (ValueError, UnicodeEncodeError, binascii.Error) as exc:
        raise CredentialError(f"{field} is not valid base64") from exc


def _is_int(value: Any) -> bool:
    return isinstance(value, int) and not isinstance(value, bool)


def _check_kdf(kdf: Any) -> dict[str, Any]:
    if not isinstance(kdf, dict):
        raise CredentialError("kdf must be an object")
    if kdf.get("name") != KDF_NAME:
        raise CredentialError("unsupported kdf")
    if set(kdf) - KDF_FIELDS:
        raise CredentialError("kdf has unknown fields")
    for field, (low, high) in KDF_BOUNDS.items():
        value = kdf.get(field)
        if not _is_int(value) or not low <= value <= high:
            raise CredentialError(f"kdf {field} is out of bounds")
    salt = _b64decode(kdf.get("salt"), "kdf salt")
    if not 16 <= len(salt) <= 64:
        raise CredentialError("kdf salt is the wrong length")
    return kdf


def _check_verifier(verifier: Any) -> dict[str, Any]:
    if not isinstance(verifier, dict):
        raise CredentialError("verifier must be an object")
    if not _is_int(verifier.get("version")) or verifier["version"] != VERSION:
        raise CredentialError("unsupported verifier version")
    _check_kdf(verifier.get("kdf"))
    digest = _b64decode(verifier.get("hash"), "password hash")
    if len(digest) != KEY_BYTES:
        raise CredentialError("password hash is the wrong length")
    return verifier


def _derive_key(password: str, kdf: dict[str, Any]) -> bytes:
    salt = _b64decode(kdf["salt"], "kdf salt")
    try:
        return hashlib.scrypt(
            password.encode("utf-8"),
            salt=salt,
            n=kdf["n"],
            r=kdf["r"],
            p=kdf["p"],
            dklen=KEY_BYTES,
            maxmem=SCRYPT_MAXMEM,
        )
    except ValueError as exc:
        raise CredentialError("kdf parameters are not usable") from exc


def hash_password(
    password: str,
    *,
    kdf: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Build a verifier for one family password."""
    problem = password_strength_error(password)
    if problem is not None:
        raise CredentialError(problem)
    kdf = {**DEFAULT_KDF} if kdf is None else {**kdf}
    if "salt" not in kdf:
        kdf["salt"] = _b64encode(os.urandom(SALT_BYTES))
    _check_kdf(kdf)
    key = _derive_key(password, kdf)
    verifier = {"version": VERSION, "kdf": kdf, "hash": _b64encode(key)}
    return _check_verifier(verifier)


def verify_password(verifier: dict[str, Any], password: str) -> bool:
    """True only when the password derives the stored verifier; fails closed."""
    _check_verifier(verifier)
    kdf = verifier["kdf"]
    expected = _b64decode(verifier["hash"], "password hash")
    actual = _derive_key(password, kdf)
    return hmac.compare_digest(actual, expected)


def read_verifier(path: Path) -> dict[str, Any]:
    """Read and structurally validate a family-password verifier file."""
    try:
        if path.stat().st_size > MAX_VERIFIER_BYTES:
            raise CredentialError(f"{path} is too large")
        verifier = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError, RecursionError) as exc:
        raise CredentialError(f"cannot read {path}: {exc}") from exc
    return _check_verifier(verifier)


def write_verifier(path: Path, verifier: dict[str, Any]) -> None:
    """Write the verifier atomically with owner-only permissions."""
    _check_verifier(verifier)
    path.parent.mkdir(parents=True, exist_ok=True)
    body = json.dumps(verifier, indent=2, sort_keys=True) + "\n"
    descriptor, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
    try:
        os.fchmod(descriptor, 0o600)
        with os.fdopen(descriptor, "w", encoding="utf-8") as handle:
            handle.write(body)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(tmp_name, path)
        os.chmod(path, 0o600)
        dir_fd = os.open(path.parent, os.O_RDONLY)
        try:
            os.fsync(dir_fd)
        finally:
            os.close(dir_fd)
    except BaseException:
        try:
            os.unlink(tmp_name)
        except FileNotFoundError:
            pass
        raise


def read_secret_file(path: Path, name: str) -> str:
    """Read one runtime secret's first line without echoing its value."""
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except (OSError, UnicodeDecodeError) as exc:
        raise CredentialError(f"{name} is unavailable") from exc
    if not lines or not lines[0]:
        raise CredentialError(f"{name} is empty")
    return lines[0]


def _password_from_args(args: argparse.Namespace) -> str:
    if args.password_file is not None:
        password_file = Path(args.password_file)
        try:
            info = password_file.stat()
            if not stat.S_ISREG(info.st_mode) or stat.S_IMODE(info.st_mode) & 0o077:
                raise CredentialError("the password file must be a regular file with mode 0600")
            if info.st_uid != os.getuid():
                raise CredentialError("the password file must be owned by the caller")
            return password_file.read_text(encoding="utf-8").splitlines()[0]
        except (OSError, IndexError) as exc:
            raise CredentialError(f"cannot read the password file: {exc}") from exc
    first = getpass.getpass("family password: ")
    second = getpass.getpass("family password again: ")
    if first != second:
        raise CredentialError("the passwords do not match")
    return first


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Create the runtime verifier for the edge recovery family password."
    )
    parser.add_argument(
        "--out",
        type=Path,
        default=None,
        help="write the verifier to this file instead of standard output",
    )
    parser.add_argument(
        "--password-file",
        type=Path,
        help="read the password from this file instead of prompting (tests)",
    )
    args = parser.parse_args(argv)

    try:
        password = _password_from_args(args)
        verifier = hash_password(password)
        if args.out is None:
            sys.stdout.write(json.dumps(verifier, indent=2, sort_keys=True) + "\n")
        else:
            write_verifier(args.out, verifier)
            print(f"wrote {args.out}")
    except CredentialError as exc:
        print(f"recovery verifier: {exc}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
