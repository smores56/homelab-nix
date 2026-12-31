# Estate state: Cloudflare and Tailscale in this flake

`homelab-nix` owns the estate's external state: the Cloudflare zone records
(public grey-cloud edge A records, CAA, Fastmail mail records) and the
Tailscale tailnet policy, device tag and Services. Terranix renders the
OpenTofu configuration from Nix modules under `infra/`; the OpenTofu state
stays in Cloudflare R2 at `homelab-tofu-state/cloudflare/terraform.tfstate`.

## Layout

- `infra/` — Terranix (Nix) modules that render `config.tf.json`:
  `terraform.nix` (providers and R2 backend), `providers.nix`, and the
  `cloudflare/` and `tailscale/` resource and policy modules. `infra/` is
  outside `modules/` because `import-tree` evaluates everything under
  `modules/` as flake-parts modules.
- `modules/estate.nix` — defines the top-level `homelab.estate.*` options,
  wires the Terranix flake-parts module, exposes guarded `estate-plan` /
  `estate-apply` commands and owns the `estate-config` and `estate-validate`
  checks.
- Feature modules contribute public hostnames and Tailscale Services through
  `homelab.estate`; NixOS consumers read the same values, so the edge Caddy
  hosts, Serve routes and external resources cannot drift apart.

## Typed options

```nix
homelab.estate = {
  hosts.<label> = {
    guest = null;        # guest name whose Caddy vhost/upstream uses this name
  };
  tailscale.services.<label> = {
    host = "smortress";  # NixOS host advertising the Service
    routes = [
      {
        protocol = "https"; # "https" (default) or "tcp"
        port = 443;         # default 443
        target = "http://10.0.0.7:8083";
      }
    ];
    ports = [ "tcp:443" ];  # defaults to the TCP ports of routes
  };
};
```

`hosts.<label>` becomes one grey-cloud A record to the edge IPv4 (`@` is the
apex). `tailscale.services.<label>` becomes one
`tailscale_service.<label>` resource (`root_access` → `svc:root-access`),
one Serve route on the serving host, and the ACL's auto-approver entries.
Fixed zone policy (CAA, Fastmail mail records, ACL groups/tagOwners/grants/
tests) is explicit in `infra/cloudflare/` and `infra/tailscale/acl.nix`; the
checks assert the generated policy covers every declared Service.

Public facts (`domain`, `accountId`, `edgeIpv4`, `tailnet`,
`tailscaleLogin`) are defaults on `homelab.estate`; no secret is an option or
a Nix store path. Credentials are environment-only.

## Providers and state

- Provider sources and versions: `cloudflare/cloudflare ~> 5.30.0` and
  `tailscale/tailscale ~> 0.30.0`, resolved from the pinned nixpkgs
  `opentofu.withPlugins` bundle. There is no committed
  `.terraform.lock.hcl`: the nixpkgs-built plugin binaries are not registry
  archives and do not match registry h1 hashes. Provider determinism comes
  from `flake.lock` pinning nixpkgs and the `required_providers` constraints.
- Resource addresses are preserved from the old HCL tree: `count = 1` keeps
  the old `[0]` instances for Tailscale resources, and `for_each` keys stay
  the same (`edge` host labels, MX `us1`/`us2`, DKIM `fm1`–`fm3`, SRV keys,
  mail resources). Do not rename a resource label or a `for_each` key without
  a `moved` block.
- The state bucket and key are declared in `infra/terraform.nix`; state is
  never in git. The backend reads `AWS_ACCESS_KEY_ID` /
  `AWS_SECRET_ACCESS_KEY` from the environment and sets `region = "auto"`.

## Workflow and credentials

CI uses GitHub environments, never repo/SOPS secrets:

- `estate-plan` (pull request plan, `estate-plan.yml`, called by `ci.yml`'s
  `estate_plan` job so it is part of the required `check`): secrets
  `CLOUDFLARE_PLAN_API_TOKEN`,
  `R2_STATE_READONLY_ACCESS_KEY_ID`,
  `R2_STATE_READONLY_SECRET_ACCESS_KEY`,
  `TAILSCALE_PLAN_OAUTH_CLIENT_ID`,
  `TAILSCALE_PLAN_OAUTH_CLIENT_SECRET`. The Tailscale client is minted with
  only `policy_file:read`, `devices:core:read`,
  `devices:posture_attributes:read`, `services:read`; the workflow probes
  that the Cloudflare token refuses a DNS write and that the Tailscale client
  cannot mint the `policy_file`, `services` or `devices:core` write scopes
  before planning. Fork and Dependabot PRs skip the live plan. Any PR
  touching `infra/`, `modules/`, `flake.nix`, `flake.lock` or `default.nix`
  must be authored and triggered by the repository owner; docs-only PRs skip
  the live plan. Keep repository write access owner-only: same-repo PR
  workflow files and Nix modules run in this job with the plan secrets.
- `estate` (merge to `main`, `estate-apply.yml`): secrets
  `CLOUDFLARE_API_TOKEN`, `R2_STATE_ACCESS_KEY_ID`,
  `R2_STATE_SECRET_ACCESS_KEY`, `TAILSCALE_OAUTH_CLIENT_ID`,
  `TAILSCALE_OAUTH_CLIENT_SECRET`. Restrict this environment's deployment
  branches to `main`; non-owner actors are refused. The job plans with
  `-detailed-exitcode` and applies the saved plan from the same run; a
  `workflow_dispatch` with `plan_only=true` stops after the plan. The
  workflow triggers on pushes to `main` touching `infra/**`, `modules/**`,
  `flake.nix`, `flake.lock` or the workflow itself, and on manual dispatch.

Owner setup: create the two GitHub environments in `smores56/homelab-nix`
with the secret names above; give `estate` a deployment-branch policy of
`main` only, and give `estate-plan` deployment branch policies for the refs
the owner's PR branches use (typically `main` and `refs/pull/*/merge`; GitHub
evaluates both the head branch and merge ref, so add the owner's branch
naming pattern such as `estate-*` or `*` if PR plans are refused). Require
the `check` status check on `main` so `estate-plan` (via `estate_plan` in
`ci.yml`) gates merges. The Tailscale plan client needs the four read scopes
and must fail to mint `policy_file`, `services` and `devices:core` write
tokens; the apply client needs `policy_file`, `services` and device write
scopes. The Cloudflare plan token should carry only Zone:Read, DNS:Read and
Workers R2 Storage:Read; the probe checks DNS write refusal, not every
account permission. No credential belongs in the repository, SOPS or the Nix
store. Until an environment has all of its secrets, its workflow step emits
a notice and skips the live plan/apply; partial secret configuration fails
loudly. Set all five secrets in both environments before relying on a plan or
apply.

Local operator commands use the same environment variables and read the
credentials from the shell rather than a file in the repository:

```sh
export ESTATE_WORKDIR="$PWD/.estate" # optional; defaults to ~/.local/state/homelab/estate
export CLOUDFLARE_API_TOKEN=... AWS_ACCESS_KEY_ID=... AWS_SECRET_ACCESS_KEY=...
export TAILSCALE_OAUTH_CLIENT_ID=... TAILSCALE_OAUTH_CLIENT_SECRET=...
nix run .#estate-plan -- -input=false -out=tfplan
nix run .#estate-apply -- -input=false tfplan
```

For a read-only local plan, use the plan token and plan OAuth client and set
`TF_VAR_tailscale_readonly=true`. Never commit the runtime workdir or state.

## Validation, recovery and rollback

`nix build .#estate-config` prints the generated JSON path; `nix build
.#all-checks` includes the JSON contract check (closed provider/resource/
data shape and no credential-like content), a NixOS consistency check (edge
Caddy vhosts and host Serve routes match `homelab.estate`), and an offline
`tofu validate` with the bundled providers. The plan/apply workflows run the
contract and validation checks with no credentials in the environment before
either workflow exposes a credential to the plan.

The state object lives in R2 bucket `homelab-tofu-state` under
`cloudflare/terraform.tfstate`. `estate-apply` plans and automatically
applies every qualifying push to `main` (the merge is the approval), so a
direct revert on `main` applies without another review. To inspect a change
before it writes, open a revert PR (its pre-merge plan shows the effect) or
run `workflow_dispatch` with `plan_only=true`, and merge only after reading
the plan. Do not edit the state object by hand. A lost local checkout loses
nothing — the state is in R2 and the config is reproducible from git. If an
apply is interrupted, the next plan reports the partial state; use
`tofu state list` in the runtime workdir only to inspect, and prefer another
reviewed apply to manual state surgery. The R2 S3 backend has no state lock
table and the workflow concurrency group serializes only GitHub runs: do not
run a local `estate-apply` while CI may be applying, or use the same
`workflow_dispatch` plan-first flow. The old `smores56/homelab` files remain
as historical reference and must not be applied (`tofu apply` there would use
the old configuration against the same state). The old HCL's
`lan_reservations` output (`smorespi`/`10.0.0.193`) was intentionally not
ported because LAN/Tang facts stay out of this public repository; the first
plan removes that state output only, not a cloud resource, and the router
reservation remains documented in the private server docs.

## History

The old `smores56/homelab` repository previously owned this OpenTofu tree. It
is archived intact as historical context; its Actions variables, secrets and
environments are removed so it cannot run. The Terranix stack is now the only
writer.
