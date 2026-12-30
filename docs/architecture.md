# Architecture

`homelab-nix` describes one Linux homelab in a single Nix flake. NixOS runs
the server, laptop and edge; standalone Home Manager manages the `smores`
home on the server, laptop and edge; services and agents run in microVMs;
comin applies updates from `main`; SOPS and sops-nix handle secrets. This document
records the decided design. Phases 1 and 2 are implemented, and `smortress`,
`smorespro` and `smoresnet` run NixOS from this flake; the edge cutover
completed 2026-12-30.

## Scope

Linux only: `smortress` (server), `smorespro` (laptop), `smoresnet` (edge),
plus the throwaway `comin-test` VM for Phase 1. There is no macOS/darwin
support, no Mac host, and no work profile or work tooling. The personal
agent stack and agent-access page are in scope.

## Dendritic, feature-organized modules

The flake uses [flake-parts](https://flake.parts) and
[import-tree](https://github.com/denful/import-tree). `flake.nix` declares
inputs and hands `./modules` to import-tree, which loads every `.nix` file
under `modules/` automatically; no central file lists the modules. Following
the [dendritic pattern](https://github.com/mightyiam/dendritic), each file
describes one feature everywhere it applies and contributes to
`flake.modules.<class>.<name>` instead of being wired into a machine file.

- **One service is one file.** A file
  such as `modules/services/immich.nix` declares its `guests.immich` options
  (address, port, optional domain, service module) and its storage directories
  together. `modules/guests.nix` turns each guest declaration into a
  guest NixOS configuration, the server's firewall rule and VM entry, and
  the edge's Caddy virtual host. Adding a service means adding its file and
  its nixpkgs pin; removing it means deleting them.
- **A host is a list of features plus its hardware.** Host files in
  `modules/hosts/` compose the feature modules they need (`base`, `guests`,
  `storage`, `backups`, and so on) plus machine specifics.
- Shared values are typed options that any module can read; there are no
  generated config tables or metadata JSON files.
- Tests live beside the feature as flake checks, so Nix caches unchanged
  ones.

The trade-off is that import-tree hides which files are loaded and
flake-parts adds a layer to learn; in exchange, each feature stays in one
place instead of being spread across per-machine module lists.

## Hosts and guests

| Machine | Role | Notes |
| --- | --- | --- |
| `smortress` | Server | Storage, backups, build cache, microVM host for services and agents |
| `smorespro` | Laptop | NixOS plus standalone Home Manager; desktop and GUI apps |
| `smoresnet` | Edge | Public reverse proxy (Caddy) and cache front; standalone Home Manager; BIOS VPS |
| `comin-test` | Throwaway VM | Local QEMU/KVM guest on `smorespro` for Phase 1 update tests |

Standard SSH over the tailnet allows `smores` and `root` on all three hosts,
key-only, with `smores` as the default login; root shares the smores password
hash for local console login. Warpgate SSH remains root-only on all hosts.

Services run one per microVM via [microvm.nix](https://github.com/microvm-nix/microvm.nix)
on QEMU, not in containers. Guest groups:

- **Services:** Immich (server, ML, Postgres, Valkey), Navidrome, Syncthing,
  Beszel, Calibre-Web Automated, wallpapers, and Warpgate with the
  agent-access page.
- **Agents:** coding, assistant, gateway, inference (owns the GPU through
  VFIO), and outbound-only collectors.

QEMU is the hypervisor because it supports shared folders (virtiofs), GPU
passthrough, and passing secrets into guests together, which Firecracker and
cloud-hypervisor do not cover. Each guest is isolated and disposable; agents
can have root inside their guest, with scratch space wiped on restart. Small
trusted jobs such as restic run as sandboxed systemd services on the host
instead of in guests. Guests restart only when their own system changes.

## Per-guest nixpkgs pins

Every guest has its own nixpkgs input (for example `nixpkgs-immich` and
`nixpkgs-navidrome`). Most repositories share one nixpkgs pin; keeping them
separate is deliberate so one guest can update without moving the others,
and Dependabot opens one bump pull request per pin. The cost is evaluation
time when pins differ: each distinct pin adds roughly 0.7s with `iets` to a
whole-host evaluation, which is acceptable in background deploys, while
working on one guest stays fast.

## Home Manager

Home Manager runs standalone on Linux machines, not as a NixOS module, so a
dotfile change does not re-evaluate the whole host. Each host gets the shared
headless profile (`base`, `shell`, `git`, `editor`, `terminal`, `theme`,
`tools`, `agents`); the laptop adds `desktopLinux`. It uses Home Manager's own
modules where they exist. User services use `systemd.user.*`; Home Manager's
`services.home-manager.autoUpgrade` follows `main` every 15 minutes, and
smortress builds the smorespro/smoresnet activation packages for its cache.

For files edited often, `mkOutOfStoreSymlink` links into the checkout so
edits apply without evaluation. Themes are all built at once and switching
moves a symlink, so no rebuild is needed. `home.backupFileExtension` and
`home.overwriteBackup = true` keep a conflicting program edit from stopping
activation. Settings that rarely change belong in NixOS system config where
programs can read it.

## Updates and delivery

The flow is pull request CI, merge to `main`, then comin on every machine:

1. **CI:** GitHub CI builds the checks for a pull request; the required
   `check` status must pass before merge. Tests are Nix builds, so unchanged
   inputs are skipped. Dependabot bumps flake inputs and GitHub Actions.
2. **Merge to `main`:** no `deploy` branch, builder timer or custom update
   service.
3. **comin:** each NixOS host runs comin following `main`, builds locally
   and switches. Guests restart only if their own system changed.
4. **Cache fill:** the server lists the other machines' NixOS toplevels and
   the smorespro/smoresnet Home Manager activation packages in
   `system.extraDependencies`, so it builds them too and its cache can serve
   them. A machine that updates first simply builds what is missing.

comin uses `repositoryType = "nix"` with the top-level `default.nix`, not
its flake mode, because the flake mode falls back to stock Nix. `default.nix`
maps each host in `nixosConfigurations` to `{ config; toplevel; }` so comin
can evaluate through `iets`. It uses
`builtins.getFlake "git+file://${toString ./.}"`, keeping untracked files out
of the public store. On NixOS, `iets` is enabled through its NixOS module
with `iets.classic.enable = true`; alert on the log line
`iets: falling back to` so an unintended stock-Nix fallback is visible.

comin has no automatic rollback. A failed deployment pages through comin's
`postDeploymentCommand` (which also exports metrics); Gatus probes for
individual services are still planned. Manual recovery uses
`nixos-rebuild --rollback` or an older boot menu entry. Risky changes can go
through comin's testing branch, which a reboot undoes; for later risky edge
network changes, deploy-rs reverts automatically if it loses contact.

## Secrets

Secrets are SOPS-encrypted files under `secrets/`, using the layout from
sops-nix's own documentation, with one encrypted file per service or
machine plus `secrets/common.yaml` for values every host needs. `.sops.yaml`
defines who can read which paths; each host uses its own machine age
identity, so a host decrypts only its own secrets, the cache files it serves,
and the common file. The common file is deliberately limited to the shared
`smores-password-hash`, which both `smores` and `root` read; any host machine
key can decrypt the whole common file, so host-specific secrets must stay in
host files. Decryption happens on the host via sops-nix, and guests receive
secrets as systemd credentials.

No secret may ever be committed in plaintext, printed, or placed in the Nix
store, because the repository and the store are public and the cache can
serve any path built from them.

## Cache and networking

Tailscale connects the machines privately; service and cache traffic uses
the tailnet rather than public ingress. Harmonia on the server serves the
Nix store as a Tailscale Service, exposed through Caddy on the edge as the
public cache endpoint while each machine uses the tailnet address directly.
Caddy allows only the cache paths (`/nix-cache-info`, `/*.narinfo`,
`/nar/*`).

The store is treated as public. To keep the cache useful and safe: never
build outside pull requests on the server; keep the current and previous
systems from garbage collection; back up the cache signing key; and watch
bandwidth. DNS stays in OpenTofu outside this flake.

## Status

Phase 1 built the repository skeleton and CI; the fleet has since moved to
NixOS from this flake (`smoresnet` cut over 2026-12-30). It includes:

- flake-parts + import-tree layout, base NixOS module, guest template with
  per-guest nixpkgs pins, and host definitions for `smortress`, `smorespro`
  and `smoresnet`;
- `packages.all-checks` (the `nix build .#all-checks` gate), `default.nix`
  for comin, CI with one required `check`, Dependabot, and the SOPS layout;
- `comin-test`, a throwaway local QEMU/KVM VM on `smorespro` built from the
  same configuration comin deploys, with its own store image so host store
  paths cannot leak in unregistered.

The Phase 1 gate is proven on `comin-test`:

- a merge to `main` reaches the VM without manual steps and deploys a new
  generation;
- a broken change is blocked by CI;
- a change that builds but fails to switch sends a page to `/fail`;
- `nixos-rebuild switch --rollback --profile-name comin --no-reexec`
  restores the previous generation (comin stores generations under
  `system-profiles/comin`, and `--no-reexec` avoids needing `/etc/nixos`);
- an unchanged `nix build .#all-checks` runs no builds again.

**Phase 2 (implemented):** the existing behaviors are rebuilt as NixOS,
Home Manager, microVM service and agent features, including host storage
and backups, the edge proxy and recovery reader, the access stack, the
collectors, desktop configuration and GUI apps on the laptop, per-host SOPS
files, host secret declarations, and the Harmonia store cache.

**Phase 3 (current hardware/VM validation):** the server, laptop and edge
run NixOS from this flake (`smoresnet` cut over 2026-12-30); remaining
hardware validation and acceptance steps live in the install/restore
runbooks. Server storage is one btrfs filesystem inside one LUKS container,
with transient per-backup snapshots; there are no hourly snapshots. Gatus
probes and deploy-rs for risky edge changes come later.
