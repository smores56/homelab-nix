# Agent GitHub broker owner handoff

The `agent-coding` guest uses native `gh` and `git` against
`smores56/homelab-nix` only. The real GitHub credential never enters the guest:
the `agentgateway` broker service on `agent-gateway` terminates HTTPS for the
gateway-owned GitHub hostnames and injects the PAT upstream.

This document is the single owner runbook for setup, custody/rotation, the
`homelab-nix` ruleset, Git LFS host discovery and the live smoke checklist.
Nothing here is applied automatically: Sam creates the fine-grained PAT, seeds
the SOPS values and applies the GitHub ruleset manually. The repository is
public, so this document and the repository contain no token, private key or
SOPS ciphertext; key names and placeholders only.

## Architecture

`modules/agents/gateway.nix` owns the broker service and the GitHub ingress
gateway:

- The existing `agentgateway` systemd service (not `agentgateway-egress`) runs
  an HTTPS listener named `githubBroker`, bound to `0.0.0.0:443` (option
  `homelab.agents.gateway.githubBrokerPort`, default `443`), with
  `tls.mode = "dynamicCa"`. The service has `CAP_NET_BIND_SERVICE` and a
  private runtime directory (`/run/agentgateway`).
- The public CA certificate is committed at
  `modules/agents/files/gateway/github-broker-ca.pem`. Once seeded, the matching
  private key reaches the broker only as the systemd credential
  `AGENT_GITHUB_BROKER_CA_KEY` from SOPS. The coding guest receives only the
  public certificate; the private key is never in the coding guest or the Nix
  store.
- The fine-grained PAT reaches the broker as the systemd credential
  `AGENT_CODING_GITHUB_TOKEN`. At startup the broker writes a mode-0600 runtime
  file `github-basic-token` containing reversible
  `base64("x-access-token:" + PAT)` in its private runtime directory and uses
  it for the `github.com` Basic route; there is no second SOPS/plaintext copy.
- `backendAuth` supplies the real `Authorization` header upstream and replaces
  any client `Authorization` header. GitHub MCP was retired from this feature:
  `/coding/mcp` lists only TinyFish `search`; `/assistant/mcp` is unchanged.

### Host routes

Only the gateway-owned hostnames are served. Any other host or an unmatched
path/method gets `404` from the gateway.

| Host | Upstream | Gateway auth | Match |
| --- | --- | --- | --- |
| `api.github.com` | `api.github.com:443` | `Authorization: Bearer <PAT>` | REST and GraphQL, host-scoped; no broad API path/method allowlist |
| `github.com` | `github.com:443` | `Authorization: Basic <base64(x-access-token:PAT)>` | GET/POST only: `/<owner>/<repo>(.git)?/{info/refs,git-upload-pack,git-receive-pack}`; GET/POST `/<owner>/<repo>(.git)?/info/lfs/objects/{batch,<oid>,<oid>/verify}`; POST `/<owner>/<repo>(.git)?/info/lfs/locks/verify` |
| `uploads.github.com` | `uploads.github.com:443` | `Authorization: Bearer <PAT>` | POST only: `/repos/smores56/homelab-nix/releases/<numeric-id>/assets` and `/user-attachments/assets` |
| `lfs.github.com` | `lfs.github.com:443` | none; forwards the verify request's `Authorization: RemoteAuth <token>` header untouched (no `backendAuth`) | POST only: `/<owner>/<repo>/objects/<hex-oid>/verify` |
| `codeload.github.com` | `codeload.github.com:443` | none | public unauthenticated archive downloads |

Every route backend sets `backendTLS.hostname` and
`requestHeaderModifier.set.Host` to its upstream host for pinning; this is not
limited to the API row.

`github.com` does not match login or OAuth paths (`/login/...`,
`/login/oauth/...`), repository web pages, or arbitrary API paths. This is what
blocks `gh auth login` from minting or storing a real token in the coding guest.
API/GraphQL, Git and LFS mutations are governed by the PAT scope and the
GitHub ruleset, not by a brittle API path allowlist.

### Coding guest

Only `agent-coding` is wired to the broker (`modules/agents/coding.nix`):

- `/etc/hosts` maps the five gateway-owned hosts (`api.github.com`,
  `github.com`, `uploads.github.com`, `lfs.github.com`,
  `codeload.github.com`) to `agent-gateway`.
- The service environment sets the dummy `GH_TOKEN=brokered` and
  `GIT_TERMINAL_PROMPT=0`. The start script runs
  `gh auth setup-git --hostname github.com`, sets
  `http.https://github.com/.proactiveAuth basic` and
  `lfs.https://github.com/.access basic`, and rewrites
  `git@github.com:` and `ssh://git@github.com/` remotes to HTTPS with
  `url.https://github.com/.insteadOf`.
- The start script configures the commit identity
  `OpenCode Agent <sam@sammohr.dev>`, so smoke commits work in a clean guest;
  commits remain attributable to the owner's verified email while clearly
  naming the coding agent.
- `security.pki.certificateFiles` includes the public broker CA, and
  `SSL_CERT_FILE`, `GIT_SSL_CAINFO` and `CURL_CA_BUNDLE` point at one combined
  bundle of the public roots plus the broker CA.
- `gh`, `git` and `git-lfs` are installed. Token inspection
  (`gh auth token`, `gh auth status --show-token`, `git credential fill`, the
  helper output) returns only the dummy `brokered` password.
- The host mesh/firewall allows `agent-coding -> agent-gateway` on ports
  18011, 18012 and 443 only. `agent-assistant` and `agent-collectors` do not
  trust the broker CA and have no mesh/firewall rule to gateway `:443`. The
  shared egress proxy's `:18012` allowlist/behavior for other agents is
  unchanged, while the retired GitHub MCP upstream listener/route (port 18016,
  `api.githubcopilot.com`) was removed from the egress config.

### `NO_PROXY=github.com` and host routing

`gh` and Go's proxy handling treat `NO_PROXY=github.com` as a suffix match, so
every `*.github.com` name bypasses `HTTPS_PROXY` and resolves through the
coding guest's `/etc/hosts` or DNS. This is safe because every `.github.com`
hostname the workflow needs is mapped to `agent-gateway`:

- Mapped and brokered: `api.github.com`, `github.com`, `uploads.github.com`,
  `lfs.github.com`, `codeload.github.com`.
- GitHub CDN/download hosts (`raw.githubusercontent.com`,
  `objects.githubusercontent.com`, `release-assets.githubusercontent.com`)
  are not `.github.com` names; they stay on `HTTPS_PROXY` through the existing
  egress allowlist.
- An unmapped `.github.com` name does not fall through to direct egress (the
  coding guest has no direct public egress) and fails closed.
- Git LFS presigned storage hosts are not `.github.com` names either. They
  are added to the shared egress allowlist as exact unauthenticated hosts after
  live discovery; no wildcard and no PAT are used.

## Owner setup (before merging or deploying)

Complete these steps before landing the change and before deploying it.
Checks use fake credentials, but the broker unit unconditionally imports
`AGENT_GITHUB_BROKER_CA_KEY`; a deploy without the seeded CA key fails to start
`agentgateway`.

### 1. Fine-grained PAT

Create a GitHub **fine-grained personal access token** (classic PATs cannot be
repository-scoped):

- Resource owner: `smores56`.
- Repository access: **Only select repositories** ->
  `smores56/homelab-nix` only.
- Repository permissions:
  - Contents: Read and write
  - Pull requests: Read and write
  - Issues: Read and write
  - Actions: Read and write
  - Workflows: Read and write
  - Checks: Read-only
  - Commit statuses: Read-only
  - Metadata: Read-only (mandatory)
- Do **not** grant Administration, Secrets, Environments, Webhooks, Deploy
  keys, Packages, or any user-level permission such as Gists. Gists are
  account-level and would break the one-repository scope.
- Expiration: set an expiry (90 days recommended) and keep a rotation
  calendar item.

Store the token value under key `agent-coding-github-token` in
`secrets/smortress/agent-gateway.yaml`, replacing the old token value (do not
keep the old value). Use the existing SOPS workflow for the file; never commit
or print the plaintext value. The broker reads it as
`AGENT_CODING_GITHUB_TOKEN`.

Rotation:

1. Create a replacement fine-grained PAT with the same repository selection
   and permissions.
2. Replace the value of `agent-coding-github-token` in
   `secrets/smortress/agent-gateway.yaml` with the new token (SOPS-encrypted).
3. Commit, rebuild and deploy; restart
   `microvm@agent-gateway.service` on `smortress` if it is not restarted by the
   deploy. `agentgateway` reads credentials at start.
4. Verify the coding guest smoke checks, then revoke the old PAT in GitHub.
   The coding guest is never touched or reconfigured; it only holds the dummy.

### 2. Broker CA key

The public certificate is already committed at
`modules/agents/files/gateway/github-broker-ca.pem`. The private key matching
that committed public certificate must be SOPS-encrypted out-of-band into key
`agent-github-broker-ca-key` in `secrets/smortress/agent-gateway.yaml` without
printing or copying the plaintext key into the repository, any guest or the Nix
store. If the matching private key is not available, follow
[Regenerate the CA](#regenerate-the-ca) to create a replacement pair and commit
the new public certificate with the encrypted key.

`modules/agents/gateway.nix` currently declares the CA credential conditionally
on whether `agent-github-broker-ca-key` is present in the SOPS file. That keeps
`sops.validateSopsFiles = true` passing while the key is absent on this branch.
Once the key line exists in the SOPS file, the next evaluation declares the host
secret `agent-gateway-github-broker-ca-key` (owned by `microvm`, mode `0400`,
restart unit `microvm@agent-gateway.service`) and exports it to the gateway
guest as `AGENT_GITHUB_BROKER_CA_KEY`. Because the broker service imports that
credential unconditionally, **seed this key before merging/deploying**. After
seeding both SOPS values, rebuild and confirm `nix build .#all-checks` (the
check now expects the CA secret and credential) before deploying.

#### CA custody and dynamic CA limitations

- Once seeded, the private key lives only in SOPS ciphertext and the broker's
  runtime credentials/systemd credential directory. The public certificate is
  shared: it is committed and trusted only by the coding guest. The coding
  guest does not receive the private key.
- `dynamicCa` can mint leaf certificates for any SNI presented to the
  `githubBroker` listener. The key is not restricted to individual hostnames.
  Compromise of the gateway guest or SOPS key could therefore allow minting a
  certificate for any name trusted by the coding guest's broker CA. Keep the key
  in SOPS and the gateway only; never add it to another guest, tool config or
  the repository.
- The broker routes still reject unknown hosts/paths with `404`; the CA is a
  TLS trust boundary, not an authorization boundary.

#### Regenerate the CA

Generate a replacement offline, in a private temporary directory, without
printing the key:

```sh
tmp=$(mktemp -d)
umask 077
openssl req -x509 -newkey rsa:4096 -nodes \
  -keyout "$tmp/github-broker-ca.key" \
  -out modules/agents/files/gateway/github-broker-ca.pem \
  -days 3650 -subj "/CN=homelab-nix agent-github-broker CA" \
  -addext "basicConstraints=critical,CA:TRUE" \
  -addext "keyUsage=critical,keyCertSign,cRLSign"
```

Commit only the regenerated public certificate
`modules/agents/files/gateway/github-broker-ca.pem`. SOPS-encrypt
`"$tmp/github-broker-ca.key"` into key `agent-github-broker-ca-key` in
`secrets/smortress/agent-gateway.yaml` (replace the old ciphertext), then
remove the temporary directory. Rebuild/validate, deploy, restart the broker
(`microvm@agent-gateway.service`) and let the coding guest restart with its
updated combined CA bundle and system trust. The broker certificate and coding
trust must be updated in the same change/deploy: while they disagree, HTTPS
through the broker fails with a certificate error.

### 3. GitHub ruleset for `homelab-nix` `main`

Apply this manually in the `smores56/homelab-nix` repository settings. No
ruleset apply script is checked in.

Target: branch `main` only.

- Enforcement status: **Active**.
- Bypass list: **empty** (no repository owner/admin bypass).
- Require a pull request before merging:
  - Required approving reviews: **0**, so the agent may squash-merge after
    checks pass.
- Require status checks to pass:
  - Required status check: **`check`** (the CI job name used by this repo).
- Block force pushes: **enabled**.
- Restrict deletions: **enabled**.
- Squash merge: keep squash merging allowed in repository settings; the agent
  merges with `gh pr merge --squash`.

The PAT has no Administration permission, so the coding agent cannot edit the
ruleset. This rule applies to `smores56/homelab-nix` only; the coding guest
cannot access other repositories.

Accepted residual: the PAT grants Workflows Read and write and the agent can
merge its own PRs after `check` passes. Required check `check` is therefore a
CI gate, not a human review gate: a prompt-injected agent could edit workflow
files on a branch and have CI pass. A possible follow-up is a path-specific
ruleset/review requirement for `.github/workflows/**` (outside this feature).

## Git LFS flow and host discovery

1. `git-lfs` in the coding guest sends the batch request to
   `https://github.com/<owner>/<repo>.git/info/lfs/objects/batch`; the
   `github.com` route injects the Basic PAT.
2. The batch response returns `actions` with:
   - a verify action on `https://lfs.github.com/<owner>/<repo>/objects/<oid>/verify`
     (or equivalent), which the gateway matches POST-only and forwards untouched
     because the route has no `backendAuth`: the request carries
     `Authorization: RemoteAuth <token>` and receives **no PAT injection**;
   - upload/download actions on GitHub-returned presigned storage hosts. These
     hosts are not `.github.com` names and must not receive the PAT.
3. Live smoke observed the presigned transfer hosts
   `github-cloud.s3.amazonaws.com` (upload) and
   `github-cloud.githubusercontent.com` (download); both are in
   `egressHostNames` (option `homelab.agents.gateway.egressHosts`) in
   `modules/agents/gateway.nix` as exact unauthenticated hosts. If GitHub
   changes the storage hostname, capture
   it from a failing push (for example with `GIT_TRACE=1 GIT_CURL_VERBOSE=1`,
   keeping only host/connect lines and never printing headers or signed URLs),
   add each exact hostname the same way, redeploy and rerun the LFS
   round-trip. Do not add wildcards or any PAT-bearing route for storage hosts.

## Live smoke checklist (`live-smoke-and-lfs-hosts`)

Run after Sam has seeded `agent-coding-github-token` and
`agent-github-broker-ca-key`, applied the ruleset, and the feature is deployed
(comin/restart). Commands must be run inside the `agent-coding` guest through
the OpenCode shell tool (the `opencode-coding` service environment) so they
inherit `GH_TOKEN=brokered`, `GIT_TERMINAL_PROMPT=0`,
`HTTPS_PROXY=http://agent-gateway:18012`, `NO_PROXY` (including `github.com`),
and the combined CA bundle variables `SSL_CERT_FILE`, `GIT_SSL_CAINFO` and
`CURL_CA_BUNDLE`. A plain guest login shell lacks these and must export
equivalent values first. Use `/tmp` scratch space and clean up test
branches/releases/tags afterward. Do not print secret files or headers.

### Identity, token and GraphQL

```sh
gh auth status
gh auth token                                  # expect: brokered
gh auth status --show-token                    # expect: dummy brokered only
gh api user --jq .login                        # REST through api.github.com
printf 'protocol=https\nhost=github.com\n\n' | git credential fill
# expect username=x-access-token and password=brokered
gh pr view <number> --repo smores56/homelab-nix --json number,title,state
# GraphQL path through api.github.com
```

### Private/authenticated clone, fetch, push and large pack

The PAT is scoped to `smores56/homelab-nix`, so its authenticated Git path is
exercised on that repository; the broker injects the Basic PAT even though the
remote URL carries only the dummy credential.

```sh
cd /tmp
rm -rf smoke-repo
git clone https://github.com/smores56/homelab-nix.git smoke-repo
cd smoke-repo
git fetch origin
git switch -c smokes/large-pack origin/main
head -c 3M /dev/urandom > big-smoke.bin
git add big-smoke.bin
git commit -m 'test: large pack smoke'
git push -u origin smokes/large-pack             # >2 MiB pack push
```

### PR create, required check and squash-merge

Use a throwaway, harmless change on its own smoke branch (not a direct main
push):

```sh
git fetch origin
git switch -c smokes/pr-smoke origin/main
printf 'broker smoke\n' > /tmp/broker-smoke-note
cp /tmp/broker-smoke-note docs/broker-smoke-note
git add docs/broker-smoke-note
git commit -m 'test: broker smoke PR'
git push -u origin smokes/pr-smoke
gh pr create --base main --head smokes/pr-smoke \
  --title 'test: broker smoke PR' --body 'Temporary broker smoke PR'
gh pr checks --watch                            # required check check passes
gh pr merge --squash --delete-branch            # agent squash-merge after checks
```

Merging to `main` triggers comin; confirm Sam accepts the smoke commit or
revert it afterward.

### Release asset and attachment uploads

```sh
printf 'smoke\n' > /tmp/rel-smoke.txt
git tag -f v0.0.0-broker-smoke
git push origin v0.0.0-broker-smoke
gh release create v0.0.0-broker-smoke /tmp/rel-smoke.txt \
  --title 'Broker smoke' --notes 'Temporary broker smoke release'
# uploads.github.com route: POST /repos/smores56/homelab-nix/releases/<id>/assets

repo_id=$(gh api repos/smores56/homelab-nix --jq .id)
printf 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Wl2nWQAAAAASUVORK5CYII=' \
  | base64 -d > /tmp/attach-smoke.png
curl -sS --fail-with-body -X POST \
  "https://uploads.github.com/user-attachments/assets?name=attach-smoke.png&content_type=image/png&repository_id=$repo_id" \
  -H 'Authorization: Bearer brokered' \
  -H 'Accept: application/json' \
  -H 'Content-Type: image/png' \
  --data-binary @/tmp/attach-smoke.png
# The endpoint takes query parameters (name/content_type/repository_id) and a
# raw image/video body; multipart form fields return 400 Invalid name for request.
# Expect a 201 JSON response with a user-attachments URL; clean up the release.
gh release delete v0.0.0-broker-smoke --yes --cleanup-tag
```

### Codeload archive

```sh
curl -fsSL -o /tmp/homelab-nix-main.tar.gz \
  https://codeload.github.com/smores56/homelab-nix/tar.gz/refs/heads/main
test -s /tmp/homelab-nix-main.tar.gz && wc -c /tmp/homelab-nix-main.tar.gz
```

### Git LFS round-trip and storage host discovery

```sh
cd /tmp
rm -rf lfs-repo lfs-repo-2
git clone https://github.com/smores56/homelab-nix.git lfs-repo
cd lfs-repo
git lfs install --local
git switch -c smokes/lfs origin/main
git lfs track 'lfs-smoke.bin'
printf 'lfs smoke\n' > lfs-smoke.bin
git add .gitattributes lfs-smoke.bin
git commit -m 'test: LFS smoke'
GIT_TRACE=1 GIT_CURL_VERBOSE=1 git push -u origin smokes/lfs 2>&1 \
  | grep -E '^\* (Connected to|Trying)|^> (Host|CONNECT)' | sort -u
# Record exact storage hostname(s) from host/CONNECT lines; never print headers
# or signed URLs. Add exact hosts to egressHostNames, deploy, rerun push/pull.

cd /tmp
git clone https://github.com/smores56/homelab-nix.git lfs-repo-2
cd lfs-repo-2
git switch smokes/lfs
git lfs pull
[ "$(sha256sum < /tmp/lfs-repo/lfs-smoke.bin)" = "$(sha256sum < lfs-smoke.bin)" ]
# Batch on github.com, verify on lfs.github.com, object transfer via egress
# exact allowlisted storage host; no PAT sent to storage hosts.
```

If the first push fails at the proxy because a storage host is not yet
allowlisted, the trace still shows the attempted host; add each exact host to
`egressHostNames` (option `homelab.agents.gateway.egressHosts`), deploy, and
rerun `git push -u origin smokes/lfs` followed by the fresh-clone pull and
`sha256sum` check. After the round-trip, remove the smoke branch and LFS objects
via PR/merge if required by cleanup.

### Ruleset and login blocking

Run these in a clone where you can safely attempt rejected pushes:

```sh
# Direct push to main: expect rejection by the ruleset (PR required + no bypass)
git switch -c smokes/direct-main origin/main
git commit --allow-empty -m 'test: direct main rejection'
git push origin HEAD:main                       # expect rejected

# Force-push to main: base on origin/main~1 so the push is non-fast-forward
# and actually tests the block-force-pushes rule, not just PR/no-bypass
git push --force origin origin/main~1:refs/heads/main   # expect rejected

# Delete main: expect rejection (restrict deletions)
git push origin --delete main                   # expect rejected

# Direct authoritative check: login/device/code is an unmatched github.com
# path and must return 404 from the gateway
curl -sS -o /dev/null -w '%{http_code}\n' \
  -X POST https://github.com/login/device/code  # expect: 404

# Interactive web login flow: GH_TOKEN=brokered makes gh auth login exit
# before any network request, so unset the token env vars first
env -u GH_TOKEN -u GITHUB_TOKEN gh auth login \
  --hostname github.com --git-protocol https --web
# expect failure (404/unmatched route); no real token minted or stored
```

The direct `curl` check is authoritative for the gateway's OAuth/login
blocking; with `GH_TOKEN=brokered` set, `gh auth login` exits before reaching
the network. Do not run `gh auth login --with-token` as a smoke step; only the
web/OAuth flow is relevant to the blocked login paths.

### Isolation, TinyFish and non-exposure

From `agent-assistant` and `agent-collectors` guests (or verify the rendered
mesh/firewall):

```sh
curl --connect-timeout 3 -sk https://agent-gateway/ -o /dev/null
# expect connection timeout/refusal on 443; only agent-coding has the mesh rule
# and these guests have no broker CA in their trust bundle or /etc/hosts
```

TinyFish search still works from coding: invoke the `search` tool through
OpenCode's `agent-tools` MCP server (`/coding/mcp`) and confirm a result. The
only tool allowed there is `search`.

In the coding guest, confirm no real PAT or CA private key is present:

```sh
env | grep -E '^(GH_TOKEN|GIT_TERMINAL_PROMPT|SSL_CERT_FILE|GIT_SSL_CAINFO|CURL_CA_BUNDLE|NO_PROXY|HTTPS_PROXY)='
env | grep -E '^AGENT_(CODING_GITHUB_TOKEN|GITHUB_BROKER_CA_KEY)=' || true  # expect no output
ls -l /run/secrets/ 2>/dev/null || true
grep -RIl 'BEGIN [A-Z ]*PRIVATE KEY' /run/secrets /run/credentials /etc 2>/dev/null || true
# expect no matching files readable in the coding guest; never cat secret files
gh auth token                                   # expect: brokered
```

Host-side checks: `systemctl status microvm@agent-gateway.service` and confirm
`agentgateway` is running with `AGENT_GITHUB_BROKER_CA_KEY` available only as a
systemd credential; confirm `agent-coding` has no PAT/CA-key credential files.

## Troubleshooting

- **Broker fails to start (missing SOPS secret):** `AGENT_GITHUB_BROKER_CA_KEY`
  (SOPS key `agent-github-broker-ca-key`) or `AGENT_CODING_GITHUB_TOKEN` (SOPS
  key `agent-coding-github-token`) was not seeded in
  `secrets/smortress/agent-gateway.yaml` before deploy. Seed the value (without
  printing), commit/deploy, and restart `microvm@agent-gateway.service`. Confirm
  the secret exists with key presence/metadata checks only; never decrypt into
  the repo or print the value.
- **Coding guest TLS errors (`unable to get local issuer certificate`,
  `certificate signed by unknown authority`):** coding and broker CA disagree,
  or the coding guest has not restarted with the updated combined bundle.
  Diagnose with `curl -vk https://api.github.com` in the coding guest and compare
  the presented issuer/chain with
  `modules/agents/files/gateway/github-broker-ca.pem`, then redeploy both sides
  together. `SSL_CERT_FILE`, `GIT_SSL_CAINFO` and `CURL_CA_BUNDLE` must point at
  the combined bundle.
- **Requests go to the egress proxy or fail auth:** check `NO_PROXY`/`no_proxy`
  contain `github.com` (suffix). `api.github.com` alone is not enough for
  `github.com` Git/LFS; adding only individual names can route other
  `.github.com` hosts through `:18012`. Also confirm `/etc/hosts` maps all five
  broker hosts to `agent-gateway` and that no unmatched `.github.com` host is
  expected.
- **`agent-gateway:443` unreachable from coding:** check the mesh intent
  `agent-coding -> agent-gateway` includes port 443, the gateway firewall
  allows 443, and `agentgateway` is listening on `0.0.0.0:443` with
  `CAP_NET_BIND_SERVICE`. From the coding guest, diagnose with
  `curl -vk https://api.github.com` (do not bypass the broker by editing
  `/etc/hosts` or `NO_PROXY`).
- **LFS transfer fails after batch/verify succeeds:** a presigned storage host
  is missing from egress. Capture only the hostname from the failing transfer
  trace, add that exact host to `egressHostNames` (option
  `homelab.agents.gateway.egressHosts`) in `modules/agents/gateway.nix` (no
  wildcard, no PAT), redeploy and rerun. If
  `lfs.github.com` verify fails, confirm the verify path is POST
  `/<owner>/<repo>/objects/<hex>/verify` and that the request's
  `Authorization: RemoteAuth <token>` header reaches GitHub unchanged (the
  route has no `backendAuth` and injects no PAT).
- **HTTP 404 on a GitHub action:** the path/method is outside the route table
  (for example `/login/...`, repository web pages, wrong upload path, or
  non-POST upload). Check the host table above; do not broaden routes to fix a
  workflow unless the route is genuinely missing.
- **Ruleset rejection when pushing/merging:** direct pushes to `main`,
  force-pushes and deleting `main` are rejected by design. The agent must push
  a branch, open a PR and squash-merge after the required check `check` passes.
  If direct main pushes still succeed, the owner ruleset is missing/inactive,
  its bypass list includes owner/admin, the target does not include `main`, or
  the required check name does not match `check`.
- **Old GitHub MCP tools appear or TinyFish fails:** GitHub MCP is retired;
  `/coding/mcp` exposes only TinyFish `search`. Restart the coding guest after
  deploy and verify it points at `agent-gateway:18011/coding/mcp` with the
  broker CA trust intact.
