# Server install and restore runbook

Operational procedure for moving `smortress` from the old Fedora CoreOS/ZFS
system to NixOS on the Samsung 980 PRO. This is a human-run hardware procedure:
agents must not partition, format, unlock, or install disks. Private hardware
facts not already encoded in the public NixOS configuration (LAN/Tang
endpoints, recovery-kit contents) stay outside this public repository.

## Target layout

- **System disk:** the Samsung 980 PRO named by
  `homelab.server.hardware.systemDisk`. The old Fedora CoreOS partitions, old
  root LUKS and old ZFS pool on this disk are **wiped**.
- **Untouched disks:** the 970 EVO (`restic-ssd`, ext4, existing Restic
  repository) and the 5 TB HDD (`restic-hdd`, ext4, existing Restic
  repository). Never name either in disko or an install command.
- **Partitions on the 980:** one 1 GiB unencrypted vfat ESP mounted at `/boot`
  (systemd-boot, kernel + initrd), then one LUKS container using all remaining
  space. No LVM, no separate data partition.
- **Inside that LUKS container:** one btrfs filesystem with subvolumes:

  | Subvolume | Mount point | Contents |
  | --- | --- | --- |
  | `/root` | `/` | NixOS system and host config |
  | `/home` | `/var/home` | `smores` home (server uid/gid 1001) |
  | `/nix` | `/nix` | Nix store |
  | `/raw` | `/var/srv` | Raw data groups (also `/srv` symlink) |
  | `/state` | `/var/lib/state` | Service and agent state |
  | `/cache` | `/var/lib/cache` | Rebuildable cache (model, Immich media) |
  | `/snapshots` | `/.snapshots` | Transient per-backup snapshots only |

- **Unlock:** root LUKS accepts the offline passphrase stored in the recovery
  kit, plus one Clevis SSS token bound to the host LUKS header (Tang + TPM2,
  threshold 2). The ESP stays unencrypted because UEFI reads the kernel/initrd
  from it before unlock. The Clevis token is bound **after** first boot on the
  new disk; the old disk header is gone. The token has no PCR/boot-measurement
  policy (stock Tang+TPM2), so physical access to the unencrypted ESP and boot
  chain remains a residual risk to revisit with Secure Boot/UKI and measured
  PCRs rather than a property this layout proves.
- **Snapshots:** there is no hourly snapshot timer and no ZFS/sanoid. Each
  Restic backup service creates transient read-only btrfs snapshots under
  `/.snapshots/resticprofile-<unit>-<target>/` in `backupPrepareCommand`,
  bind-mounts snapshot paths read-only, and deletes the snapshots in
  `backupCleanupCommand` after Restic exits.

## Before cutting over

- Build and pass the gate (`nix build .#all-checks`), and rehearse the
  all-btrfs image in a local VM (install, unlock, subvolume mounts, one
  backup's snapshot create/cleanup, restore).
- The SOPS creation rules include the smortress machine age recipient for
  every `secrets/smortress/*.yaml` file (including `cache.yaml`,
  `github-capture.yaml`, and `github-webhook.yaml`) and include all three host
  machines for the shared `secrets/common.yaml`. With an admin/YubiKey, run
  `sops updatekeys` on each changed file, then **commit and push the
  re-encrypted ciphertext** to `main` before installing or booting (ciphertext
  is safe to publish). Confirm each file's SOPS metadata lists the
  `machine_smortress` age recipient from `.sops.yaml` without printing
  decrypted values; `secrets/common.yaml` lists admin, all three host machines
  and YubiKey. Without this, sops-nix cannot decrypt on first boot.
  Keep the host's private age identity (the smortress machine key from the
  1Password SOPS entry) in the temporary copy and the recovery kit; never put
  it in the repo or Nix store.
- Verify the existing Restic password and R2 credentials in the new SOPS file
  match the live repositories, and that `warpgate-encryption-keys` matches the
  Warpgate database being restored. Take a fresh Immich logical dump with the
  old server's dump script (`immich.dump`, custom-format `PGDMP`) while
  Postgres is running. On the new NixOS Immich guest, stock
  `services.postgresqlBackup` instead writes `immich.sql` (rotating
  `immich.prev.sql`) under `/var/lib/state/immich/dumps`; do not confuse the
  old pre-cutover dump with the new scheduled dumps.
- Verify free space on the 970 EVO (the temporary copy fits there with ample
  margin) and SMART health of the 970/HDD. Re-confirm the 980 is the target
  disk by its `/dev/disk/by-id` path in the installer.
- Prepare a NixOS USB installer/rescue stick as the fallback for the remote
  kexec + `nixos-anywhere` install. Keep the Tang server running.

## Quiesce and temporary copy

Every command below runs as root on the old server. Do not proceed until the
copy's manifests and checksums pass.

1. Stop backup timers first, then stop all application/agent services and
   containers. Keep Immich Postgres running long enough for a final logical
   dump, verify the new dump is complete and starts with `PGDMP`, then stop
   Postgres. Confirm no application process can write to `/var/srv`,
   `/var/lib/state`, or `/var/lib/cache`.
2. Create a root-only destination on the 970 EVO, e.g.
   `DEST=/var/lib/restic/ssd/pre-wipe-<date>` (`0700 root:root`; it must not
   touch the existing `restic/` repository). This copy is plaintext by explicit
   migration decision: root-only modes do not protect a removed disk, so keep
   the 970 physically controlled, do not leave the copy in place longer than
   needed, and delete it as soon as restore and fresh backups are verified
   (plan a full-disk overwrite/TRIM or accept residual data remanence before
   repurposing the SSD).
3. Copy with `rsync -aHAX --numeric-ids` and **no `-x`** (the old raw groups are
   separate mounted child datasets), excluding `lost+found` and old snapshot
   metadata. Use this destination layout:

   | Destination under `$DEST` | Source |
   | --- | --- |
   | `raw/` | `/var/srv/` (all raw groups) |
   | `state/` | live `/var/lib/state/` base (including Warpgate and Immich Postgres/dump) |
   | `cache/immich/media/` | live `/var/lib/cache/immich/media/` |
   | `cache/agent/model/` | live `/var/lib/cache/agent/model/` |
   | smortress machine key (1Password SOPS entry) | `/var/lib/homelab/age/keys.txt` |
   | `old-root/ssh_host/` | `/etc/ssh/ssh_host_*` |
   | `old-root/tailscale/` | `/var/lib/tailscale/` |
   | `old-root/home/` | `/var/home/smores/` excluding `.cache` and `.local/share/containers` |

   Exclude legacy unmounted `tank/state/*` children, obsolete OPDShelf state,
   and rebuildable cache (`zot`, `valkey`, `ml-cache`, `mbx`). The live
   `cache/immich/media` and `cache/agent/model` trees are copied above; do not
   copy the obsolete legacy `tank/state/immich-media` or
   `tank/state/agent-model` copies. Do not copy `/etc/luks/data`; it is
   obsolete under the all-btrfs layout.
4. Verify the copy before wiping: compare sorted path/type/size/uid:gid/mode
   manifests and a checksum pass (or `rsync --dry-run --checksum`) for raw,
   state, cache, and `old-root`; confirm the Immich dump, Warpgate
   database/keys, age key, SSH host keys, Tailscale state, and home copy
   exist; spot-check ACLs with `getfacl`. Run `sync`, unmount the 970/HDD, and
   export/unmount the old ZFS pool (`zpool export tank`). The 970 and HDD must
   be clean and untouched by the installer.

## Install NixOS on the 980

1. From a machine on the tailnet/LAN, run `nixos-anywhere` against the old
   server (remote kexec then SSH install) with `.#smortress`. Supply the new
   offline LUKS passphrase at disko's interactive `askPassword` prompt (run
   from an interactive terminal; if remote kexec or the prompt is unavailable,
   use the prepared USB installer console at the server). Never commit the
   passphrase or place it in the Nix store. Run only the install phases and
   **omit the reboot** (for example `--phases disko,install`, prepending
   `kexec` when installing from the running old system) so the installer keeps
   `/mnt` mounted and SSH available.
2. Confirm disko targeted only the 980 by-id disk and left the 970 and HDD
   alone. **Do not boot the installed system yet.** From the installer, mount
   the 970 read-only at `/mnt/tmp/restore` and restore everything into `/mnt`
   as described in the next section, including the host age key, SSH host
   keys, Tailscale state, home, Warpgate, and all data. This prevents the first
   normal boot from starting services, timers, or Tailscale against empty
   state or a fresh identity.
3. After the restore into `/mnt` is verified, `sync`, unmount
   `/mnt/tmp/restore`, and power off/reboot into the installed system on the
   980.

## Restore into the new root

Restore before the first normal boot, from the installer with the new root
mounted at `/mnt`. Paths below are relative to that new root; prefix them with
`/mnt` while restoring from the installer. Set
`SRC=/mnt/tmp/restore/pre-wipe-<date>` and use
`rsync -aHAX --numeric-ids` from `$SRC` to preserve numeric ownership, POSIX
ACLs, and modes. Copy directory *contents* (trailing slash) so the top-level
mount directories keep their filesystem defaults; NixOS `systemd-tmpfiles`
applies the top-level modes and default ACLs on first boot (or re-run
`systemd-tmpfiles --create` if ever restoring after boot). The raw ACL rules
set explicit access and default masks (`m::rwx,d:m::rwx`) because the
directory rule's 0750 chmod otherwise lowers the mask on restored ACLs to
r-x and masks out the named-user write entries.

1. **Identity and home** — before first boot so sops-nix, SSH, and Tailscale
   see the old host identity immediately:
   - Install the smortress machine key at `/var/lib/homelab/age/keys.txt`
     (`0400 root:root`; create `/var/lib/homelab` 0711 and `age` 0700).
   - Restore `$SRC/old-root/ssh_host/*` into `/etc/ssh/` (private keys
     `0600 root:root`, public keys `0644`).
   - Restore `$SRC/old-root/tailscale/` into `/var/lib/tailscale/` preserving
     root ownership and modes.
   - Restore `$SRC/old-root/home/` into `/var/home/smores/` (owned
     `1001:1001`). The old and new Tailscale identities must never be online
     together; the old 980 is wiped before the new host first boots.
   - Confirm every `secrets/smortress/*.yaml` file (including
     `github-webhook.yaml` and `github-capture.yaml`) and `secrets/common.yaml`
     were re-encrypted, committed, and pushed with the machine recipient
     before this first boot.
2. **Raw (`/var/srv`)** — copy `$SRC/raw/` into `/var/srv/`. All groups:
   `books`, `calendar`, `email`, `files`, `github`, `music`, `photos`,
   `wallpapers`, plus empty/new `finance`, `history`, `sdlc`. `/var/srv`
   itself is `root:root` 0751 so `smores` cannot rename a group directory and
   swap in a symlink; the group directories and their contents are
   `smores:smores` (uid/gid 1001 on smortress) 0750. `files`,
   `photos`, `books`, `music`, `email`, `calendar`, `finance`, `history`,
   `sdlc` carry the smores/assistant/coding ACL
   (`u:smores:rwX,u:967:rX,u:1000:rwX` plus defaults), `github` carries the
   read-only mirror ACL (`u:smores:rwX,u:967:rX,u:1000:rX` plus defaults and
   masks in the tmpfiles rule), and `wallpapers` has no ACL. `files/todos` and
   `files/notes` add the coding rwX ACL. The old `github` and `wallpapers`
   trees are owned by uid 1000; after the copy, `chown -R 1001:1001
   /var/srv/github /var/srv/wallpapers` so the capture service and wallpapers
   guest (uid 1001) own them. The boot `github-acl-repair.service`, capture,
   and mirror-sync repairs then apply read-only `u:967`/`u:1000` entries
   across the tree, leave `/var/srv/github` without default ACLs, and add
   `u:github-mirror` read-only entries under `github/repositories` (including
   traversal entries on `/var/srv/github` and `/var/srv/github/github` when
   `repositories` exists, or across the whole tree when it is absent or a
   symlink).
   Never recursively chown the other ACL-bearing raw groups.
3. **State (`/var/lib/state`)** — copy the live base from `$SRC/state/` into
   `/var/lib/state/`, excluding obsolete paths (`opdshelf`, old
   `agent/feeds`, `agent/media`, `.migrate` markers) unless the private
   inventory says a specific directory holds data worth keeping.
   `/var/lib/state` itself is `root:root` 0751 so systemd-tmpfiles can create
   and chown the nested state directories safely; do not restore 1000
   ownership on that parent. Ownership:
   - `immich/postgres`, `immich/dumps`: `immich` parent `1000:1000` 0751
     (postgres uid 71 needs traversal); the `postgres` and `dumps`
     directories `71:71` 0700. The old container
     ran as uid 1000, so the restored PGDATA entries must be made postgres
     owned before first boot: `chown -R 71:71 /var/lib/state/immich/postgres`
     (the stock postgres service runs as uid 71 and will not start with
     1000-owned PGDATA files). The new guest pins PostgreSQL 17: verify
     `immich/postgres/PG_VERSION` is `17` and that the fresh old-server
     `immich.dump` is present. If the old cluster is a different major
     version, do not restore `immich/postgres`; let the new guest initialize a
     fresh 17 cluster and restore `immich.dump` logically into it. New NixOS
     dumps use `immich.sql`/`immich.prev.sql` under the same dumps directory.
   - `syncthing` parent `root:root` 0755, `config`/`versions` `1000:1000`
     0750. Pause Syncthing peers or keep the primary device from re-syncing
     until verified.
   - `navidrome`, `collectors` (`mbsync`, `vdirsyncer`, `ffs`, `beets`),
     `agent/coding`, `warpgate`: `1000:1000` 0750.
   - `calibre`: `1000:1000` 0750, starts fresh (old OPDShelf state is not
     migrated). On first CWA start, confirm the one-time UI prompt to import
     existing books from the read-only `/srv/books` originals into
     `/var/lib/state/calibre/library`.
   - `beszel`: `root:root` 0750.
   - `agent`: `root:root` 0755; `agent/local`, `agent/local/email`,
     `agent/local/calendar`: `967:967` 0750.
4. **Cache (`/var/lib/cache`)** — copy `$SRC/cache/immich/media/` into
   `/var/lib/cache/immich/media/` and `$SRC/cache/agent/model/` into
   `/var/lib/cache/agent/model/`, owned `1000:1000` 0751 (the inference
   service's DynamicUser needs traversal). Do not restore
   `zot`, `valkey`, `ml-cache`, `mbx`, or the obsolete legacy model/media
   copies; those are rebuilt by their services.
5. **Warpgate** — under `warpgate` in the restored state tree, with its
   database, TLS/SSH keys, and agent keys restored. Verify the Warpgate
   encryption key comes from the restored SOPS secret.

Ownership reconciliation: the server's `smores` is deliberately `1001:1001`
(laptop stays `1000:1000`); coding and most service state stay `1000:1000`,
assistant stays `967:967`, and Immich Postgres stays `71:71`. After the bulk
copy, run a recursive ownership summary for each restored root and compare it
with the table above; fix only mismatches before starting services:
`chown -R 1000:1000` for `immich` (then `chown -R 71:71 immich/postgres`),
`syncthing/config`, `syncthing/versions`, `navidrome`, `collectors`,
`agent/coding`, `warpgate`, and cache media/model; `chown -R 967:967
agent/local`; `chown -R root:root beszel`; restore the root-owned parent
modes for `/var/lib/state` (0751), `/var/lib/state/syncthing` (0755),
`/var/lib/state/agent` (0755), `/var/lib/cache` (0755), and `/var/srv`
(0751) after rsync. For raw, recursively chown the restored `github` and
`wallpapers` trees to `1001:1001`; `github`'s read-only ACLs are re-applied by
`github-acl-repair.service` after the chown. Never blindly `chown` the other
ACL-bearing raw groups because POSIX ACLs are part of the access contract.

## First boot and verification

1. Boot the 980 and unlock root with the offline passphrase. Verify the ESP,
   systemd-boot, LUKS mapping, and all seven btrfs subvolume mounts
   (`findmnt -t btrfs`, `btrfs subvolume list /`), and confirm sops-nix
   decrypted the host secrets and `secrets/common.yaml` with the restored age
   key.
2. Activate standalone Home Manager for `smores` once. The restored home does
   not include `~/Repos/github.com/smores56/homelab-nix`, and Nix evaluation of
   the `mitos` input needs `git`, which the minimal host image does not
   include before the first activation. Clone the repo at the installed
   commit (`comin status --json` reports the installed `main` commit) and
   build its pinned activation package using `git` from a nix shell:

   ```sh
   mkdir -p ~/Repos/github.com/smores56
   nix shell nixpkgs#git -c git clone https://github.com/smores56/homelab-nix.git \
     ~/Repos/github.com/smores56/homelab-nix
   nix shell nixpkgs#git -c git -C ~/Repos/github.com/smores56/homelab-nix \
     checkout <installed-commit>
   cd ~/Repos/github.com/smores56/homelab-nix
   nix shell nixpkgs#git -c nix build \
     .#homeConfigurations.smortress.activationPackage
   ./result/activate
   ```

   The server sets `users.users.smores.linger = true`, so the 15-minute
   `home-manager-auto-upgrade` user timer keeps running after SSH logout.
   Verify `loginctl show-user smores -p Linger` reports `Linger=yes` and
   `systemctl --user is-active home-manager-auto-upgrade.timer` reports
   `active`.
3. Bind a fresh Clevis SSS token (Tang + TPM2, threshold 2) to the new LUKS
   header using the homelab Tang endpoint and signing thumbprint from the
   private hardware facts. Inspect the token with
   `clevis luks list -d <luks-device>` (expect Tang + TPM2 pins, threshold 2).
   Verify the token without printing its slot passphrase:
   `clevis luks pass -d <luks-device> -s <slot> | cryptsetup open --test-passphrase <luks-device>`
   (never run `clevis luks pass` alone; it prints the slot passphrase), then
   prove a cold boot with Tang reachable and with the offline passphrase
   fallback. Record the new offline passphrase (and the recovery kit's copy of
   the smortress machine key) in the recovery kit; there is no data-LUKS passphrase
   under all-btrfs.
4. Check services in this order, stopping to fix any failure before moving on:
   files/Syncthing (peers paused until verified); photos/Immich (originals,
   Postgres, and dump); books/Calibre (one-time import prompt) and
   music/Navidrome; wallpapers; dashboard/Beszel; access/Warpgate (database,
   keys, encryption secret); agents (coding, assistant, gateway, browser,
   inference, collectors) with GPU passthrough proven by ten inference guest
   restarts and the console still usable; and Tailscale Serve routes including
   `svc:cache`, `svc:github-webhook`, and `svc:github-mirror`. Verify
   `github-mirror-sync.service`, `github-acl-repair.service`,
   `github-mirror-daemon.service`, and `github-repo-sync.timer`; the webhook
   receiver and live push updates also require the owner rollout checklist in
   `docs/architecture.md`.
5. Run one backup job and verify its snapshot exists in the repository with
   real content (not an empty raw tree); confirm the transient btrfs snapshot
   directory under `/.snapshots` is gone after the unit finishes. Then
   run/observe all 10 units × 3 targets (ssd, hdd, R2) and restore a sample
   from the R2/edge reader. After renaming/removing a backup unit or narrowing
   its source roots, check `/.snapshots` for orphaned `resticprofile-*`
   subvolumes while no backup unit is running and delete them with
   `btrfs subvolume delete`.
6. Only after restore and fresh verified backups succeed, delete the 970
   temporary copy and leave the existing `restic-ssd` repository intact.
   Re-run `btrfs scrub start -B /` (or the weekly timer) and confirm no errors.
