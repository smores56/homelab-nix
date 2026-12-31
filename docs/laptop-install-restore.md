# Laptop install and restore runbook

Human-run procedure for moving `smorespro` from the old Fedora CoreOS (`uCore
minimal`) image to NixOS. **Do not start this cutover on the live laptop until
Sam explicitly signals.** This work is prepared in advance; the current laptop
image remains in use until then. Agents must not partition, format, unlock,
enroll YubiKeys, or run sudo/hardware steps. Private recovery material (Wi-Fi
credentials, the machine age key, YubiKey PINs, recovery passphrases, owner
secrets) stays outside this public repository.

## Target layout

- **Disk:** `/dev/disk/by-id/nvme-XPG_MARS_970_PLUS_2Q02291QG22Y` only. Confirm
  it is the laptop NVMe and the only disk before running disko.
- **Partitions:** one 1 GiB unencrypted vfat ESP at `/boot` (systemd-boot),
  then one LUKS2 container named `cryptroot` using the rest of the disk.
- **Filesystems:** one btrfs filesystem inside `cryptroot` with subvolumes
  `/root` mounted at `/`, `/home` mounted at `/var/home`, and `/nix` mounted at
  `/nix`.
- **Unlock:** interactive passphrase keyslot plus three YubiKey FIDO2 keyslots
  (`fido2-device=auto` in initrd). There is no TPM unlock and no Tang-over-Wi-Fi
  unlock; the old laptop's Tang-over-Wi-Fi candidate is dropped.
- **Secure Boot:** this configuration installs unsigned systemd-boot and an
  unsigned kernel. The Framework Laptop 13 Pro (Insyde BIOS) ships with Secure
  Boot enabled, so disable it in firmware before booting the NixOS installer
  USB or installing:
  1. Power off the laptop, then power on and press **F2** repeatedly during
     boot to enter BIOS setup (from the old Fedora system,
     `sudo systemctl reboot --firmware-setup` also enters setup).
  2. Open **Administer Secure Boot** (or **Security -> Secure Boot** on older
     firmware), set **Enforce Secure Boot** / **Secure Boot** to **Disabled**,
     and save with **F10**.
  3. In Fedora verify `mokutil --sb-state` reports `SecureBoot disabled`;
     later on NixOS verify `bootctl status` or `mokutil --sb-state` shows Secure
     Boot disabled. `mokutil --disable-validation` only relaxes shim validation
     and is **not** enough for unsigned systemd-boot/kernel. Alternatively add
     signed boot (for example lanzaboote) as a separate change. Disabling
     Secure Boot does not stop the old Fedora install from booting until it is
     wiped.
  4. Use **F12** at power-on for the one-time boot menu to select the NixOS
     installer USB.
- **Boot menu:** hidden with a zero timeout (`boot.loader.timeout = 0`). If the
  system stops booting, recover with a live USB or
  `nixos-rebuild --rollback` from a working generation.
- **Hostname:** stay `smorespro`; the `u2f_mappings` credential handles were
  registered with origin `pam://smorespro`.

## Before wiping anything

### Repo and secrets gates

- `nix build .#all-checks` is green and `main` has the laptop configuration and
  runbook. `main-protection` is enabled and requires CI `check` before merge,
  because comin on the laptop follows `main`.
- The smorespro machine age recipient is in the `smorespro` and `common`
  creation rules in `.sops.yaml`; every `secrets/smorespro/*.yaml` file
  (currently `deploy.yaml`) has three recipient stanzas (admin, smorespro
  machine and YubiKey), and the shared `secrets/common.yaml` has all three host
  machines plus admin and YubiKey. Confirm without printing values (for example
  count recipient stanzas with `grep -c 'recipient: age1'`).

- Confirm the smorespro machine age identity from the 1Password SOPS entry is
  available (and copied into offline recovery media). Restore it to the new
  root at `/var/lib/homelab/age/keys.txt`, mode `0400 root:root`, before first
  boot. A different identity will not decrypt `secrets/smorespro/*.yaml` or
  `secrets/common.yaml`, and sops-nix needs this key before the `smores`
  account can receive `/run/secrets-for-users/smores-password-hash` and comin
  can page.
- Confirm the three YubiKeys are available and remember their PINs. Check that
  `smortress` is still reachable and administrable from another machine/phone
  (Warpgate or direct key) before wiping the laptop.

### Cutover backup (text documents + OpenCode state only)

Everything else on the laptop is already saved elsewhere or is regenerated.
Create one private cutover archive on an independent encrypted disk; do not
leave it only on the laptop. It contains two things:

1. Text files under `~/Documents` and `~/Downloads` (Markdown, scripts, logs,
   JSON/XML, manifests, etc.). PDFs, tarballs, gzip blobs, `.pyc` files and
   cache trees are excluded.
2. OpenCode state needed to keep sessions and agent memory: `~/.config/opencode`,
   the `~/.local/share/opencode` session database + `files/` + `snapshot/`,
   and `~/.local/state/opencode` minus volatile runtime files. The SQLite
   database is snapshotted with SQLite's backup API so it is consistent even
   while OpenCode is running.

Set `BACKUP` to the mounted independent backup directory and run:

```sh
BACKUP=/path/to/mounted/backup
STAGE=$(mktemp -d /tmp/smorespro-cutover.XXXXXX)
mkdir -p "$STAGE/home/.config/opencode" \
  "$STAGE/home/.local/share/opencode" \
  "$STAGE/home/.local/state/opencode"

# 1. Text files from Documents and Downloads, preserving relative paths.
cd "$HOME"
find Documents Downloads -type f \
  -not -path 'Documents/.rumdl_cache/*' \
  -not -path '*/__pycache__/*' \
  -print0 |
while IFS= read -r -d '' f; do
  case "$(file -b --mime-type "$f")" in
    text/*|application/json|application/xml|application/x-shellscript|inode/x-empty)
      printf '%s\0' "$f" ;;
  esac
done > "$STAGE/text-files.list"
tar --null -T "$STAGE/text-files.list" -cf - | tar -C "$STAGE/home" -xf -

# 2. OpenCode config/state and a consistent SQLite session snapshot.
rsync -a --exclude='service.json' \
  "$HOME/.config/opencode/" "$STAGE/home/.config/opencode/"
python3 - "$STAGE/home/.local/share/opencode/opencode.db" <<'PY'
import os
import sqlite3
import sys

src = sqlite3.connect(
    f"file:{os.path.expanduser('~/.local/share/opencode/opencode.db')}?mode=ro",
    uri=True,
)
dst = sqlite3.connect(sys.argv[1])
with dst:
    src.backup(dst)
src.close()
dst.close()
PY
rsync -a "$HOME/.local/share/opencode/files/" \
  "$STAGE/home/.local/share/opencode/files/"
rsync -a "$HOME/.local/share/opencode/snapshot/" \
  "$STAGE/home/.local/share/opencode/snapshot/"
rsync -a --exclude='pty/' --exclude='locks/' --exclude='service.json' \
  "$HOME/.local/state/opencode/" "$STAGE/home/.local/state/opencode/"
chmod 0600 "$STAGE/home/.local/share/opencode/opencode.db"
chmod 0700 "$STAGE/home/.local/share/opencode" \
  "$STAGE/home/.local/state/opencode"

# Verify the snapshot, then write the archive and remove the plaintext stage.
python3 - "$STAGE/home/.local/share/opencode/opencode.db" <<'PY'
import sqlite3
import sys

con = sqlite3.connect(sys.argv[1])
print(con.execute("pragma integrity_check").fetchone()[0])
print("sessions:", con.execute("select count(*) from session_v2").fetchone()[0])
con.close()
PY
ARCHIVE="$BACKUP/smorespro-cutover.tar.gz"
tar -C "$STAGE/home" -czf "$ARCHIVE" .
rm -rf "$STAGE"
tar -tzf "$ARCHIVE" | sed -n '1,30p'
```

Record `ARCHIVE` and keep it with the independent backup. Verify the archive
contains both `Documents`/`Downloads` text files and `.local/share/opencode`,
`.config/opencode`, `.local/state/opencode`; keep it private because it carries
agent memory and OpenCode credentials.

### Carry-over items already saved elsewhere

These root-owned/config items are not in the cutover archive; restore them from
the existing backup or recovery kit into `/mnt` before first boot. Confirm the
backup contains them before wiping:

| Item | Why carry it | Restore owner/mode |
| --- | --- | --- |
| `etc/NetworkManager/system-connections` | Wi-Fi and network profiles; not in home | `0600 root:root` files, directory owned by root |
| `etc/ssh/ssh_host_*` | preserve laptop SSH identity so Warpgate's known host stays valid | private keys `0600 root:root`, public keys `0644 root:root` |
| `var/lib/homelab/age/keys.txt` | sops-nix machine identity for `secrets/smorespro/*.yaml` and `secrets/common.yaml` | `0400 root:root`; `/var/lib/homelab` `0711`, `age` `0700` |
| `var/lib/tailscale` | preserve the tailnet node identity and address; otherwise join fresh and update the ACL | `0700 root:root` |
| `var/lib/state/syncthing/{config,versions}` | Syncthing device identity, pairing and version history | directory files `1000:1000`; `config`/`versions` `0750`, parent `0755` |
| `var/lib/state/stremio` | Stremio server settings | `0750 1000:1000` |
| `var/lib/fprint` | fingerprint enrollments (skip re-enrollment) | `0700 root:root` |
| `var/lib/bluetooth` | Bluetooth pairings | `0700 root:root` |

### Live state to record (read-only)

```sh
lsblk -o NAME,PATH,FSTYPE,LABEL,UUID,MOUNTPOINTS,MODEL,SERIAL
ls -l /dev/disk/by-id/nvme-XPG_MARS_970_PLUS_2Q02291QG22Y
mokutil --sb-state
cat /etc/hostname
getent passwd smores
```

Record current LAN/tailnet addresses, Wi-Fi profile names, fingerprint
enrollment state and whether `/var/lib/tailscale` exists. Do not print
`/etc/NetworkManager/system-connections` or key contents.

## Install

The primary install path is disko + nixos-install driven by `nixos-anywhere`
from a second host while the laptop is booted from the NixOS installer USB.
`--phases disko,install` omits kexec and reboot, so `/mnt` and SSH stay alive
for the carry-over restore before first boot.

1. Boot the prepared NixOS installer USB (keep it available as the rescue
   medium; F12 opens the laptop boot menu). Connect the installer to the
   network, confirm `ip -4 route`, and set a throwaway root password in the
   installer console:

   ```sh
   echo 'root:<throwaway>' | chpasswd
   ```

2. From another host holding a `main` checkout of this repo, build the pinned
   `nixos-anywhere` and run the install against the installer's IP. Supply the
   new offline LUKS passphrase at disko's interactive `askPassword` prompt.
   Use the rootless `NP_RUNTIME=proot` wrapper shown in
   [the edge runbook](edge-install.md) if the source host uses `nix-portable`;
   omit that wrapper and `--offline` on a host with a normal Nix daemon such as
   `smortress`:

   ```sh
   ANYWHERE="$(NIX_BUILD_CORES=2 nix build --no-link --print-out-paths \
     .#nixosConfigurations.smorespro.pkgs.nixos-anywhere \
     --option max-jobs 1 --cores 2)"
   NIX_BUILD_CORES=2 SSHPASS='<throwaway>' \
   NP_RUNTIME=proot nix shell --offline "$ANYWHERE" -c nixos-anywhere \
     --flake .#smorespro \
     --target-host root@<installer-ip> \
     --ssh-option UserKnownHostsFile=/tmp/laptop-installer-known-hosts \
     --ssh-option StrictHostKeyChecking=accept-new \
     --env-password \
     --phases disko,install \
     --build-on local \
     --no-disko-deps \
     --no-substitute-on-destination \
     --option max-jobs 1 \
     --option cores 2
   ```

   Verify disko names only `nvme-XPG_MARS_970_PLUS_2Q02291QG22Y`. If the
   interactive passphrase prompt cannot be answered through `nixos-anywhere`,
   stop before retrying and use the fallback in step 3 rather than running
   disko twice.

   On a macOS source host on the same Wi-Fi (no tailnet needed), install Nix,
   clone this repo, and use `nix shell nixpkgs#nixos-anywhere -c nixos-anywhere`
   with `--build-on remote` instead of `--build-on local`. The installer builds
   the closure on the laptop (the custom `opencode-desktop` package can take
   ~25 minutes), so keep the laptop plugged in and awake; if that fails before
   disko runs, use a native `x86_64-linux` host with Nix such as `smortress`.
3. **Do not reboot into the new system yet.** Fallback if `nixos-anywhere`
   cannot be used: in the installer console run disko from the current `main`
   checkout directly, then `nixos-install --flake <checkout>#smorespro`,
   supplying the offline passphrase at the disko prompt. With the new root
   mounted at `/mnt`, restore everything below before the first boot.
4. **Restore the cutover archive into the new home.** Copy
   `smorespro-cutover.tar.gz` to the installer target (or mount the backup
   disk there), then extract it as root so numeric ownership is preserved:

   ```sh
   sudo install -d -o 1000 -g 1000 -m 0700 /mnt/var/home/smores
   sudo tar -xzpf /path/to/smorespro-cutover.tar.gz \
     -C /mnt/var/home/smores --numeric-owner
   sudo chown -R 1000:1000 \
     /mnt/var/home/smores/Documents \
     /mnt/var/home/smores/Downloads \
     /mnt/var/home/smores/.config/opencode \
     /mnt/var/home/smores/.local/share/opencode \
     /mnt/var/home/smores/.local/state/opencode
   ```

5. **Restore the carry-over items from the existing backup** into `/mnt`
   using the ownership/modes in the table above, especially
   `/mnt/var/lib/homelab` (`0711 root:root`), `age` (`0700`) and `keys.txt`
   (`0400`), `/mnt/var/lib/state` (`0755 root:root`),
   `/mnt/var/lib/state/syncthing` (`0755 root:root`) and its `config` and
   `versions` children (`0750 1000:1000`),
   `/mnt/var/lib/state/stremio` (`0750 1000:1000`), `/mnt/var/lib/fprint`
   and `/mnt/var/lib/bluetooth` (`0700 root:root`). Ensure
   `/mnt/etc/NetworkManager/system-connections` files are `0600 root:root`
   and `/mnt/etc/ssh/ssh_host_*` private keys are `0600 root:root`.
   Verify every `secrets/smorespro/*.yaml` file (currently `deploy.yaml`) and
   `secrets/common.yaml` decrypts with the staged machine identity without
   printing values, from the checkout:

   ```sh
   for f in secrets/smorespro/*.yaml secrets/common.yaml; do
     sudo env SOPS_AGE_KEY_FILE=/mnt/var/lib/homelab/age/keys.txt \
       sops -d "$f" >/dev/null
   done
   ```

   Do not print the decrypted output or keys.
6. Enroll the three YubiKeys for disk unlock before relying on them. On the
   new LUKS partition (identify it from `lsblk` on the target disk), repeat:

   ```sh
   sudo systemd-cryptenroll --fido2-device=auto --fido2-with-client-pin=yes /dev/disk/by-id/<the-new-luks-partition>
   ```

   Keep the passphrase keyslot; verify `systemd-cryptenroll --fido2-device=list`
   and record the keyslot count without printing any secret. If enrollment is
   deferred, boot with the passphrase first and enroll before enabling FIDO2
   unlock.
7. `sync`, unmount the backup and `/mnt`, then reboot from the laptop disk.

## First boot and Home Manager

1. Unlock with the passphrase (or an enrolled YubiKey), verify the three btrfs
   mounts (`findmnt -t btrfs`), and confirm sops-nix installed the user password
   hash (`systemctl status sops-install-secrets.service`). Greetd starts the
   Umbriel session for `smores`; `Ctrl+Alt+F2` reaches a TTY if the session
   fails.
2. Activate standalone Home Manager once (then its 15-minute
   `home-manager-auto-upgrade` timer follows `main`). The narrowed cutover
   archive does not include `~/Repos`, so clone the repo and check out the
   installed commit (`comin status --json` reports the installed `main`
   commit) on first boot, then build and run the pinned activation package;
   use `nix shell nixpkgs#git` because the minimal image has no system git:

   ```sh
   mkdir -p ~/Repos/github.com/smores56
   nix shell nixpkgs#git -c git clone https://github.com/smores56/homelab-nix.git \
     ~/Repos/github.com/smores56/homelab-nix
   cd ~/Repos/github.com/smores56/homelab-nix
   nix shell nixpkgs#git -c git checkout <installed-commit>
   nix shell nixpkgs#git -c nix build \
     .#homeConfigurations.smorespro.activationPackage
   ./result/activate
   ```

   From another checkout or with a matching Home Manager CLI:
   `nix run github:nix-community/home-manager -- switch --flake
   github:smores56/homelab-nix#smorespro`.
3. Verify the migrated OpenCode sessions: launch the nixpkgs OpenCode Desktop
   or CLI, confirm the old session list/projects and agent memory files are
   present, and check `~/.local/share/opencode/opencode.db` integrity. Home
   Manager supplies the repo's `opencode.json`/`AGENTS.md`/skills/plugins;
   preserve the restored credentials and user state under `~/.config/opencode`.
   The old self-updating OpenCode install is not carried over; if restoring
   other home state from an existing backup, remove
   `~/.local/opt/opencode-desktop`, its user desktop entry, old hicolor icons
   and old `ai.opencode.opencode` Flatpak data after confirming the nixpkgs
   package works.
4. Launch each nixpkgs app once, close it, then set it up or restore optional
   app state from existing backups (Krita, VLC, Fastmail; keep native state
   for Discord, Obsidian, 1Password, Zen, Steam and GIMP).
5. Verify Tailscale: if `/var/lib/tailscale` was restored, check
   `tailscale status`; otherwise join with `sudo tailscale up --ssh=false
   --operator=smores` and update the tailnet policy for the new address. Keep
   the laptop hostname `smorespro`. Verify the Noctalia Tailnet widget can use
   the operator grant.
6. Verify Warpgate root target: if SSH host keys were restored, the existing
   known-host entry still matches; otherwise update Warpgate's `smorespro`
   target and test the root shell. Verify sudo and polkit ask for one YubiKey
   touch, login asks for PIN+touch, and all three keys work.
7. Verify Syncthing device identity and pairing (GUI `http://127.0.0.1:8384`
   on loopback), with peers paused until the device ID matches; verify the
   Stremio service is active and loopback-only on 11470/12470; check audio,
   Bluetooth, Wi-Fi, fingerprint, suspend, zram and the docked DisplayPort
   probing and Umbriel/Noctalia behavior.
8. **Comin last:** the `deploy` module enables comin from first boot, and it
   no-ops while `origin/main` remains at the installed commit. Keep `main`
   frozen while verifying the cutover (or `sudo systemctl stop comin` and
   start it explicitly at the end). Enable `main-protection` before letting it
   follow `main`; confirm `comin status --json` and a first deployment/rollback
   only after the rest works.
9. Keep the cutover archive and existing backups on offline encrypted media;
   remove any plaintext staging copy from `/tmp` and the laptop.

## Rollback and way back

- A bad comin deployment: `sudo nixos-rebuild switch --rollback --profile-name
  comin --no-reexec` from a working boot, or the older generation if using the
  normal system profile. The hidden boot menu means a non-booting disk needs
  the live USB.
- Way back to the old system: restore the text/OpenCode cutover archive and the
  existing backups, then reinstall the old Fedora CoreOS image from the old
  `smores56/homelab` repo. No full laptop disk image was kept by decision.
