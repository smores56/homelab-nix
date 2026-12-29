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
- Each guest has its own nixpkgs pin so it updates independently.
- One feature is one file under `modules/`; put its tests in the same file
  as flake checks. `flake.lock`, `flake.nix`, `modules/guests.nix` and the
  base system have one owner at a time.
- Keep the `git+file://` in `default.nix`; without it Nix copies untracked
  files into the public store.

## Secrets

- Secrets are SOPS-encrypted files in `secrets/`, one per service or
  machine, with rules in `.sops.yaml`. Never commit plaintext secrets,
  decrypted renders, or private keys, and never print a secret value.
- Never put a secret in the Nix store or a derivation. The repository is
  public and the store/cache must be treated as public.
- Hosts decrypt their own secrets at activation/runtime and pass them to
  guests as systemd credentials.

## Workflow

- One writer per checkout. Work in a git worktree at `.worktrees/<slug>`
  inside the repo, created from `origin/main` after `git fetch`:
  `git worktree add .worktrees/<slug> -b smores/<slug> origin/main`.
  Never share a worktree, and do not work in the main checkout.
- Branch shape: `smores/<slug>`. Conventional Commits
  (`type(scope): description`), one task per commit, commit before running
  the gate.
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
