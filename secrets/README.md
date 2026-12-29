# Secrets

Encrypted secrets only. Each host or service gets its own SOPS-encrypted file
(`secrets/<name>.yaml`) so a host decrypts only what it needs. `.sops.yaml`
defines the admin and YubiKey recipients; host recipients are added when a host
moves.

Create or edit a file with `sops secrets/<name>.yaml`. Never commit an
unencrypted secret or decrypt a vault into the repository.
