# Secrets

Encrypted secrets only. Secrets live under `secrets/<host>/<service>.yaml`, one
file per service or host feature in its host directory, so a host decrypts only
its own directory.

`.sops.yaml` has one creation rule per host directory, each encrypting to the
admin recipient, the YubiKey recipient (`yk1`) and that host's machine
recipient. `secrets/common.yaml` is the only top-level file, encrypted to
admin, `yk1` and all three machine recipients; it contains only the shared
`smores-password-hash` (used by the `smores` and `root` accounts). Do not put
host-specific secrets there: any host machine key can decrypt the whole file.

Owning feature modules declare host-only secrets as `sops.secrets` and guest
credentials through `guests.<name>.credentials`; host files under
`modules/hosts/` declare no secret lists. Create or edit a file with
`sops secrets/<host>/<service>.yaml`. The
human-assisted split was done with in-memory decrypt/re-encrypt: no plaintext
touched disk, was printed, or was committed. Never commit an unencrypted secret
or private key, and never decrypt a vault into the repository.
