# Edge install and carry-over runbook

Operational procedure for moving `smoresnet` from the old Fedora CoreOS/bootc
edge to NixOS on the RackNerd BIOS VPS. There is no temporary VPS: the live
install wipes the disk directly, so the VM rehearsal, carry-over backup and
remote-access setup are gates before any write to the live disk. The
2026-12-30 cutover used the kexec path below; RackNerd web console access
remains the emergency recovery path. Private live facts, backup manifests and
recovery-kit material stay outside this public repository.

## Target layout

- **Disk:** BIOS VPS disk `/dev/vda`, GPT with a 1 MiB `EF02` BIOS boot
  partition and one ext4 root partition filling the rest of the disk
  (`modules/edge/hardware.nix`). GRUB is BIOS-only (`efiSupport = false`);
  systemd-boot and EFI are disabled. The initrd includes the virtio storage
  modules needed to mount `/dev/disk/by-partlabel/disk-main-root`.
- **Network:** static public address `192.236.188.99/26`, gateway
  `192.236.188.65`, interface `eth0`, no DHCP, no predictable interface names,
  DNS `8.8.8.8` (`modules/edge/network.nix`). DNS records and the public
  address stay unchanged.
- **Firewall:** the firewall exposes TCP `443` (Caddy), UDP `41641`
  (Tailscale) and ICMP ping, with SSH `22/tcp` only on `tailscale0`. Port 80
  is never opened; Caddy uses ACME TLS-ALPN-01 on 443 only. The temporary
  `breakGlassPublicSsh` option used during the 2026-12-30 cutover has been
  removed; public TCP exposure is only 443. A future reinstall that needs
  public SSH before Tailscale is restored must add and later remove its own
  temporary firewall rule.
- **SSH:** standard SSH over the tailnet allows `smores` and `root`, key only
  (`PermitRootLogin = "prohibit-password"`, `PasswordAuthentication = false`),
  with `smores` as the default login and `root` still key-authorized for
  break-glass (`modules/edge/ssh.nix`, `modules/hosts/edge.nix`). Authorized
  keys live in `authorized_keys.d`. Warpgate's `smoresnet` target remains
  root-only. The public NIC does not accept SSH; only `tailscale0` does. The
  old ECDSA, Ed25519 and RSA host key paths are configured so restored old
  keys stay effective.
- **Users and Home Manager:** `smores` is a normal `wheel` user (uid/gid 1000,
  `/var/home/smores`, zsh) with the laptop's `id_smortress` ECDSA login key.
  `root` and `smores` share `smores-password-hash` from
  `secrets/common.yaml` for local console login; SSH remains key-only.
  `smores` has `linger = true` and standalone Home Manager's full shared
  profile (`homeConfigurations.smoresnet`), with the 15-minute autoUpgrade
  timer enabled. Bootstrap it once as `smores` after first boot with the
  clone/pinned-activation commands in "First boot and verification" below.
  Smortress builds and caches the `smorespro` and `smoresnet` Home Manager
  activation packages via `system.extraDependencies`.
- **Caddy:** admin off, reload disabled, P-384 leaves with TLS 1.2/1.3,
  virtual hosts for the apex and edge-owned names, `photos`, `calibre`,
  `wallpapers`, `github-webhook`, `cache`, and the forward-auth `recovery`
  reader (`modules/edge/caddy.nix`).
- **Recovery reader:** loopback `127.0.0.1:9898` gate and `127.0.0.1:3923`
  copyparty over the read-only R2 restic repository; it needs no server access
  and must keep working with `smortress` powered off (`modules/edge/recovery.nix`).

## Before cutting over

1. **Remote access and recovery path:** kexec drops Tailscale, so the live
   cutover needs a temporary key-only public SSH path to the old edge and a
   way back in if it fails. During the 2026-12-30 cutover, a runtime-only
   firewalld rich rule on the old FCOS edge allowed public TCP 22 from
   `smorespro`'s current IPv4 only, using the existing `id_smortress` key and
   key-only sshd; verify
   `ssh -F /dev/null -o BatchMode=yes -o IdentitiesOnly=yes -i ~/.ssh/id_smortress root@192.236.188.99 true`
   works first. The root shell must exit 0 for non-interactive SSH: the old
   FCOS mise hook failed until `/root/.config/shell/env.sh` existed, which
   made `ssh-copy-id` loop. Keep the RackNerd web console as the emergency
   fallback; the kexec path does not need an ISO mount. Remove any temporary
   public firewall rule after cutover.
2. **Carry-over backup and match:** back up the old edge's identity/state over
   the tailnet and verify every item before the wipe. Stage the backup in an
   owner-only directory (`0700`) or the encrypted recovery kit, never in git or
   the Nix store:

   | Old edge source | New host destination | Notes |
   | --- | --- | --- |
   | `/etc/ssh/ssh_host_ed25519_key` + `.pub`, `ssh_host_ecdsa_key` + `.pub`, `ssh_host_rsa_key` + `.pub` | `/etc/ssh/` | Private keys `0600 root:root`, public keys `0644 root:root`. Keeps host fingerprints; Warpgate's known-host entry stays valid. |
   | `/var/lib/caddy/.local/share/caddy/` | `/var/lib/caddy/.local/share/caddy/` | Preserve ACME account and all certificate directories; restore ownership/modes to numeric caddy uid:gid `239:239` (evaluated `users.users.caddy.uid` / `users.groups.caddy.gid`; the installer has no target passwd entry to resolve the name). The parent path `/var/lib/caddy`, `.local` and `.local/share` must also be owned/traversable by uid 239 (for example `chown -R 239:239 /mnt/var/lib/caddy`), otherwise Caddy cannot reach its restored state. |
   | `/var/lib/tailscale/` (especially `tailscaled.state`) | `/var/lib/tailscale/` | Root-owned `0700` directory; keeps node name and `tag:vps`, avoiding a fresh node approval. |
   | `/var/lib/homelab/age/keys.txt` | `/var/lib/homelab/age/keys.txt` | Smoresnet machine age identity; `0400 root:root`, parent `/var/lib/homelab` `0711` and `age` `0700`. It decrypts the edge's own secrets and the shared `secrets/common.yaml`, not the server files. |

   Verify the copy with a sorted manifest of paths/types/modes/owners and
   SHA-256 checksums; do not print key contents. Confirm the edge key
   decrypts `secrets/smoresnet/*.yaml` and `secrets/common.yaml` locally before
   relying on it at first boot. Quiesce Caddy/state writers where possible
   (keep `tailscaled` up for SSH), take the archive immediately before the
   wipe, and re-verify it against the live files so a late state change is
   not lost.

3. **SOPS recipients and main branch:** every `secrets/smoresnet/*.yaml` file
   (`deploy.yaml`, `recovery.yaml`) must include the smoresnet machine age
   recipient in its SOPS metadata, and `secrets/common.yaml` must include all
   three machine recipients plus admin and YubiKey. With an admin/YubiKey, run
   `sops updatekeys` on any file whose recipients changed, commit the
   re-encrypted ciphertext, and land it on `main` **before** installing or
   booting the new edge. comin follows `main`; installing a branch state
   before the branch lands would let comin redeploy the old ciphertext and
   break sops-nix decryption.
4. **DNS and tailnet Services:** all expected public names (apex, `www`,
   `resume`, `keyboards`, `bootstrap`, `mta-sts`, `recovery`, `photos`,
   `calibre`, `wallpapers`, `cache`, `github-webhook`) must resolve to the
   unchanged edge address. The edge proxies `photos`, `calibre`, `wallpapers`,
   `github-webhook`, and `cache` to the corresponding Tailscale Services on
   `smortress` (`*.stonecat-jazz.ts.net`); those Services (including
   `svc:github-webhook` and `svc:github-mirror` TCP 9418) and their tailnet
   grants must exist before live verification. Existing names must not move to
   another address.
5. **Repo gate and VM rehearsal:** run the repo gate
   (`nix build .#all-checks`, or `iets nix build .#all-checks` with a Nix
   daemon) and complete the BIOS VM rehearsal below with the current edge
   configuration. Do not proceed while either is failing.

## BIOS VM rehearsal

Use the local rootless Nix setup on `smorespro`; run one Nix build at a time.
`NP_RUNTIME=proot` is needed for QEMU and nixos-anywhere children. Set
`DISK_SIZE` to the provider disk size recorded in the private facts (the VM
uses a qcow2 file, not the live disk). Host TCP ports `2222`, `1443` and
`8080` are forwarded to the VM; do not run two rehearsals at once.

```sh
rm -rf /tmp/edge-rehearsal
mkdir -p /tmp/edge-rehearsal
cd ~/Repos/github.com/smores56/homelab-nix

export QEMU="$(NIX_BUILD_CORES=2 nix build --no-link --print-out-paths \
  .#nixosConfigurations.smoresnet.pkgs.qemu_kvm \
  --option max-jobs 1 --cores 2)"

export ANYWHERE="$(NIX_BUILD_CORES=2 nix build --no-link --print-out-paths \
  .#nixosConfigurations.smoresnet.pkgs.nixos-anywhere \
  --option max-jobs 1 --cores 2)"

curl -fL --retry 3 \
  -o /tmp/edge-rehearsal/nixos-installer-x86_64-linux.iso \
  https://github.com/nix-community/nixos-images/releases/download/nixos-unstable/nixos-installer-x86_64-linux.iso
sha256sum /tmp/edge-rehearsal/nixos-installer-x86_64-linux.iso \
  | tee /tmp/edge-rehearsal/installer.iso.sha256

ssh-keygen -t ed25519 -N '' \
  -f /tmp/edge-rehearsal/id_ed25519 \
  -C edge-rehearsal

DISK_SIZE=<provider-disk-size>
NP_RUNTIME=proot nix shell --offline "$QEMU" -c \
  qemu-img create -f qcow2 /tmp/edge-rehearsal/edge.qcow2 "$DISK_SIZE"
```

Boot the installer BIOS VM with the production subnet/gateway and restricted
outbound networking (explicit host forwards still work):

```sh
NP_RUNTIME=proot nix shell --offline "$QEMU" -c qemu-system-x86_64 \
  -name edge-rehearsal \
  -machine pc,accel=kvm -cpu host \
  -smp 2 -m 4096 \
  -drive file=/tmp/edge-rehearsal/edge.qcow2,if=virtio,format=qcow2 \
  -drive file=/tmp/edge-rehearsal/nixos-installer-x86_64-linux.iso,format=raw,media=cdrom,readonly=on \
  -boot order=d \
  -netdev user,id=n0,net=192.236.188.64/26,host=192.236.188.65,dhcpstart=192.236.188.99,restrict=on,hostfwd=tcp:127.0.0.1:2222-192.236.188.99:22,hostfwd=tcp:127.0.0.1:1443-192.236.188.99:443,hostfwd=tcp:127.0.0.1:8080-192.236.188.99:80 \
  -device virtio-net-pci,netdev=n0 \
  -display curses \
  -pidfile /tmp/edge-rehearsal/qemu.pid
```

In the installer console (auto-login root on tty1), verify the static address
and set a throwaway SSH password for the install:

```sh
ip -4 -br addr show
ip route
echo 'root:rehearsal' | chpasswd
```

From another host shell, install with `nixos-anywhere` and keep the installer
alive (`--phases disko,install` omits the reboot):

```sh
cd ~/Repos/github.com/smores56/homelab-nix
NIX_BUILD_CORES=2 SSHPASS=rehearsal \
NP_RUNTIME=proot nix shell --offline "$ANYWHERE" -c nixos-anywhere \
  --flake .#smoresnet \
  --target-host root@127.0.0.1 \
  --ssh-port 2222 \
  --ssh-option UserKnownHostsFile=/dev/null \
  --ssh-option StrictHostKeyChecking=no \
  --env-password \
  -i /tmp/edge-rehearsal/id_ed25519 \
  --phases disko,install \
  --build-on local \
  --no-disko-deps \
  --no-substitute-on-destination \
  --option max-jobs 1 \
  --option cores 2
```

Verify the installed disk before rebooting: `vda1` is a ~1 MiB `BIOS boot`
partition, `vda2` is ext4 `PARTLABEL=disk-main-root` mounted at `/mnt`,
the target fstab (`nixos-enter --root /mnt -c 'cat /etc/fstab'`) references
`/dev/disk/by-partlabel/disk-main-root` for `/` and has no `/boot` or ESP
entry, `/mnt/boot/grub/grub.cfg` and `/mnt/boot/grub/i386-pc` exist, and
`/mnt/boot/efi` is absent.

Power off the installer, start the VM again with no ISO (`-boot order=c`),
and verify:

- SeaBIOS boots GRUB from the virtio disk and the installed system reaches
  `multi-user.target`;
- `lsblk`/`findmnt` show the BIOS boot partition and ext4 root on `vda2`;
- `nft list ruleset` allows public TCP 443, UDP 41641, ICMP and tailscale-only
  TCP 22, with no public 80 or 22 (the temporary break-glass option used
  during the live cutover has been removed); Caddy listens on 443 only;
- `sshd`, `caddy`, `tailscaled` and `comin` are active. In a fresh VM without
  the host age key, sops secret setup fails intentionally, so
  `recovery-reader` retries without credentials, `recovery-copyparty` has no
  mounted view, and paging secrets are missing; that is the rehearsal's known
  secret degradation, not a layout failure.

Tear down the VM and `/tmp/edge-rehearsal` after recording the evidence.

## Direct install on the live VPS

The 2026-12-30 cutover used the kexec path below instead of mounting an
installer ISO. Only proceed after the pre-cutover gates, repo gate and VM
rehearsal pass. The installer is reached over the temporary key-only public
SSH path; the kexec RAM installer preserves the old authorized keys and
static network config, and has no Tailscale. Keep RackNerd console access as
the emergency recovery path.

1. Stop old Caddy to quiesce state, keep `tailscaled` up for the old SSH path,
   and take and verify the carry-over backup one last time (Section "Before
   cutting over"), including checksums and permissions. Ensure the temporary
   public SSH rule is restricted to the operator's current source address.
2. Ensure the edge commit (including the re-encrypted
   `secrets/smoresnet/*.yaml`, `secrets/common.yaml`, and the gate-green
   configuration) is on `main` and that CI's required check passed. comin
   follows `main` as soon as the new system boots.
3. **Kexec into the RAM installer.** `nixos-anywhere` 1.14.0 has no
   `--post-kexec-ssh-host`, so run the `kexec` phase separately against the
   public address. Run from `smorespro` with the rootless Nix wrapper and
   disable the local SSH agent and multiplexing, which otherwise interfere
   with `ssh-copy-id`:

   ```sh
   ANYWHERE="$(NIX_BUILD_CORES=2 flock /tmp/opencode/nix-portable.lock \
     nix build --no-link --print-out-paths \
     .#nixosConfigurations.smoresnet.pkgs.nixos-anywhere \
     --option max-jobs 1 --cores 2)"
   env -u SSH_AUTH_SOCK NIX_BUILD_CORES=2 NP_RUNTIME=proot \
     nix shell --offline "$ANYWHERE" -c nixos-anywhere \
     --flake .#smoresnet \
     --target-host root@192.236.188.99 \
     --ssh-port 22 \
     --ssh-option IdentityAgent=none \
     --ssh-option ControlMaster=no \
     --ssh-option ControlPath=none \
     --ssh-option UserKnownHostsFile=/tmp/edge-installer-known-hosts \
     --ssh-option StrictHostKeyChecking=accept-new \
     -i "$HOME/.ssh/id_smortress" \
     --phases kexec \
     --build-on local \
     --no-substitute-on-destination \
     --option max-jobs 1 \
     --option cores 2
   ```

   The kexec installer inherits the old authorized keys and writes the old
   static address/routes from the machine's MAC into its systemd-networkd
   config (in the live cutover: `ens3` `192.236.188.99/26`, default via
   `192.236.188.65`). Verify over public SSH before touching the disk:

   ```sh
   ssh -F /dev/null -o BatchMode=yes -o IdentitiesOnly=yes \
     -i ~/.ssh/id_smortress -o UserKnownHostsFile=/dev/null \
     -o StrictHostKeyChecking=no root@192.236.188.99 \
     'hostname; cat /proc/cmdline; ip -4 -br addr show; ip -4 route'
   ```

   Expect hostname `nixos-installer`, an initrd `init=/nix/store/...-nixos-installer.../init`
   command line, and the static public address on `ens3`. `/dev/vda` is still
   the old FCOS layout at this point.

4. **Disko and NixOS install.** Run `nixos-anywhere` again with
   `--phases disko,install` (no kexec, no reboot) against the same public
   address. Do not pass `--no-disko-deps`: the minimal kexec installer does not
   provide disko's dependencies. Use key auth (no `--env-password`):

   ```sh
   env -u SSH_AUTH_SOCK NIX_BUILD_CORES=2 NP_RUNTIME=proot \
     nix shell --offline "$ANYWHERE" -c nixos-anywhere \
     --flake .#smoresnet \
     --target-host root@192.236.188.99 \
     --ssh-port 22 \
     --ssh-option IdentityAgent=none \
     --ssh-option ControlMaster=no \
     --ssh-option ControlPath=none \
     --ssh-option UserKnownHostsFile=/tmp/edge-installer-known-hosts \
     --ssh-option StrictHostKeyChecking=accept-new \
     -i "$HOME/.ssh/id_smortress" \
     --phases disko,install \
     --build-on local \
     --no-substitute-on-destination \
     --option max-jobs 1 \
     --option cores 2
   ```

   The install may log a non-fatal `setupSecrets` failure because the machine
   age key is not restored yet. Verify the target disk before restoring:
   `vda1` is a ~1 MiB `BIOS boot` partition, `vda2` is ext4
   `PARTLABEL=disk-main-root` mounted at `/mnt`, the target fstab
   (`nixos-enter --root /mnt -c 'cat /etc/fstab'`) references
   `/dev/disk/by-partlabel/disk-main-root` for `/` and has no `/boot` or ESP
   entry, `/mnt/boot/grub/grub.cfg` and `/mnt/boot/grub/i386-pc` exist, and
   `/mnt/boot/efi` is absent. Do not resolve target `/etc/static` links from
   the installer namespace; use `nixos-enter --root /mnt`.

   If disko or the installer does not start, stop and recover through the
   RackNerd console before retrying; never run a second blind wipe.

5. **Restore carry-over before first boot.** Copy the archive and checksum to
   the installer (`scp` with the same key/known-hosts options), verify the
   checksum, and run the private restore helper into `/mnt`:

   ```sh
   scp ... old-edge.tar old-edge.tar.sha256 root@192.236.188.99:/tmp/
   ssh ... root@192.236.188.99 \
     'cd /tmp && sha256sum -c old-edge.tar.sha256 &&
      bash -s -- /tmp/old-edge.tar /mnt' < restore-carryover.sh
   ```

   The helper unpacks the archive preserving modes/ownership and normalizes:
   - `/mnt/var/lib/homelab/age/keys.txt` (`0400 root:root`; parents `0711` /
     `0700`), so sops-nix decrypts `secrets/smoresnet/*.yaml` and
     `secrets/common.yaml` on first boot.
   - `/mnt/etc/ssh/ssh_host_*` (`0600` private, `0644` public, root-owned), so
     the old host keys and Warpgate's known-host entry survive.
   - `/mnt/var/lib/tailscale/` (root-owned `0700` dir, `0600` files), so
     `tailscaled` resumes the existing node with `tag:vps`.
   - `/mnt/var/lib/caddy/` owned recursively by numeric `239:239` (the
     evaluated `caddy` uid:gid; do not use the group name from the installer),
     including the parents `/mnt/var/lib/caddy`, `.local` and `.local/share`
     so uid 239 can traverse to `.local/share/caddy/`; preserve modes so Caddy
     reuses its ACME account and certificates instead of reissuing.

   Verify the restored host-key fingerprints and ownership/modes, then `sync`
   and reboot the installer into the disk. The new NixOS system boots with the
   static network and the final firewall; public TCP 22 closes unless a
   temporary break-glass option is configured. Tailscale must come up with the
   restored state for SSH access; otherwise recover through the RackNerd
   console.

## First boot and verification

1. Confirm the BIOS boot, `vda` layout, static address `192.236.188.99/26`,
   default route via `192.236.188.65`, `eth0`, and listening services. Check
   `systemctl status sshd caddy tailscaled comin recovery-reader
   recovery-copyparty` and `journalctl -b -u sops-install-secrets`.
2. **Users, SSH and Home Manager:** confirm `getent passwd smores` reports
   `/var/home/smores` and `id smores` includes `wheel`. From another tailnet
   host verify `ssh smores@smoresnet true` works (the default login),
   `ssh -o BatchMode=yes root@smoresnet true` still works key-only, and
   password SSH is refused. As root on the edge, confirm
   `/run/secrets-for-users/smores-password-hash` exists and `passwd -S root`
   is not locked without printing the hash. Then bootstrap Home Manager once
   as `smores`; use the commit `comin status --json` reports as installed, and
   run `git`/`nix build` inside `nix shell nixpkgs#git` because the minimal
   edge image has no system git and evaluating the `mitos` input needs it:

   ```sh
   mkdir -p ~/Repos/github.com/smores56
   nix shell nixpkgs#git -c git clone https://github.com/smores56/homelab-nix.git \
     ~/Repos/github.com/smores56/homelab-nix
   nix shell nixpkgs#git -c git -C ~/Repos/github.com/smores56/homelab-nix \
     checkout <installed-commit>
   cd ~/Repos/github.com/smores56/homelab-nix
   nix shell nixpkgs#git -c nix build \
     .#homeConfigurations.smoresnet.activationPackage
   ./result/activate
   ```

   Verify `loginctl show-user smores -p Linger` reports `Linger=yes` and
   `systemctl --user is-active home-manager-auto-upgrade.timer` reports
   `active`.
3. Confirm Tailscale on the edge: `tailscale status --json` reports node
   `smoresnet` running with `Tags: ["tag:vps"]` and the same DNS name; from
   the tailnet confirm the node is approved. Verify known-host continuity from
   another machine plus a Warpgate root grant if present.
4. Verify public sites and redirects against the unchanged DNS names:
   - `https://sammohr.dev/` returns 200 with the site content and CSP;
   - `https://www.sammohr.dev/` 301 to the apex;
   - `https://resume.sammohr.dev/` 302 to the resume PDF release;
   - `https://keyboards.sammohr.dev/` 301 to the keyboards repo;
   - `https://bootstrap.sammohr.dev/` 302 to the homelab-nix repo;
   - `https://mta-sts.sammohr.dev/.well-known/mta-sts.txt` returns the policy;
   - `https://photos.sammohr.dev/`, `https://calibre.sammohr.dev/` and
     `https://wallpapers.sammohr.dev/` reach their tailnet Service upstreams;
   - `https://github-webhook.sammohr.dev/` reaches the receiver guest's
     Tailscale Service upstream (unsigned GET returns 405; a signed `ping`
     returns 200);
   - `https://cache.sammohr.dev/nix-cache-info` returns 200 and any path
     outside `/nix-cache-info`, `/*.narinfo`, `/nar/*` returns 404.
5. Verify the recovery reader independently of the server:
   - `https://recovery.sammohr.dev/` returns 401 with
     `WWW-Authenticate: Basic realm="Smores recovery"`;
   - with `smortress` powered off, log in with the family password from the
     recovery kit, browse the latest verified snapshot and download a file
     (`206`/complete content), then `POST /lock` and confirm the next request
     is 401 again. This login/download is an operator gate because the
     password is never stored in the repo or SOPS secrets.
6. Run an outside TCP scan against `192.236.188.99` (for example
   `nmap -Pn -p-` from `smorespro` or another external network): only
   `443/tcp` must be open publicly. UDP `41641` and ICMP remain allowed by
   design; public SSH 22 and port 80 must fail. The temporary
   `homelab.edge.network.breakGlassPublicSsh` option, host setting and checks
   were removed on `main` after the 2026-12-30 cutover; do not leave a
   permanent public SSH rule in place.
7. Confirm `comin status --json` reports the edge on the expected `main`
   commit with `eval_status = "evaluated"`, `build_status = "built"` and
   `deployer.status = "done"`, and that `sops-install-secrets` succeeded. On
   the 4 GiB edge confirm `/etc/sysctl.d/60-nixos.conf` sets
   `vm.overcommit_memory=1`: iets 0.5.1 eagerly maps a 4 GiB evaluator stack
   and panics on this host without it (upstream `numtide/iets#858`; remove the
   sysctl once that fix is in the flake). After the first green deployment,
   record the verification evidence in the private status note.

## Carry-over backup commands

Run from a host that can reach the old edge over the tailnet, writing to an
owner-only private directory outside the repo (never print key contents).
Fail-fast and write to a temporary file before moving it into place:

```sh
set -euo pipefail
umask 077
DEST="$HOME/Documents/edge-migration-carryover"
install -d -m 0700 "$DEST"
TMP="$(mktemp "$DEST/old-edge.tar.XXXXXX")"
TMP_SUM="$(mktemp "$DEST/old-edge.tar.sha256.XXXXXX")"
trap 'rm -f "$TMP" "$TMP_SUM"' EXIT
ssh root@smoresnet 'tar -C / -cf - \
  etc/ssh/ssh_host_ed25519_key etc/ssh/ssh_host_ed25519_key.pub \
  etc/ssh/ssh_host_ecdsa_key etc/ssh/ssh_host_ecdsa_key.pub \
  etc/ssh/ssh_host_rsa_key etc/ssh/ssh_host_rsa_key.pub \
  var/lib/caddy/.local/share/caddy var/lib/tailscale \
  var/lib/homelab/age/keys.txt' > "$TMP"
SUM="$(sha256sum "$TMP" | cut -d' ' -f1)"
printf '%s  %s\n' "$SUM" "old-edge.tar" > "$TMP_SUM"
mv "$TMP" "$DEST/old-edge.tar"
mv "$TMP_SUM" "$DEST/old-edge.tar.sha256"
trap - EXIT
```

Extract the archive into a private directory to generate the manifest and
verify the age key decrypts `secrets/smoresnet/*.yaml` and
`secrets/common.yaml`; keep the archive and extracted tree owner-only (`0700`
directories, `0600` files) and out of git.
