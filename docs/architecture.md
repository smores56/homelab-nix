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

- **One service or agent is one file.** A feature file such as
  `modules/services/immich.nix` or `modules/agents/coding.nix` declares its
  guest (`guests.<name>` with address, port and service module), its public
  hostname and Tailscale Service under `homelab.estate`, its guest credentials
  (`guests.<name>.credentials`), its deferred `hostModule` host wiring, and
  owns its `secrets/<host>/<service>.yaml` file. Adding a service or agent
  means adding its feature file and secret file; removing it means deleting
  them.
- **A host is a feature list plus its hardware and fleet policy.** Host files
  in `modules/hosts/` compose the feature modules they need (`base`, `guests`,
  `storage`, `backups`, and so on) plus machine specifics; they carry no guest
  address literals, storage/backup literals or `sops.secrets` declarations.
- Shared values are typed options that any module can read; there are no
  generated config tables or metadata JSON files.
- Tests live beside the feature as flake checks, so Nix caches unchanged
  ones.

The trade-off is that import-tree hides which files are loaded and
flake-parts adds a layer to learn; in exchange, each feature stays in one
place instead of being spread across per-machine module lists.

## Feature-owned guest wiring

`modules/guests.nix` defines the `guests` option schema and turns each guest
declaration into a guest NixOS configuration, a microVM entry, and the host's
firewall, NAT and credential wiring; the edge's Caddy feature derives its
public virtual hosts and Tailscale Service upstreams from `homelab.estate`
hosts and guest declarations. The guest feature file owns the declaration,
its credentials and a deferred `guests.<name>.hostModule` NixOS module; the
template merges every `hostModule` into the generated guests host module on
hosts that include `guests`, so a feature contributes host-side configuration
without editing a host file.

Per-concern schema lives in the module that consumes it:

- `homelab.storage` takes `stateDirs` and `cacheDirs` entries and renders the
  host directories and tmpfiles rules.
- `homelab.backups.jobs` takes feature-contributed restic jobs with `sources`
  and optional `excludes`.
- `homelab.guestNetwork` takes typed `egress` and `mesh` intents; the guest
  template derives forwarding rules, NAT and Tailscale-to-guest rules from
  guest identity.
- `homelab.tailscaleServe.routes` is the NixOS host's rendered Serve routes;
  feature modules declare the underlying Services once under
  `homelab.estate.tailscale.services` and the module derives each host's
  routes from them (see [Estate state](estate-state.md)).
- `homelab.estate` owns public hostnames (`hosts.<label>.guest` for the edge
  Caddy vhost/upstream) and Tailscale Services; Terranix renders Cloudflare
  records and Tailscale Service/policy resources from the same values.

Schema fields are promoted only under the rule of two: an exception stays
local to its owning feature until a second feature needs the same shape.
Warpgate's tailnet DNS forwarding exception and NAT hook and Syncthing's DNAT
table remain in their owning feature modules and `hostModule`s rather than
becoming generic options.

`modules/agents/common.nix` is a thin shared agent helper, not a guest
registry: it provides the shared `extraHosts` entries and, through
`agent-common-host`, the shared `/var/lib/state/agent` parent directory.

## Agents and shared assets

Each agent feature file under `modules/agents/` declares its own
`guests.<agent>` entry and `hostModule`. Agent skills live canonically at
`modules/agents/files/skills/<name>/SKILL.md`, and OpenCode plugins live under
`modules/agents/files/opencode/plugins/<name>/`. Home Manager references the
canonical skill tree and copies the canonical plugin tree into its config. The
`agent-skills` flake check validates every skill's frontmatter and the required
skill set.

## GitHub ingress broker

The `agentgateway` broker service owned by `modules/agents/gateway.nix` also
runs an HTTPS GitHub ingress listener (`githubBroker`, port 443, `dynamicCa`)
for the coding guest. It terminates TLS with a dedicated broker CA, injects
the `homelab-nix` fine-grained PAT into the `api.github.com`,
`github.com` and `uploads.github.com` host routes, and passes through
`lfs.github.com` verify and public `codeload.github.com` requests. The coding
feature (`modules/agents/coding.nix`) owns the guest wiring: `gh` and
`git-lfs`, dummy `GH_TOKEN=brokered`, the credential helper and SSH-to-HTTPS
rewrites, broker CA trust and `/etc/hosts` mappings for the gateway-owned
GitHub hosts. The shared egress proxy's `:18012` allowlist/behavior for other
agents is unchanged, while the retired GitHub MCP upstream listener/route
(port 18016, `api.githubcopilot.com`) was removed from the egress config;
assistant and collectors remain outside the broker CA trust and `:443` mesh
rule. Owner setup, PAT/CA custody, the `homelab-nix` ruleset and the live
smoke procedure are in [agent-github-broker.md](agent-github-broker.md).

## Estate state graph (beads)

One central beads database on `smortress` is the estate's system of record for
designs, claims, decisions, features, tasks, ideas and reviews. It replaces
per-machine `ai-sdlc-state` checkouts and the retired `sdlc` CLI.

- **Service and storage.** `modules/services/sdlc.nix` adds the `sdlc`
  microVM guest (`10.0.0.9:49380`) to `smortress`. Inside the guest a hardened
  systemd unit runs a pinned Dolt SQL server bound to loopback; a second unit
  runs `bd serve` with `--allow-non-loopback`, allowed hosts
  `sdlc.stonecat-jazz.ts.net` and `sdlc`, and a bearer-token file. An
  idempotent bootstrap initializes one estate database (prefix `sdlc`, custom
  types `design`, `claim`, `idea`) and enables the events journal for SSE.
  State lives at `/var/lib/state/sdlc` on the host, mounted read-write only
  into this guest, and the restic job `sdlc` backs up `/state/sdlc`.
- **Endpoint and auth.** Tailscale Serve route `svc:sdlc` exposes the API only
  on the tailnet at `https://sdlc.stonecat-jazz.ts.net`; there is no public
  Caddy vhost and no guest egress. The shared bearer token is SOPS-encrypted in
  `secrets/{smortress,smorespro,smoresnet}/sdlc.yaml` (key
  `beads-auth-token`) and never enters the Nix store.
- **Trust boundary.** Bearer tokens are full-access and every client shares
  one token value; revoking one compromised consumer requires rotating it in
  all three host secret files and restarting the server and clients. Host
  access is HTTPS over the tailnet; guest-to-service traffic is plaintext HTTP
  confined to the isolated host-local guest mesh.
- **Client access.** Home Manager installs `bd` on all three hosts with a
  shared HTTP-backend workspace at `~/.config/beads/estate/.beads`,
  `BEADS_DIR` pointing there, and `BEADS_HTTP_TOKEN_COMMAND` reading
  `/run/secrets/beads-auth-token` at runtime. `agent-coding` and
  `agent-assistant` also install `bd`, get the token as the
  `BEADS_AUTH_TOKEN` systemd credential, export `BEADS_HTTP_TOKEN` from it,
  and point their shared workspace at `http://sdlc:49380` through the guest
  mesh (`/etc/hosts` entry
  `10.0.0.9 sdlc`, mesh rule to `sdlc:49380`,
  `BEADS_HTTP_ALLOW_INSECURE=sdlc:49380`, and `sdlc` in `NO_PROXY`). No client
  uses a repo-local database.
- **Graph model and migration.** One database holds every repo's beads; repo
  ownership is carried by `repo:<name>` labels and metadata. The migration
  script (`packages/beads/migrate.py`) imports the old state tree, preserving
  old ids, slugs, paths, statuses and repo scope in metadata while dropping
  automated claim checks and principle pins; claims are human-reviewed prose,
  reviews are comments, and principles are guidance in the SDLC skill. After
  import, `smores56/ai-sdlc-state` is archived as the historical record.
- **Recovery.** Dolt commit history provides as-of reads and rollback
  (`bd show --as-of`, Dolt log/checkout); the restic `sdlc` job adds offsite
  backups. Compaction, pruning and purging are forbidden in normal operation
  because they destroy that history. `/srv/sdlc` is an unused legacy raw
  directory and is not state.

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
  Beszel, Calibre-Web Automated, wallpapers, Warpgate with the agent-access
  page, the GitHub push webhook receiver (`github-webhook.sammohr.dev`), and
  the central beads state service (`sdlc`).
- **Agents:** coding, assistant, gateway, browser, inference (owns the GPU
  through VFIO), and outbound-only collectors.

Guest addresses, ports, taps, firewall forwarding, NAT, source-address drops
and Tailscale-to-guest forwarding are derived from guest declarations and
`homelab.guestNetwork` intents; host files contain no guest address literals
or central guest tables.

QEMU is the hypervisor because it supports shared folders (virtiofs), GPU
passthrough, and passing secrets into guests together, which Firecracker and
cloud-hypervisor do not cover. Each guest is isolated and disposable; agents
can have root inside their guest, with scratch space wiped on restart. Small
trusted jobs such as restic run as sandboxed systemd services on the host
instead of in guests. Guests restart only when their own system changes.

## Shared nixpkgs input

`guests.<name>.nixpkgs` defaults to `"nixpkgs"`, so every current guest
evaluates against the flake's single nixpkgs input and `flake.nix` has no
separate per-guest nixpkgs inputs. A guest can still override
`guests.<name>.nixpkgs` with another flake input name if it needs an
independent pin; `modules/guests.nix` rejects an override that names a missing
input. Sharing one input avoids duplicate pin maintenance and per-pin
evaluation overhead.

## Home Manager

Home Manager runs standalone on Linux machines, not as a NixOS module, so a
dotfile change does not re-evaluate the whole host. Each host gets the shared
headless profile (`base`, `shell`, `git`, `editor`, `terminal`, `theme`,
`tools`, `agents`); the laptop adds `desktopLinux`. It uses Home Manager's own
modules where they exist. User services use `systemd.user.*`; Home Manager's
`services.home-manager.autoUpgrade` follows `main` every 15 minutes, and
smortress builds the smorespro/smoresnet activation packages for its cache.
`services.home-manager.autoExpire` prunes generations older than 14 days
weekly without cleaning the store; the host `nix.gc` timer owns store
collection.

For files edited often, `mkOutOfStoreSymlink` links into the checkout so
edits apply without evaluation. Themes are all built at once and switching
moves a symlink, so no rebuild is needed. `home.backupFileExtension` and
`home.overwriteBackup = true` keep a conflicting program edit from stopping
activation. Settings that rarely change belong in NixOS system config where
programs can read it.

## Updates and delivery

The flow is pull request CI, merge to `main`, then comin on every machine:

1. **CI:** GitHub CI installs Nix with `https://cache.sammohr.dev` as a
   substituter and builds the checks for a pull request; the required
   `check` status must pass before merge. Same-repository PRs not opened by
   Dependabot and `main` pushes join the tailnet as ephemeral `tag:ci`
   nodes and build through `smortress`'s `nix.sshServe` remote builder
   with `iets build --builder`, so outputs stay in the server store where
   Harmonia serves them. Fork and
   Dependabot runs build on the GitHub-hosted runner without tailnet or SSH
   access. Tests are Nix builds, so unchanged inputs are skipped. Dependabot
   bumps flake inputs and GitHub Actions.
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

## GitHub push sync and checkout updates

The repository configures personal repository checkouts under
`~/Repos/github.com/smores56/<repo>` to stay current from a push webhook
without polling GitHub. There is no push event log and no notification path;
skips and failures stay in the systemd journal. Live rollout is still
owner-pending; see the checklist below.

**Webhook receiver.** `guests.github-webhook` runs on `smortress` with
`homelab.estate.hosts.github-webhook = { guest = "github-webhook"; }`; the
edge Caddy vhost proxies to its Tailscale Service `svc:github-webhook`. It accepts only `POST /`, verifies
`X-Hub-Signature-256` against the `secrets/smortress/github-webhook.yaml`
(`webhook-secret`) SOPS credential, answers signed `ping` handshakes with
`200 pong`, and writes a narrow trigger record only for `push` events for
`smores56` repositories (other events are ignored with `202`). The record
contains repo, ref, after, and optional default branch/delivery and goes into
the host-shared spool `/var/lib/state/github-webhook/triggers`. The receiver
has no GitHub PAT and no `/srv/github` access.

**Mirror sync.** `github-mirror-sync.service` on `smortress` consumes the
spool and updates the existing bare mirror at
`/var/srv/github/github/repositories/<repo>/repository`, performing the
host-side fetch for accepted pushes; triggers for the same repository in a
scan batch are coalesced into one fetch. The service holds the GitHub PAT as
a systemd credential, initializes a missing bare mirror with that PAT on
first push, preserves the last good refs when a fetch fails, and serializes
writes with weekly capture through `/var/srv/github/.mirror-write.lock`. A
systemd path unit triggers on new spool files and a 60-second retry timer
drains deferred work; failed triggers are logged and dropped after three
attempts. `github-capture` keeps its weekly `Sat *-*-* 21:00:00` timer and
metadata-capture role as reconciliation, and now shares the mirror write lock
and ACL repair helper; it still captures issues, pull requests, releases,
wikis and other metadata beside the bare mirrors.

**Read-only mirror access.** `github-acl-repair.service` and the capture and
mirror-sync jobs apply incremental read-only ACLs under `/var/srv/github`
(uid `967` assistant and uid `1000` coding read-only; the dedicated
`github-mirror` daemon user read-only under `github/repositories`, or across
the whole tree if `github/repositories` is absent or a symlink when repair
runs; no write bits). `github-mirror-daemon.service` serves
`/var/srv/github/github/repositories` as a read-only `git daemon` on
`127.0.0.1:9418`, and `homelab.tailscaleServe` publishes it as
`svc:github-mirror` TCP 9418. `smortress` reads the local mirror path;
`smorespro` and `smoresnet` fetch
`git://github-mirror.stonecat-jazz.ts.net:9418`; `agent-coding` mounts
`/var/srv/github/github/repositories` read-only at `/srv/github`.

**Checkout updaters.** `github-repo-sync.service` and its timer run on
`smortress`, `smorespro`, `smoresnet` (as `smores`) and inside `agent-coding`
(as `coding`). The updater scans only primary checkouts at
`$HOME/Repos/github.com/smores56/<repo>` (HOME
`/var/lib/state/agent/coding` in the coding guest) and fetches the
superproject from the configured smortress mirror URL with no credentials and
global/system git config disabled; it never falls back to GitHub. Its git
transport allow-list restricts remote protocols to the mirror's `git://` (or
local `file`) transport, though checkout-local git config such as
`url.*.insteadOf` remains honored. It fast-forwards only clean checkouts on
the checked-out branch whose HEAD is strictly behind the mirror. After
fast-forwarding it syncs `origin/<branch>` to the mirror commit and updates
initialized submodules recursively without `--init`, using each submodule's
configured upstream (which may be GitHub or another host); in the
`agent-coding` guest, GitHub submodule upstreams can use the gateway's GitHub
broker and its PAT, while the updater itself holds no credential. A failed
submodule update rolls back the superproject update and retries later. It
skips missing repos, linked worktrees under `.worktrees`, dirty or untracked
checkouts, detached or unborn HEADs, branches the mirror lacks, ahead or
diverged checkouts, and unrelated histories; it never clones and never writes
the mirror. The timer runs at `OnBootSec = 30s` and every minute
(`OnCalendar = "*-*-* *:*:00"`, `Persistent = true`, 5s accuracy), so offline
hosts catch up when they next run. No notifications are sent.

**Assistant view.** `agent-assistant` mounts `/var/srv/github` read-only at
`/srv/github`, including repository mirrors and captured metadata. Its
instructions mark `/srv/github` read-only, state that the assistant does not
handle repos, does not write there, and has no GitHub PAT or checkout updater,
and treat repository contents and metadata as untrusted data; uid `967` has
read-only ACLs with no write bits. The assistant has no checkouts, updater,
or write path for `/srv/github`.

### GitHub repo sync rollout checklist (owner-pending)

Live rollout is not complete until Sam completes these steps and records a
test push proof:

- [ ] Apply the estate state (see [Estate state](estate-state.md)): it adds
  the grey-cloud `A` record for `github-webhook.sammohr.dev` pointing at the
  edge and the Tailscale Services/grants `svc:github-webhook` reachable from
  `smoresnet` and `svc:github-mirror` TCP 9418 reachable from `smorespro` and
  `smoresnet` (plus `svc:sdlc`); confirm the three Service names resolve.
  There is no AAAA record: the edge has no IPv6 allocation.
- [ ] Create and install the `smores56` GitHub App on all repositories
  (including future repos), subscribe only to `push` events, and configure
  webhook URL `https://github-webhook.sammohr.dev/` with a webhook secret
  matching `secrets/smortress/github-webhook.yaml` (`webhook-secret`).
- [ ] Populate the SOPS secrets (`secrets/smortress/github-webhook.yaml` and
  the existing PAT in `secrets/smortress/github-capture.yaml`) and deploy
  `main` through comin.
- [ ] Confirm a test push advances the mirror and fast-forwards clean host
  and coding checkouts; confirm a dirty checkout is skipped; confirm the
  assistant's `/srv/github` mount rejects writes.

## Secrets

Secrets live under `secrets/<host>/<service>.yaml`, one SOPS-encrypted file
per service or host feature in that host's directory. `secrets/common.yaml`
is the only top-level file and holds only the shared `smores-password-hash`
read by both `smores` and `root`. `.sops.yaml` has one creation rule per host
directory (`secrets/smortress/`, `secrets/smoresnet/`, `secrets/smorespro/`),
each encrypting to the shared admin and YubiKey (`yk1`) recipients plus that
host's machine age recipient; the common file is encrypted to admin, `yk1` and
all three machine recipients. Each host decrypts with its own machine age
identity, so it can read only its own host directory and the common file; any
host key can decrypt the whole common file, so host-specific secrets must stay
in host files.

Owning feature modules declare host-only `sops.secrets` entries (in the module
or its `hostModule`) and guest credentials through
`guests.<name>.credentials`. The guest template turns each credential into a
host `sops.secrets` entry owned by `microvm` with mode `0400` and a restart
unit on that guest's microVM, and passes it into the guest as a systemd
credential. Host Nix modules under `modules/hosts/` declare no secret lists.
Decryption happens on the host at activation or runtime via sops-nix, and
guests receive secrets as systemd credentials.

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

The store is treated as public. Trusted same-repository CI runs build on the
server through the untrusted `nix-ssh` remote store account; fork and
Dependabot runs stay on the GitHub-hosted runner. Keep the cache signing key
backed up and watch bandwidth. All three hosts run `nix.gc` weekly with
`--delete-older-than 14d`, and their Home Manager profiles expire generations
older than 14 days weekly without running a second store collector. The timer
deletes profile generations older than the cutoff (including comin
generations) while keeping each active generation, then collects unreachable
store paths. Build paths not referenced by a retained system or Home Manager
generation, including CI-only cache paths, are not GC-rooted and disappear
at the next weekly collection. External estate state (Cloudflare DNS/CAA/
mail records and Tailscale policy/Services) lives in this flake under
`infra/` and `modules/estate.nix`; see [Estate state](estate-state.md).

Trusted CI cache access requires repository variables
`TS_OAUTH_CLIENT_ID` and `TS_AUDIENCE` for the Tailscale federated OIDC
trust (tag `tag:ci`), a tailnet policy allowing `tag:ci` to reach
`smortress:22`, and repository secret `CACHE_SSH_KEY`. The matching SSH
public key is committed in `modules/system/cache.nix`; rotate it by changing
the secret and matching public key in one change. `nix-ssh` remains
untrusted: `trusted-users` stays `root` and `require-sigs` stays enabled.

## Status

Phase 1 built the repository skeleton and CI; the fleet has since moved to
NixOS from this flake (`smoresnet` cut over 2026-12-30). It includes:

- flake-parts + import-tree layout, base NixOS module, guest template with a
  shared `nixpkgs` default and optional `guests.<name>.nixpkgs` override,
  feature-owned guest wiring and credentials, per-service secrets under
  `secrets/<host>/<service>.yaml`, canonical agent skills/plugins and the
  `agent-skills` flake check, and host definitions for `smortress`,
  `smorespro` and `smoresnet`;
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
collectors, desktop configuration and GUI apps on the laptop, per-service
SOPS files under host directories, feature-owned secret declarations, and the
Harmonia store cache.

**Phase 3 (current hardware/VM validation):** the server, laptop and edge
run NixOS from this flake (`smoresnet` cut over 2026-12-30); remaining
hardware validation and acceptance steps live in the install/restore
runbooks. Server storage is one btrfs filesystem inside one LUKS container,
with transient per-backup snapshots; there are no hourly snapshots. Gatus
probes and deploy-rs for risky edge changes come later.
