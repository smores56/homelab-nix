{ inputs, config, lib, ... }:
let
  system = "x86_64-linux";
  desktopSystem = inputs.nixpkgs.lib.nixosSystem {
    inherit system;
    modules = [
      config.flake.modules.nixos.base
      config.flake.modules.nixos.desktop
      {
        networking.hostName = "smorespro";
        homelab.base = {
          ssh.allowUsers = [ "root" ];
          sudo.useRssh = false;
          tailscale.operator = "smores";
        };
      }
    ];
  };
  desktop = desktopSystem.config;
  home = inputs.self.homeConfigurations.smorespro;
  homeCfg = home.config;
in
{
  perSystem = { pkgs, ... }:
    let
      dpEdid = pkgs.callPackage ../../packages/dp-edid-reprobe/package.nix { };
      nativeManifest = pkgs.writeText "com.1password.1password.json"
        homeCfg.home.file.".mozilla/native-messaging-hosts/com.1password.1password.json".text;
      zenPackages = builtins.filter (p: lib.getName p == "zen-beta") desktop.environment.systemPackages;
  opencodeDesktop = lib.findFirst (p: lib.getName p == "opencode-desktop") null desktop.environment.systemPackages;
      desktopHelpers = {
        layout = homeCfg.home.file.".local/bin/umbriel-layout".source;
        move = homeCfg.home.file.".local/bin/umbriel-move".source;
        runOrRaise = homeCfg.home.file.".local/bin/umbriel-run-or-raise".source;
        focusOrTab = homeCfg.home.file.".local/bin/umbriel-focus-or-tab".source;
        caffeine = homeCfg.home.file.".local/bin/caffeine-toggle".source;
        wallpapers = homeCfg.home.file.".local/bin/wallpapers".source;
      };

      require = cond: message: if cond then null else message;
      desktopErrors = lib.filter (x: x != null) [
        (require (lib.all (a: a.assertion) desktop.assertions)
          "desktop NixOS assertions failed")
        (require desktop.programs.umbriel.enable "Umbriel is not enabled")
        (require desktop.programs.noctalia.enable "Noctalia is not enabled")
        (require desktop.programs.noctalia.recommendedServices.enable "Noctalia recommended services are not enabled")
        (require (!desktop.programs.noctalia.systemd.enable) "Noctalia must be started by Umbriel autostart, not a duplicate systemd service")
        (require (desktop.services.greetd.enable && desktop.services.greetd.settings.initial_session.user == "smores" && desktop.services.greetd.settings.default_session.user == "smores") "greetd autologin is not configured for smores")
        (require (lib.hasInfix "start-umbriel" desktop.services.greetd.settings.initial_session.command) "greetd does not launch Umbriel")
        (require (desktop.boot.plymouth.enable && desktop.boot.plymouth.theme == "bgrt") "Plymouth bgrt splash is not configured")
        (require (desktop.boot.loader.timeout == 0) "boot menu timeout is not zero")
        (require (desktop.time.timeZone == "America/New_York") "laptop timezone is not America/New_York")
        (require (desktop.xdg.portal.enable && desktop.xdg.portal.config.common.default == "umbriel;gtk" && desktop.xdg.portal.config.common."org.freedesktop.impl.portal.FileChooser" == "luciole;gtk") "portal configuration does not match umbriel/gtk plus luciole FileChooser")
        (require (lib.any (p: lib.getName p == "luciole") desktop.xdg.portal.extraPortals) "luciole is not an extra portal")
        (require (desktop.programs._1password-gui.enable && desktop.programs._1password.enable) "1Password CLI/GUI are not enabled")
        (require (opencodeDesktop != null
          && desktop.programs.nix-ld.enable
          && lib.all (p: lib.elem p desktop.programs.nix-ld.libraries) opencodeDesktop.passthru.nixLdLibraries) "nix-ld is not configured for OpenCode Desktop runtime engines")
        (require (desktop.programs._1password-gui.polkitPolicyOwners == [ "smores" ]) "1Password polkit policy owners are wrong")
        (require (desktop.programs._1password-gui.customAllowedBrowsers == [ "zen" "zen-bin" "zen-beta" ]) "1Password custom browser allowlist is wrong")
        (require (desktop.users.groups.onepassword.gid == 1500 && desktop.users.groups.onepassword-mcp.gid == 1501) "1Password helper group GIDs are wrong")
        (require (desktop.security.wrappers ? "1password-mcp"
          && desktop.security.wrappers."1password-mcp".source == "${desktop.programs._1password-gui.package}/share/1password/1password-mcp"
          && desktop.security.wrappers."1password-mcp".group == "onepassword-mcp"
          && desktop.security.wrappers."1password-mcp".setgid) "1Password MCP setgid wrapper is missing")
        (require (lib.any (p: lib.getName p == "onepassword-mcp-alias") desktop.environment.systemPackages) "1Password MCP PATH alias is missing")
        (require (desktop.programs.steam.enable && !desktop.programs.steam.remotePlay.openFirewall && !desktop.programs.steam.dedicatedServer.openFirewall && !desktop.programs.steam.localNetworkGameTransfers.openFirewall) "Steam module or firewall defaults are wrong")
        (require (desktop.programs.yubikey-manager.enable) "yubikey-manager is not enabled")
        (require (!desktop.services.pcscd.enable) "pcscd must stay off so libfido2 only enumerates the HID FIDO transport")
        (require (desktop.services.fprintd.enable && !desktop.services.fprintd.enablePam) "fprintd must be enabled without global PAM integration")
        (require (desktop.services.pipewire.enable && desktop.services.pipewire.pulse.enable && desktop.services.pipewire.alsa.enable) "PipeWire is not enabled")
        (require (desktop.networking.networkmanager.enable && desktop.networking.networkmanager.dns == "systemd-resolved" && desktop.services.resolved.enable) "NetworkManager/systemd-resolved are not configured")
        (require (desktop.hardware.bluetooth.enable && desktop.hardware.graphics.enable) "Bluetooth or graphics hardware support is missing")
        (require (desktop.services.power-profiles-daemon.enable && desktop.services.thermald.enable && desktop.services.upower.enable && desktop.services.udisks2.enable && desktop.services.fwupd.enable && desktop.services.gvfs.enable && desktop.zramSwap.enable) "a laptop platform service is disabled")
        (require (desktop.security.pam.u2f.enable == false) "global pam_u2f must stay disabled")
        (require (desktop.security.pam.services.sshd.u2f.enable == false) "pam_u2f leaked into sshd")
        (require (desktop.security.pam.services.login.u2f.enable && desktop.security.pam.services.sudo.u2f.enable && desktop.security.pam.services.polkit-1.u2f.enable) "per-service pam_u2f is not enabled")
        (require (desktop.security.pam.services.sudo.rules.auth ? faillock_authfail && desktop.security.pam.services.sudo.rules.auth ? faillock_authsucc) "sudo faillock rules are missing")
        (require (desktop.systemd.services."polkit-agent-helper@".serviceConfig.PrivateDevices == false && desktop.systemd.services."polkit-agent-helper@".serviceConfig.ProtectHome == "read-only") "polkit helper u2f sandbox relaxation is missing")
        (require (desktop.environment.etc."u2f_mappings".mode == "0644") "u2f_mappings mode is not 0644")
        (require (builtins.length zenPackages == 1) "Zen is not installed exactly once")
        (require (desktop.systemd.services ? stremio
          && desktop.systemd.services.stremio.environment.CASTING_DISABLED == "1"
          && desktop.systemd.services.stremio.environment.APP_PATH == "/var/lib/state/stremio"
          && desktop.systemd.services.stremio.environment.HOME == "/var/lib/state/stremio"
          && lib.hasInfix "/share/stremio-service/ffmpeg" "${desktop.systemd.services.stremio.environment.FFMPEG_BIN}"
          && lib.hasInfix "/share/stremio-service/ffprobe" "${desktop.systemd.services.stremio.environment.FFPROBE_BIN}") "Stremio service environment is wrong")
        (require (desktop.systemd.services ? stremio
          && lib.hasInfix "/share/stremio-service/server.js" desktop.systemd.services.stremio.serviceConfig.ExecStart
          && lib.hasInfix "/share/stremio-service/stremio-runtime" desktop.systemd.services.stremio.serviceConfig.ExecStart
          && desktop.systemd.services.stremio.serviceConfig.Restart == "always"
          && desktop.systemd.services.stremio.serviceConfig.TimeoutStartSec == 120
          && lib.any (p: lib.getName p == "procps") desktop.systemd.services.stremio.path
          && desktop.systemd.services.stremio.serviceConfig.DeviceAllow == [ "char-drm rw" ]
          && desktop.systemd.services.stremio.serviceConfig.ReadWritePaths == [ "/var/lib/state/stremio" ]) "Stremio unit definition is wrong")
        (require (lib.hasInfix "tcp dport { 11470, 12470 } drop" desktop.networking.firewall.extraInputRules) "Stremio loopback-only firewall rule is missing")
        (require (lib.any (r: lib.hasPrefix "d /var/lib/state/stremio 0750 1000 1000" r) desktop.systemd.tmpfiles.rules) "Stremio state tmpfiles rule is missing")
        (require (desktop.systemd.services.stremio.wantedBy == [ "multi-user.target" ]) "Stremio service is not enabled at boot")
        (require (lib.all (name: lib.any (p: lib.getName p == name) desktop.environment.systemPackages) [
          "discord"
          "evince"
          "fastmail-desktop"
          "gimp"
          "gnome-keyring"
          "krita"
          "luciole"
          "musescore"
          "obsidian"
          "opencode-desktop"
          "transmission"
          "vlc"
        ]) "a desktop system package is missing")
      ];
      homeErrors = lib.filter (x: x != null) [
        (require (lib.all (a: a.assertion) homeCfg.assertions) "home-manager assertions failed")
        (require (homeCfg.gtk.theme.name == "adw-gtk3-dark") "GTK theme is not adw-gtk3-dark")
        (require (homeCfg.gtk.iconTheme.name == "rose-pine-moon") "GTK icon theme is not rose-pine-moon")
        (require (homeCfg.home.pointerCursor.enable && homeCfg.home.pointerCursor.name == "BreezeX-RosePine-Linux") "cursor theme is wrong")
        (require homeCfg.programs.noctalia.enable "HM Noctalia is not enabled")
        (require (builtins.hasAttr "umbriel/config.toml" homeCfg.xdg.configFile && builtins.hasAttr "noctalia/config.toml" homeCfg.xdg.configFile && builtins.hasAttr "noctalia/avatar.png" homeCfg.xdg.configFile) "Umbriel/Noctalia config files are missing")
        (require (homeCfg.xdg.mimeApps.enable && lib.toList homeCfg.xdg.mimeApps.defaultApplications."inode/directory" == [ "dev.noctalia.luciole.desktop" ]) "MIME defaults are wrong")
        (require (homeCfg.xdg.desktopEntries ? "com.fastmail.Fastmail" && homeCfg.xdg.desktopEntries ? "dev.zellij.Zellij") "desktop entries are missing")
        (require (homeCfg.xdg.userDirs.enable && homeCfg.xdg.userDirs.extraConfig.REPOS == "/var/home/smores/Repos" && homeCfg.xdg.userDirs.extraConfig.SYNC == "/var/home/smores/Sync") "XDG user dirs are wrong")
        (require (homeCfg.systemd.user.timers.wallpapers.Timer.OnCalendar == "*-*-* 04:20:00" && homeCfg.systemd.user.services.wallpapers.Service.Type == "oneshot") "wallpaper timer/service is wrong")
        (require (lib.any (s: lib.hasSuffix "/bin/yubikey-touch-detector --notify" s) (lib.toList homeCfg.systemd.user.services.yubikey-touch-detector.Service.ExecStart)) "YubiKey touch detector service changed")
        (require (builtins.all (name: builtins.hasAttr name homeCfg.home.file) [ ".local/bin/umbriel-layout" ".local/bin/umbriel-move" ".local/bin/umbriel-run-or-raise" ".local/bin/umbriel-focus-or-tab" ".local/bin/caffeine-toggle" ".local/bin/wallpapers" ".local/bin/add-sudo-credential" ]) "a desktop helper is missing from home.file")
        (require (homeCfg.systemd.user.services ? ssh-agent
          && lib.hasInfix "ssh-agent -D -a %h/.ssh/agent.sock" (toString homeCfg.systemd.user.services.ssh-agent.Service.ExecStart)
          && lib.hasInfix "add-sudo-credential" (toString homeCfg.systemd.user.services.ssh-agent.Service.ExecStartPost)) "SSH agent service is not configured for the sudo tap")
        (require (homeCfg.home.file ? ".mozilla/native-messaging-hosts/com.1password.1password.json") "1Password native messaging manifest is missing")
      ];
    in {
      checks.desktop-modules-eval =
        if desktopErrors != [ ] then
          throw "desktop-modules-eval: ${lib.concatStringsSep "; " desktopErrors}"
        else if homeErrors != [ ] then
          throw "desktop-modules-eval: ${lib.concatStringsSep "; " homeErrors}"
        else
          pkgs.runCommand "check-desktop-modules-eval" { } ''
            touch $out
          '';

      checks.desktop-pam-policy = pkgs.runCommand "check-desktop-pam-policy"
        {
          nativeBuildInputs = [
            pkgs.coreutils
            pkgs.gnugrep
          ];
        }
        ''
          set -eu
          login=${desktop.environment.etc."pam.d/login".source}
          sudo=${desktop.environment.etc."pam.d/sudo".source}
          polkit=${desktop.environment.etc."pam.d/polkit-1".source}
          sshd=${desktop.environment.etc."pam.d/sshd".source}
          mapping=${desktop.environment.etc."u2f_mappings".source}

          grep -qE '^auth sufficient .*pam_u2f\.so authfile=/etc/u2f_mappings cue pinverification=1 userpresence=1' "$login"
          ! grep -q 'pam_u2f' "$sshd"
          test "$(grep -n 'pam_u2f\.so' "$login" | head -n1 | cut -d: -f1)" -lt "$(grep -nE '^auth .*pam_unix\.so' "$login" | head -n1 | cut -d: -f1)"

          grep -qE '^auth required .*pam_faillock\.so preauth deny=5 unlock_time=300' "$sudo"
          grep -qE '^auth \[success=2 default=ignore\] .*pam_u2f\.so authfile=/etc/u2f_mappings cue pinverification=0 userpresence=1' "$sudo"
          grep -qE '^auth \[success=1 default=ignore\] .*pam_unix\.so' "$sudo"
          grep -qE '^auth \[default=die\] .*pam_faillock\.so authfail deny=5 unlock_time=300' "$sudo"
          grep -qE '^auth sufficient .*pam_faillock\.so authsucc deny=5 unlock_time=300' "$sudo"
          test "$(grep -n 'pam_u2f\.so' "$sudo" | head -n1 | cut -d: -f1)" -lt "$(grep -nE '^auth \[success=1 default=ignore\].*pam_unix\.so' "$sudo" | cut -d: -f1)"
          ! grep -q 'pam_rssh' "$sudo"

          grep -qE '^auth sufficient .*pam_u2f\.so authfile=/etc/u2f_mappings cue pinverification=0 userpresence=1' "$polkit"
          test "$(grep -n 'pam_u2f\.so' "$polkit" | head -n1 | cut -d: -f1)" -lt "$(grep -nE '^auth sufficient .*pam_unix\.so' "$polkit" | head -n1 | cut -d: -f1)"

          grep -q '^smores:' "$mapping"
          ! grep -qi 'PRIVATE KEY' "$mapping"
          touch $out
        '';

      checks.desktop-units = pkgs.runCommand "check-desktop-units"
        {
          nativeBuildInputs = [
            pkgs.coreutils
            pkgs.gnugrep
          ];
        }
        ''
          set -eu
          greetd=${desktop.systemd.units."greetd.service".unit}/greetd.service
          probe=${desktop.systemd.units."dp-edid-reprobe.service".unit}/dp-edid-reprobe.service
          plymouth=${desktop.systemd.units."plymouth-quit.service".unit}/plymouth-quit.service
          portal=${desktop.environment.etc."xdg/xdg-desktop-portal/portals.conf".source}

          grep -q 'Wants=.*dp-edid-reprobe.service' "$greetd"
          grep -q 'After=.*dp-edid-reprobe.service' "$greetd"
          grep -q 'Before=greetd.service' "$probe"
          grep -q 'WantedBy=graphical.target' "$probe"
          grep -q 'Type=oneshot' "$probe"
          grep -q 'TimeoutStartSec=30' "$probe"
          grep -q 'ExecStart=.*/bin/dp-edid-reprobe' "$probe"

          grep -q 'ExecStart=.*plymouth quit --retain-splash' "$plymouth"

          grep -q '^\[preferred\]$' "$portal"
          grep -q '^default=umbriel;gtk$' "$portal"
          grep -q '^org.freedesktop.impl.portal.FileChooser=luciole;gtk$' "$portal"
          touch $out
        '';

      checks.desktop-zen-policies = pkgs.runCommand "check-desktop-zen-policies"
        {
          nativeBuildInputs = [ pkgs.gnugrep ];
          zen = builtins.head zenPackages;
        }
        ''
          set -eu
          for file in "$zen"/lib/zen-bin-*/distribution/policies.json; do
            grep -q '"installation_mode":"force_installed"' "$file"
            grep -q '1password-x-password-manager' "$file"
            grep -q 'p11-kit-trust.so' "$file"
          done
          touch $out
        '';

      checks.desktop-home-files = pkgs.runCommand "check-desktop-home-files"
        {
          nativeBuildInputs = [
            pkgs.coreutils
            pkgs.gnugrep
          ];
        }
        ''
          set -eu
          mime=${homeCfg.xdg.configFile."mimeapps.list".source}
          umbriel=${homeCfg.xdg.configFile."umbriel/config.toml".source}
          noctalia=${homeCfg.xdg.configFile."noctalia/config.toml".source}
          gtk3=${homeCfg.xdg.configFile."gtk-3.0/gtk.css".source}
          gtk4=${homeCfg.xdg.configFile."gtk-4.0/gtk.css".source}

          grep -q '^inode/directory=dev.noctalia.luciole.desktop$' "$mime"
          grep -q '^x-scheme-handler/https=zen-beta.desktop$' "$mime"
          grep -q '^x-scheme-handler/mailto=com.fastmail.Fastmail.desktop$' "$mime"
          grep -q '^application/pdf=org.gnome.Evince.desktop$' "$mime"
          grep -q '^text/calendar=com.fastmail.Fastmail.desktop$' "$mime"

          grep -q 'autostart = \["noctalia"\]' "$umbriel"
          grep -q 'spawn 1password --quick-access' "$umbriel"
          grep -q 'spawn caffeine-toggle' "$umbriel"
          grep -q 'spawn umbriel-focus-or-tab left' "$umbriel"
          grep -q 'mode = "5120x2160@100"' "$umbriel"
          grep -q 'lid_close = "umbriel msg output-disable eDP-1"' "$umbriel"
          ! grep -q '/usr/bin/1password' "$umbriel"

          grep -q 'telemetry_enabled = false' "$noctalia"
          grep -q 'fingerprint = true' "$noctalia"
          grep -q 'server_url = "https://caldav.fastmail.com/dav/"' "$noctalia"
          grep -q 'password_file = "~/.config/noctalia/fastmail-caldav-password"' "$noctalia"
          ! grep -qE '^[[:space:]]*password[[:space:]]*=' "$noctalia"

          grep -q '@import url("noctalia.css")' "$gtk3"
          grep -q '@import url("noctalia.css")' "$gtk4"

          grep -q '"path":"/run/wrappers/bin/1Password-BrowserSupport"' ${nativeManifest}
          grep -q '"allowed_extensions":\["{d634138d-c276-4fc8-924b-40a0ea21d284}"\]' ${nativeManifest}
          touch $out
        '';

      checks.desktop-dp-edid = pkgs.runCommand "check-desktop-dp-edid" { } ''
        test -x ${dpEdid}/bin/dp-edid-reprobe
        touch $out
      '';

      checks.desktop-helpers = pkgs.runCommand "check-desktop-helpers"
        {
          nativeBuildInputs = [
            pkgs.coreutils
            pkgs.diffutils
            pkgs.gnugrep
            pkgs.jq
          ];
        }
        ''
          set -eu
          export HOME="$TMPDIR/home"
          export XDG_STATE_HOME="$TMPDIR/state"
          mkdir -p "$HOME" "$XDG_STATE_HOME" "$TMPDIR/bin"

          # wallpapers: mirror when both marked folders are listed...
          cat > "$TMPDIR/rclone" <<'EOF'
          #!/bin/sh
          printf '%s\n' "$*" >> "$LOG"
          case "$1" in
            lsf) printf 'Standard/\nUltrawide/\n' ;;
            sync) mkdir -p "$3/Standard" ;;
          esac
          EOF
          chmod +x "$TMPDIR/rclone"
          LOG="$TMPDIR/rclone.log" WALLPAPERS_DEST="$TMPDIR/wallpapers" WALLPAPERS_RCLONE="$TMPDIR/rclone" \
            ${desktopHelpers.wallpapers} sync
          grep -q "^lsf :http,url='https://wallpapers.sammohr.dev/':" "$TMPDIR/rclone.log"
          grep -q "^sync :http,url='https://wallpapers.sammohr.dev/':" "$TMPDIR/rclone.log"
          test -d "$TMPDIR/wallpapers/Standard"
          test ! -e "$XDG_STATE_HOME/wallpapers/lock.d"

          # ...and refuse a source missing an aspect folder without syncing.
          rm -f "$TMPDIR/rclone.log"
          cat > "$TMPDIR/rclone-bad" <<'EOF'
          #!/bin/sh
          printf '%s\n' "$*" >> "$LOG"
          [ "$1" = lsf ] && printf 'Standard/\n'
          EOF
          chmod +x "$TMPDIR/rclone-bad"
          if LOG="$TMPDIR/rclone-bad.log" WALLPAPERS_DEST="$TMPDIR/wallpapers" WALLPAPERS_RCLONE="$TMPDIR/rclone-bad" \
            ${desktopHelpers.wallpapers} sync; then
            echo 'wallpapers accepted a partial source' >&2
            exit 1
          fi
          ! grep -q '^sync ' "$TMPDIR/rclone-bad.log"

          # caffeine-toggle calls Noctalia then zjstatus rerun.
          cat > "$TMPDIR/noctalia" <<'EOF'
          #!/bin/sh
          printf 'noctalia %s\n' "$*" >> "$LOG"
          EOF
          cat > "$TMPDIR/zellij" <<'EOF'
          #!/bin/sh
          printf 'zellij %s\n' "$*" >> "$LOG"
          EOF
          chmod +x "$TMPDIR/noctalia" "$TMPDIR/zellij"
          LOG="$TMPDIR/caffeine.log" NOCTALIA_BIN="$TMPDIR/noctalia" ZELLIJ_BIN="$TMPDIR/zellij" \
            ${desktopHelpers.caffeine}
          cat > "$TMPDIR/expected" <<'EOF'
          noctalia msg caffeine-toggle
          zellij --session main pipe -- zjstatus::rerun::command_caffeine
          EOF
          diff -u "$TMPDIR/expected" "$TMPDIR/caffeine.log"

          # helpers are executable and the C++ helper rejects bad usage.
          test -x ${desktopHelpers.layout}
          test -x ${desktopHelpers.move}
          test -x ${desktopHelpers.runOrRaise}
          if ${desktopHelpers.focusOrTab} bogus 2>/dev/null; then
            echo 'umbriel-focus-or-tab accepted bad arguments' >&2
            exit 1
          fi
          touch $out
        '';
    };
}
