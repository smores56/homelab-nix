# Secrets

Encrypted secrets only. Host-specific and service secrets live under
`secrets/<host>/<service>.yaml` so a host decrypts only its own directory.
`.sops.yaml` defines the admin and YubiKey recipients plus each host's machine
recipient; every file in a host directory uses the same host rule.

`secrets/common.yaml` is the single shared top-level file, encrypted to admin,
the YubiKey recipient, and every host machine key. It contains only values every
host needs, currently just `smores-password-hash` (shared by the `smores` and
`root` accounts). Do not put host-specific secrets there: any host machine key
can decrypt the whole file.

Create or edit a file with `sops secrets/<host>/<service>.yaml`. Never commit
an unencrypted secret or decrypt a vault into the repository.
