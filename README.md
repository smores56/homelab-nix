# homelab-nix

One Nix flake for a Linux homelab: NixOS hosts, standalone Home Manager on
the server, laptop and edge, services and agents isolated in microVMs,
comin-driven updates from `main`, and SOPS-encrypted secrets.

This repository replaced an older homelab setup. `smortress`, `smorespro`
and `smoresnet` run NixOS from this flake with comin following `main`; the
edge cutover completed 2026-12-30.

## Machines

| Name | Role | System |
| --- | --- | --- |
| `smortress` | Server: storage, backups, build cache, microVM services and agents | NixOS (`x86_64-linux`) |
| `smorespro` | Laptop: desktop, GUI apps, standalone Home Manager | NixOS (`x86_64-linux`) |
| `smoresnet` | Edge: public reverse proxy and cache front; standalone Home Manager | NixOS (`x86_64-linux`) |

Services run as one microVM per component (microvm.nix on QEMU), not
containers: per-service guests such as Immich, Navidrome, Syncthing,
Warpgate and Beszel, plus the personal agent stack (coding, assistant,
gateway, inference, collectors) and the agent-access page.

## Repository layout

```
flake.nix, flake.lock    inputs; flake-parts + import-tree load modules/
default.nix              comin entry point (see below)
modules/                 feature-organized flake-parts modules
  hosts/                 one file per machine
  guests.nix             guest declarations -> microVMs, firewall, proxy
  checks.nix             the all-checks gate
  services/              one file per service
  agents/                agent guests
  system/                base, storage, backups, deploy, tailscale-serve
  home/                  standalone Home Manager features
packages/                only software nixpkgs lacks
secrets/, .sops.yaml     SOPS-encrypted secrets; common.yaml for all-host values
docs/                    architecture notes
.github/                 CI and Dependabot
```

## Evaluating and building

The gate is one output that bundles every check as a Nix build, so
unchanged checks are skipped and rebuilt only when their inputs change:

```sh
nix build .#all-checks
```

Where a Nix daemon is available, `iets` evaluates and builds the same gate:

```sh
iets nix build .#all-checks
iets nix eval --raw .#nixosConfigurations.smortress.config.system.build.toplevel.drvPath
```

`iets` needs a running Nix daemon to build; use stock `nix` where none is
available. The gate and CI details are in
[docs/architecture.md](docs/architecture.md).

`default.nix` is the entry point comin uses with `repositoryType = "nix"`:
it maps every NixOS host to its evaluated `config` and `toplevel`, and keeps
`git+file://` so untracked files never enter the Nix store. CI builds
checks on pull requests; merging to `main` lets comin update each machine.

## Phase 1 comin VM

Phase 1 included `comin-test`, a throwaway local QEMU/KVM VM on `smorespro`.
It proved the update path before the live hosts moved: a merge to `main`
reached the VM through comin and deployed a marker file, a broken change was
blocked by CI, a change that built but failed during switch paged
`/page/fail`, and rollback restored the previous generation with
`nixos-rebuild switch --rollback --profile-name comin --no-reexec`.
comin keeps generations in its own system profile, so rollback uses
`--profile-name comin`; `--no-reexec` avoids rebuilding `nixos-rebuild` from
`/etc/nixos`. An unchanged rebuild does not rerun tests. See
[Status](docs/architecture.md#status).

## Secrets

Secrets are SOPS-encrypted files under `secrets/`, one file per service or
machine, plus `secrets/common.yaml` for values every host may decrypt (the
shared `smores`/`root` password hash). Access rules live in `.sops.yaml`;
never commit plaintext secrets or local decryption keys. Each host decrypts
its host secrets and the common file at activation time and passes guest
secrets as systemd credentials. Each host (`smortress`, `smoresnet`,
`smorespro`) has its own machine age identity; host files are encrypted to
that host's machine recipient plus the shared admin and YubiKey recipients,
and the common file is encrypted to all three machine recipients plus admin
and YubiKey. Secrets never go in the Nix store: treat the repository and the
Nix store as public, because the cache can serve any path built from this
repo.

Standard SSH over the tailnet allows `smores` and `root` on all hosts, with
`smores` as the default login; Warpgate SSH remains root-only.

## Documentation

- [Architecture](docs/architecture.md) — repo pattern, microVMs, updates,
  secrets, cache, and current phase status.
- [Server install and restore](docs/server-install-restore.md) — all-btrfs
  layout, temporary copy, install, restore map and verification.
- [Edge install and carry-over](docs/edge-install.md) — BIOS VPS layout, VM
  rehearsal, carry-over restore and cutover verification.
- [Laptop install and restore](docs/laptop-install-restore.md) — disko layout,
  carry-over backup, FIDO2 enrollment, Home Manager and app data migration.
- [Contributor and agent rules](AGENTS.md) — scope, workflow and gate.
