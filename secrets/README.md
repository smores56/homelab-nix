# Secrets

Encrypted secrets only. Host-specific and service secrets get their own
SOPS-encrypted file (`secrets/<name>.yaml`) so a host decrypts only what it
needs. `.sops.yaml` defines the admin and YubiKey recipients; host recipients
are added when a host moves.

`secrets/common.yaml` is the single shared file, encrypted to admin, the
YubiKey recipient, and every host machine key. It contains only values every
host needs, currently just `smores-password-hash` (shared by the `smores` and
`root` accounts). Do not put host-specific secrets there: any host machine key
can decrypt the whole file.

Create or edit a file with `sops secrets/<name>.yaml`. Never commit an
unencrypted secret or decrypt a vault into the repository.
