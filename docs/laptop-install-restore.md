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
- **Secure Boot:** the live laptop currently has Secure Boot enabled, while
  this configuration installs unsigned systemd-boot and an unsigned kernel.
  Disable Secure Boot in firmware before installing, or add signed boot (for
  example lanzaboote) as a separate change. A stock install will not boot with
  Secure Boot enabled.
- **Boot menu:** hidden with a zero timeout (`boot.loader.timeout = 0`). If the
  system stops booting, recover with a live USB or
  `nixos-rebuild --rollback` from a working generation.
- **Hostname:** stay `smorespro`; the `u2f_mappings` credential handles were
  registered with origin `pam://smorespro`.

## Before wiping anything

### Repo and secrets gates

- `nix build .#all-checks` is green and `main` has the laptop branch.
- `main-protection` is enabled and requires CI `check` before merge, because
  comin on the laptop follows `main`.
- The shared machine age recipient is in the `smorespro` creation rule in
  `.sops.yaml`. In a checkout containing that rule, with the admin age identity
  (`~/.config/sops/keys.age`) or a YubiKey available, re-encrypt the laptop
  secrets and commit the ciphertext:

  ```sh
  sops updatekeys secrets/smorespro.yaml
  git add secrets/smorespro.yaml
  git commit -m 'chore(secrets): re-encrypt laptop secrets for machine recipient'
  ```

  Confirm the file now has five recipient stanzas without printing any values:

  ```sh
  grep -c 'recipient: age1' secrets/smorespro.yaml
  ```

- Stage the shared machine age identity at `/var/lib/homelab/age/keys.txt`
  (`0400 root:root`) on the new root before first boot. Copy it from the old
  laptop root (`/var/lib/homelab/age/keys.txt`) into the backup and recovery
  kit, or from the recovery kit if it is not readable. A new identity will not
  decrypt `secrets/smorespro.yaml`, and sops-nix needs this key before the
  `smores` account can receive `/run/secrets-for-users/smores-password-hash` and
  comin can page.
- Confirm the three YubiKeys are available and remember their PINs. Check that
  `smortress` is still reachable and administrable from another machine/phone
  (Warpgate or direct key) before wiping the laptop.

### Carry-over backup

Back up to an independent encrypted disk. The backup contains plaintext keys,
Wi-Fi PSKs, app data and owner secrets: never commit it, print it or leave a
copy on the new system.

1. **Home and app data:**

   ```sh
   BACKUP=/path/to/mounted/backup
   sudo mkdir -p "$BACKUP/home" "$BACKUP/root"
   sudo rsync -aHAX --numeric-ids \
     --exclude='.cache/' \
     --exclude='.local/share/containers/' \
     --exclude='.local/share/flatpak/' \
     /var/home/smores/ "$BACKUP/home/"
   ```

   This includes `~/.config`, `~/.var/app`, `~/.local/share/Steam`, `~/Sync`,
   `~/.ssh`, `~/.config/sops` (`keys.age` and `fido2-identity.txt`),
   `~/.config/opencode`, `~/.config/noctalia`, and the rest of the home. Keep
   `~/Sync` consistent (or accept a snapshot; Syncthing can rescan).

2. **Root-owned identity, credentials and state** outside home:

   ```sh
   sudo tar -C / -cpf "$BACKUP/root/carry.tar" \
     etc/NetworkManager/system-connections \
     etc/ssh/ssh_host_* \
     var/lib/homelab/age/keys.txt \
     var/lib/tailscale \
     var/lib/state/syncthing/config \
     var/lib/state/syncthing/versions \
     var/lib/state/stremio \
     var/lib/fprint \
     var/lib/bluetooth
   ```

   | Item | Why carry it | Restore owner/mode |
   | --- | --- | --- |
   | `etc/NetworkManager/system-connections` | Wi-Fi and network profiles; not in home | `0600 root:root` files, directory owned by root |
   | `etc/ssh/ssh_host_*` | preserve laptop SSH identity so Warpgate's known host stays valid | private keys `0600 root:root`, public keys `0644 root:root` |
   | `var/lib/homelab/age/keys.txt` | sops-nix machine identity for `secrets/smorespro.yaml` | `0400 root:root`; `/var/lib/homelab` `0711` (old live was `0700`), `age` `0700` |
   | `var/lib/tailscale` | preserve the tailnet node identity and address; otherwise join fresh and update the ACL | `0700 root:root` |
   | `var/lib/state/syncthing/{config,versions}` | Syncthing device identity, pairing and version history | directory files `1000:1000`; `config`/`versions` `0750` (live `config` was `0700`; new tmpfiles sets `0750`), parent `root:root 0755` |
   | `var/lib/state/stremio` | Stremio server settings | `0750 1000:1000` |
   | `var/lib/fprint` | fingerprint enrollments (skip re-enrollment) | `0700 root:root` |
   | `var/lib/bluetooth` | Bluetooth pairings | `0700 root:root` |

   YubiKey U2F handles and the SOPS FIDO2 identity live in home
   (`~/.config/sops/fido2-identity.txt`) and in the committed
   `/etc/u2f_mappings`; keep both in the backup. Do not print them.

3. **Verify the backup** by listing the archive, checking a sample home file,
   checking `secrets/smorespro.yaml` recipient count and verifying the machine
   age key file is present without displaying it. Then unmount the backup disk.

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

1. Boot the prepared NixOS installer USB (keep it available as the rescue
   medium). Install with disko from the current `main` flake, either in the
   installer console with `nixos-install --flake <checkout>#smorespro`, or
   remotely with `nixos-anywhere --phases disko,install --flake
   <checkout>#smorespro` against the installer target (only the `disko,install`
   phases, so it does not reboot). Supply the new offline LUKS passphrase at
   the interactive `askPassword` prompt. Verify disko names only
   `nvme-XPG_MARS_970_PLUS_2Q02291QG22Y`.
2. **Do not reboot into the new system yet.** With the new root mounted at
   `/mnt`, restore before first boot:
   - Restore home (`rsync -aHAX --numeric-ids "$BACKUP/home/" /mnt/var/home/smores/`)
     and ensure `/mnt/var/home/smores` is `1000:1000` (`smores:smores`).
   - Extract the root carry archive with numeric ownership:
     `sudo tar -C /mnt -xpf "$BACKUP/root/carry.tar" --numeric-owner`.
   - Re-create the top-level directories and modes from the table above,
     especially `/mnt/var/lib/homelab` (`0711 root:root`), `age` (`0700`) and
     `keys.txt` (`0400`), `/mnt/var/lib/state` (`0755 root:root`),
     `/mnt/var/lib/state/syncthing` (`0755 root:root`) and its `config` and
     `versions` children (`0750 1000:1000`), `/mnt/var/lib/state/stremio`
     (`0750 1000:1000`), `/mnt/var/lib/fprint` and `/mnt/var/lib/bluetooth`
     (`0700 root:root`).
   - Ensure `/mnt/etc/NetworkManager/system-connections` files are `0600
     root:root` and `/mnt/etc/ssh/ssh_host_*` private keys are `0600
     root:root`.
   - Verify `secrets/smorespro.yaml` decrypts with the staged machine identity
     without printing values (`sudo env
     SOPS_AGE_KEY_FILE=/mnt/var/lib/homelab/age/keys.txt sops -d
     secrets/smorespro.yaml >/dev/null` from the checkout). Do not print the
     decrypted output or keys.
3. Enroll the three YubiKeys for disk unlock before relying on them. On the
   new LUKS partition (identify it from `lsblk` on the target disk), repeat:

   ```sh
   sudo systemd-cryptenroll --fido2-device=auto --fido2-with-client-pin=yes /dev/disk/by-id/<the-new-luks-partition>
   ```

   Keep the passphrase keyslot; verify `systemd-cryptenroll --fido2-device=list`
   and record the keyslot count without printing any secret. If enrollment is
   deferred, boot with the passphrase first and enroll before enabling FIDO2
   unlock.
4. `sync`, unmount the backup and `/mnt`, then reboot from the laptop disk.

## First boot and Home Manager

1. Unlock with the passphrase (or an enrolled YubiKey), verify the three btrfs
   mounts (`findmnt -t btrfs`), and confirm sops-nix installed the user password
   hash (`systemctl status sops-install-secrets.service`). Greetd starts the
   Umbriel session for `smores`; `Ctrl+Alt+F2` reaches a TTY if the session
   fails.
2. Activate standalone Home Manager once (then its 15-minute
   `home-manager-auto-upgrade` timer follows `main`). With the pinned checkout,
   build and run its activation package so the pinned Home Manager version is
   used:

   ```sh
   nix build ~/Repos/github.com/smores56/homelab-nix#homeConfigurations.smorespro.activationPackage
   ./result/activate
   ```

   From another checkout or with a matching Home Manager CLI:
   `nix run github:nix-community/home-manager -- switch --flake
   github:smores56/homelab-nix#smorespro`.
3. Launch each nixpkgs app once, close it, then migrate only the missing state
   from the backed-up Flatpak profiles:
   - Keep native `~/.config/discord`, `~/.config/obsidian`,
     `~/.config/1Password`, `~/.config/zen`, `~/.config/GIMP` and
     `~/.local/share/Steam`; they are newer or larger than the Flatpak copies.
     Verify Obsidian's vault points at `~/Sync/notes` and Zen still loads the
     forced 1Password extension.
   - Copy Krita's `kritarc`/`kritadisplayrc` and `data/krita` into
     `~/.config` and `~/.local/share/krita`.
   - Copy VLC's `vlcrc`, `vlc-qt-interface.conf` and `ml.xspf` into
     `~/.config/vlc` and `~/.local/share/vlc`.
   - Launch `fastmail` once to create its Electron profile directory, close it,
     then copy the missing profile files (cookies, storage, preferences,
     `environment-config.json`, no caches) from the backed-up
     `~/.var/app/com.fastmail.Fastmail/config/com.fastmail.Fastmail/`. Verify
     the mailto/calendar/webcal handlers after login.
   - Nothing to migrate for Transmission, MuseScore or Evince/Papers; drop
     Bazaar and the Flatpak runtime.
   - Remove the old self-updating OpenCode desktop install from the restored
     home after confirming the nixpkgs package works:
     `rm -rf ~/.local/opt/opencode-desktop`,
     `rm -f ~/.local/share/applications/ai.opencode.desktop.desktop`, and any
     old `ai.opencode.desktop` files under `~/.local/share/icons/hicolor`.
     Remove the old `ai.opencode.opencode` Flatpak data after the new
     `opencode-desktop` opens; keep `~/.config/opencode`,
     `~/.config/ai.opencode.desktop` and agent state.
4. Verify Tailscale: if `/var/lib/tailscale` was restored, check
   `tailscale status`; otherwise join with `sudo tailscale up --ssh=false
   --operator=smores` and update the tailnet policy for the new address. Keep
   the laptop hostname `smorespro`. Verify the Noctalia Tailnet widget can use
   the operator grant.
5. Verify Warpgate/Warpgate root target: if SSH host keys were restored, the
   existing known-host entry still matches; otherwise update Warpgate's
   `smorespro` target and test the root shell. Verify sudo and polkit ask for
   one YubiKey touch, login asks for PIN+touch, and all three keys work.
6. Verify Syncthing device identity and pairing (GUI `http://127.0.0.1:8384`
   on loopback), with peers paused until the device ID matches; verify the
   Stremio service is active and loopback-only on 11470/12470; check audio,
   Bluetooth, Wi-Fi, fingerprint, suspend, zram and the docked DisplayPort
   probing and Umbriel/Noctalia behavior.
7. **Comin last:** the `deploy` module enables comin from first boot, and it
   no-ops while `origin/main` remains at the installed commit. Keep `main`
   frozen while verifying the cutover (or `sudo systemctl stop comin` and
   start it explicitly at the end). Enable `main-protection` before letting it
   follow `main`; confirm `comin status --json` and a first deployment/rollback
   only after the rest works.
8. Remove the temporary backup copy of secrets/app data from the independent
   disk (or keep it in the documented offline home/config backup with the
   accepted no-full-disk-image risk).

## Rollback and way back

- A bad comin deployment: `sudo nixos-rebuild switch --rollback --profile-name
  comin --no-reexec` from a working boot, or the older generation if using the
  normal system profile. The hidden boot menu means a non-booting disk needs
  the live USB.
- Way back to the old system: restore `/var/home/smores` and configs from the
  independent backup and reinstall the old Fedora CoreOS image from the old
  `smores56/homelab` repo. No full laptop disk image was kept by decision.
