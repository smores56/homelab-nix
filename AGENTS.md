# Contributor and agent rules

These rules apply to everyone working in `smores56/homelab-nix`. Read
[docs/architecture.md](docs/architecture.md) first.

## Scope

- Linux only: `smortress` (server), `smorespro` (laptop), `smoresnet`
  (edge), and the throwaway `comin-test` VM. Do not add macOS/darwin
  support, Mac hosts, a work profile, Claude/Claude Code config, Slack
  commands or guard, or colleague names or IDs.
- Keep the personal agent stack and the agent-access page.
- This repository is public. Do not add internal addresses, credentials,
  private tooling, or content from an old private or work setup.

## Design rules

- Use maintained tools and stock NixOS, Home Manager, microvm.nix and
  nixpkgs options. Write custom code only where no maintained option does
  the job, and package it as a normal Nix package.
- No mise. Project tools come from Nix dev shells, `nix fmt`, and Nix
  checks.
- Services run in microVMs (microvm.nix on QEMU), not containers. Small
  trusted jobs run as sandboxed systemd services on the host.
- Home Manager runs standalone on Linux machines, not as a NixOS module.
- Guests default to the shared `nixpkgs` input
  (`guests.<name>.nixpkgs = "nixpkgs"`); override `guests.<name>.nixpkgs` per
  guest only when an independent pin is needed.
- Ownership seam: one feature file owns its guest declaration, credentials,
  deferred `hostModule`, storage, backup job, network intents and Serve
  routes. Per-concern typed options live in their consuming modules
  (`homelab.storage`, `homelab.backups`, `homelab.guestNetwork`,
  `homelab.tailscaleServe.routes`, and `homelab.estate` for public hostnames
  and Tailscale Services consumed by Terranix); add schema fields only under
  the rule of two and keep one-off exceptions local. Hosts are feature lists
  plus hardware and policy: no guest literals or central secret declarations.
- One feature is one file under `modules/`; put its tests in the same file
  as flake checks. `flake.lock`, `flake.nix`, `modules/guests.nix` and the
  base system have one owner at a time.
- Canonical agent assets live in one place: skills under
  `modules/agents/files/skills`, OpenCode plugins under
  `modules/agents/files/opencode/plugins`; `modules/agents/common.nix` is a
  thin shared helper, not a guest registry.
- Keep the `git+file://` in `default.nix`; without it Nix copies untracked
  files into the public store.

## Secrets

- Secrets live in `secrets/<host>/<service>.yaml`, with one `.sops.yaml`
  creation rule per host directory encrypting to admin, the YubiKey recipient
  and that host's machine recipient. `secrets/common.yaml` is top-level only
  for the shared `smores-password-hash` (admin, YubiKey and all three machine
  recipients).
- The owning feature declares host-only `sops.secrets` entries and guest
  credentials via `guests.<name>.credentials`; host files under `modules/hosts/`
  declare no secret lists. Never commit plaintext secrets, decrypted renders,
  or private keys, never decrypt into the repository, and never print a secret
  value.
- Never put a secret in the Nix store or a derivation. The repository is
  public and the store/cache must be treated as public.
- Hosts decrypt their own secrets at activation/runtime and pass them to
  guests as systemd credentials.

## Workflow

- One writer per checkout. Work in a git worktree at `.worktrees/<slug>`
  inside the repo, created after `git fetch` with
  `wt switch --create <slug> --base origin/main`; use `wt list` to list
  worktrees and `wt remove <slug>` after landing. Never share a worktree, and
  do not work in the main checkout.
- Clone repositories with `ghq get <owner/repo>` on managed hosts (`gc` in
  fish); the coding guest has no GitHub credential and uses `ghq get` or
  `git clone` for public repos and agent-tools for private repos. Checkouts
  live at `~/Repos/<host>/<owner>/<repo>`.
- Branch shape: `<slug>`. Conventional Commits
  (`type(scope): description`), one task per commit, commit before running
  the gate. A migrated branch still tracking an older `origin/smores/<name>`
  PR head keeps that upstream and pushes with
  `git push origin HEAD:smores/<name>`; new `<slug>` branches use plain
  `git push` (`push.autoSetupRemote` sets `origin/<slug>`).
- OpenCode starts a fresh shell for each shell-tool call: `wt switch` changes
  directory only within that call, so pass the worktree path as `workdir` or
  chain commands with `&&`.
- Worktrunk's user-level `post-start` hook copies gitignored local files
  (`.env*`, `.direnv/`) into new worktrees only when the repo commits a
  `.worktreeinclude`; this repo carries one. Do not add project
  `.config/wt.toml` hooks.
- Gate: `nix build .#all-checks`. Where a Nix daemon is available the same
  gate is `iets nix build .#all-checks`. Report the command, exit code and
  summary line; never claim green without them. Never use `--no-verify`,
  and never edit a test to make it pass.
- CI is a second gate, never a debugger: reproduce a failure locally first.
- Land changes by squash-merging the branch to `main` once the gate passes;
  if a pull request is open, CI's required check must pass before merging.
  Every commit on `main` is followed by comin on the machines, so never
  leave `main` red.
- Agents must not run `sudo`, partition or format disks, or do hardware
  steps (unlock, YubiKey, GPU passthrough, installs). Those are done by Sam.
