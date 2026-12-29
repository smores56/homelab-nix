# recovery-reader

The edge's offline recovery reader: a loopback HTTP gate (`127.0.0.1:9898`)
in front of copyparty (`127.0.0.1:3923`) over a temporary restic FUSE view.
It serves the newest snapshot tagged `unit:<service>` and `verified`, using
the stable `/raw` and `/state` namespace, and it does not depend on smortress.

## Runtime credentials

Nothing secret is in the Nix store or in the package. The systemd unit
(`modules/edge/recovery.nix`) passes four runtime credentials through
`LoadCredential=`, sourced from root-only files (normally sops-nix secrets):

| Credential name | File content |
| --- | --- |
| `family-password-hash` | scrypt verifier JSON from `recovery-hash-password` |
| `restic-password` | restic repository password |
| `r2-access-key-id` | read-only R2 access key ID |
| `r2-secret-access-key` | read-only R2 secret access key |

The family password itself is never stored: only its salt, scrypt parameters
and derived hash are kept. Generate the verifier with the packaged CLI and
feed its output to the secret store (for example as a one-line JSON secret):

```sh
nix shell .#recovery-reader -c recovery-hash-password --out /tmp/family-password-hash
```

The reader accepts the Basic login only when scrypt re-derives that hash, then
loads the restic/R2 credentials on successful authentication. `/lock` clears
the cached credentials, removes the restic password file and unmounts the view.
The decrypted view exists only under `/run/recovery` (tmpfs); the cache holds
only restic's encrypted pack/index copies.

## Tests

The package build runs the Python unit tests (verifier bounds and tamper
checks, snapshot selection, mount/auth flow against a fake restic, and the
loopback HTTP surface). `modules/edge/checks.nix` adds a packaged copyparty
view check covering directory listing through a symlink, a ranged `206`,
WebDAV `PROPFIND 207`, folder zip, and zero writes into the view.
