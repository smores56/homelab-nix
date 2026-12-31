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
Warpgate, Beszel and the GitHub push webhook receiver
(`github-webhook.sammohr.dev`), plus the personal agent stack (coding,
assistant, gateway, inference, collectors) and the agent-access page. The
configuration wires push webhooks to update the `smortress` mirror and
mirror-only updaters to fast-forward personal checkouts on the hosts and in
the coding guest without polling GitHub; live rollout is owner-pending (see
[GitHub push sync and checkout
updates](docs/architecture.md#github-push-sync-and-checkout-updates)).

## Repository layout

```
flake.nix, flake.lock    inputs; flake-parts + import-tree load modules/
default.nix              comin entry point (see below)
infra/                   Terranix (Nix) modules for Cloudflare + Tailscale state
modules/                 feature-organized flake-parts modules
  estate.nix             homelab.estate.* options, Terranix wiring, checks
  hosts/                 feature lists + hardware and fleet policy
  guests.nix             guest template: guests.<name>, hostModule, network
  checks.nix             the all-checks gate (including agent-skills)
  services/              one feature file per service guest
  agents/                per-agent features + thin common.nix + canonical
                         files/skills and files/opencode/plugins
  access/                Warpgate and agent-access feature
  system/                generic storage, backups, deploy, tailscale-serve, cache
  home/                  standalone Home Manager features
packages/                only software nixpkgs lacks
secrets/<host>/<service>.yaml  SOPS-encrypted per-host feature secrets
secrets/common.yaml      top-level only: shared smores-password-hash
.sops.yaml               one creation rule per host directory
docs/                    architecture notes
.github/                 CI and Dependabot
```

## Feature-owned wiring

Each service or agent feature file owns its guest declaration
(`guests.<name>`), its credentials (`guests.<name>.credentials`), its deferred
`guests.<name>.hostModule` host wiring and its `secrets/<host>/<service>.yaml`.
The guest template merges each `hostModule` and derives host firewall, NAT and
credential wiring; public edge hosts and Tailscale Services come from
`homelab.estate`.
Per-concern typed options live in the consuming modules: `homelab.storage`
(`stateDirs`/`cacheDirs`), `homelab.backups.jobs`, `homelab.guestNetwork`
(`egress`/`mesh` intents), `homelab.tailscaleServe.routes` (derived from the
typed Service definitions) and `homelab.estate` (`hosts` and
`tailscale.services` for public hostnames and Tailscale Services; see
[Estate state](docs/estate-state.md)). New schema fields are added only under
the rule of two; one-off exceptions stay in the owning feature. Hosts are
feature lists plus hardware and policy. See
[Architecture](docs/architecture.md#feature-owned-guest-wiring).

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
available. Guests default to the shared `nixpkgs` input
(`guests.<name>.nixpkgs = "nixpkgs"`) with an optional per-guest
`guests.<name>.nixpkgs` override; the gate is still `nix build .#all-checks`
(or `iets nix build .#all-checks`). The gate and CI details are in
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

Secrets live under `secrets/<host>/<service>.yaml`, one SOPS-encrypted file per
service or host feature in its host directory. `secrets/common.yaml` is the
only top-level file and holds only the shared `smores`/`root` password hash.
`.sops.yaml` has one creation rule per host directory encrypting to the shared
admin and YubiKey (`yk1`) recipients plus that host's machine recipient; the
common file is encrypted to admin, `yk1` and all three machine recipients.
Owning feature modules declare host-only `sops.secrets` and guest credentials
via `guests.<name>.credentials`; each host decrypts at activation/runtime and
passes guest secrets as systemd credentials. Never commit plaintext secrets or
local decryption keys, and never put a secret in the Nix store: treat the
repository and the Nix store as public, because the cache can serve any path
built from this repo.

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
