{ ... }:
{
  # Laptop desktop home configuration: Umbriel/Noctalia, theme/icons/cursor,
  # XDG defaults, desktop entries, helpers and the wallpaper timer. NixOS host
  # pieces (greetd, portals, PAM, services and system packages) live under
  # modules/desktop and are composed by the laptop host.
  flake.modules.homeManager.desktopLinux =
    { config, lib, pkgs, ... }:
    let
      inherit (lib) escapeShellArg optionalString;
      home = config.home.homeDirectory;

      umbrielLayout = pkgs.writeShellApplication {
        name = "umbriel-layout";
        runtimeInputs = with pkgs; [
          coreutils
          gtk3
          gnused
          jq
          umbriel
          xdg-utils
        ];
        text = builtins.readFile ../desktop/files/helpers/umbriel-layout.sh;
      };

      umbrielMove = pkgs.writeShellApplication {
        name = "umbriel-move";
        runtimeInputs = with pkgs; [
          coreutils
          jq
          umbriel
        ];
        text = builtins.readFile ../desktop/files/helpers/umbriel-move.sh;
      };

      umbrielRunOrRaise = pkgs.writeShellApplication {
        name = "umbriel-run-or-raise";
        runtimeInputs = with pkgs; [
          coreutils
          gnused
          gtk3
          jq
          umbriel
          xdg-utils
        ];
        text = builtins.readFile ../desktop/files/helpers/umbriel-run-or-raise.sh;
      };

      umbrielFocusOrTab = pkgs.callPackage ../../packages/umbriel-focus-or-tab/package.nix { };

      caffeineToggle = pkgs.writeShellApplication {
        name = "caffeine-toggle";
        runtimeInputs = with pkgs; [
          coreutils
          noctalia
          zellij
        ];
        text = builtins.readFile ../desktop/files/helpers/caffeine-toggle.sh;
      };

      wallpapers = pkgs.writeShellApplication {
        name = "wallpapers";
        runtimeInputs = with pkgs; [
          coreutils
          gnugrep
          rclone
        ];
        text = builtins.readFile ../desktop/files/helpers/wallpapers.sh;
      };

      addSudoCredential = pkgs.writeShellApplication {
        name = "add-sudo-credential";
        runtimeInputs = with pkgs; [
          coreutils
          openssh
        ];
        text = builtins.readFile ../desktop/files/helpers/add-sudo-credential.sh;
      };

      managedBookmarkUris = [
        "file://${home}"
        "trash:///"
        "file://${home}/Documents"
        "file://${home}/Downloads"
        "file://${home}/Pictures"
        "file://${home}/Repos"
        "file://${home}/Sync"
      ];
      bookmarkUrisPattern = lib.concatStringsSep "|" (map (u: "\"${u}\"") managedBookmarkUris);

    in
    {
      home.packages = [
        pkgs.gtrash
        pkgs.rclone
        pkgs.yubikey-touch-detector
      ];

      programs.fish.shellAbbrs = {
        ct = "gtrash find --rm --force";
        td = "tuxedo ~/Sync/todos/todo.txt";
      };

      programs.ghostty = {
        package = pkgs.ghostty;
        systemd.enable = true;
      };

      programs.noctalia = {
        enable = true;
        settings = builtins.readFile ../desktop/files/noctalia/config.toml;
      };

      xdg.configFile."noctalia/avatar.png".source =
        ../desktop/files/noctalia/avatar.png;
      xdg.configFile."umbriel/config.toml".source =
        ../desktop/files/umbriel/config.toml;

      gtk = {
        enable = true;
        theme = {
          name = "adw-gtk3-dark";
          package = pkgs.adw-gtk3;
        };
        iconTheme = {
          name = "rose-pine-moon";
          package = pkgs.rose-pine-icon-theme;
        };
        colorScheme = "dark";
        gtk3.extraCss = ''
          @import url("noctalia.css");
        '';
        gtk4.extraCss = ''
          @import url("noctalia.css");
        '';
      };

      home.pointerCursor = {
        enable = true;
        package = pkgs.rose-pine-cursor;
        name = "BreezeX-RosePine-Linux";
        size = 24;
        gtk.enable = true;
      };

      services.gnome-keyring.enable = true;

      xdg.userDirs = {
        enable = true;
        desktop = null;
        documents = "${home}/Documents";
        download = "${home}/Downloads";
        music = null;
        pictures = "${home}/Pictures";
        projects = null;
        publicShare = null;
        templates = null;
        videos = null;
        extraConfig = {
          REPOS = "${home}/Repos";
          SYNC = "${home}/Sync";
        };
        createDirectories = true;
      };

      xdg.mimeApps = {
        enable = true;
        defaultApplications = {
          "inode/directory" = "dev.noctalia.luciole.desktop";
          "text/html" = "zen-beta.desktop";
          "x-scheme-handler/http" = "zen-beta.desktop";
          "x-scheme-handler/https" = "zen-beta.desktop";
          "x-scheme-handler/about" = "zen-beta.desktop";
          "application/x-terminal-emulator" = "com.mitchellh.ghostty.desktop";
          "x-scheme-handler/terminal" = "com.mitchellh.ghostty.desktop";
          "x-scheme-handler/mailto" = "com.fastmail.Fastmail.desktop";
          "text/calendar" = "com.fastmail.Fastmail.desktop";
          "x-scheme-handler/webcal" = "com.fastmail.Fastmail.desktop";
          "x-scheme-handler/opencode" = "ai.opencode.desktop.desktop";
          "x-scheme-handler/obsidian" = "md.obsidian.Obsidian.desktop";
          "image/x-xcf" = "org.gimp.GIMP.desktop";
          "application/pdf" = "org.gnome.Evince.desktop";
        };
      };

      xdg.desktopEntries = {
        "dev.zellij.Zellij" = {
          name = "Zellij";
          genericName = "Terminal";
          comment = "Terminal workspace";
          exec = "zellij-terminal main";
          icon = "utilities-terminal";
          terminal = false;
          startupNotify = true;
          noDisplay = true;
          categories = [
            "System"
            "TerminalEmulator"
          ];
          mimeType = [
            "application/x-terminal-emulator"
            "x-scheme-handler/terminal"
          ];
          settings = {
            StartupWMClass = "dev.zellij.Zellij";
            "X-TerminalArgExec" = "-e";
          };
        };
        "com.fastmail.Fastmail" = {
          name = "Fastmail";
          comment = "Email and calendar made better";
          exec = "fastmail %U";
          icon = "fastmail";
          terminal = false;
          categories = [
            "Network"
            "Email"
          ];
          mimeType = [
            "x-scheme-handler/mailto"
            "x-scheme-handler/fastmail"
            "text/calendar"
            "x-scheme-handler/webcal"
          ];
          settings = {
            StartupWMClass = "com.fastmail.Fastmail";
            TryExec = "fastmail";
          };
        };
      };

      home.file = {
        ".local/bin/umbriel-layout".source = "${umbrielLayout}/bin/umbriel-layout";
        ".local/bin/umbriel-layout".executable = true;
        ".local/bin/umbriel-move".source = "${umbrielMove}/bin/umbriel-move";
        ".local/bin/umbriel-move".executable = true;
        ".local/bin/umbriel-run-or-raise".source =
          "${umbrielRunOrRaise}/bin/umbriel-run-or-raise";
        ".local/bin/umbriel-run-or-raise".executable = true;
        ".local/bin/umbriel-focus-or-tab".source =
          "${umbrielFocusOrTab}/bin/umbriel-focus-or-tab";
        ".local/bin/umbriel-focus-or-tab".executable = true;
        ".local/bin/caffeine-toggle".source =
          "${caffeineToggle}/bin/caffeine-toggle";
        ".local/bin/caffeine-toggle".executable = true;
        ".local/bin/wallpapers".source = "${wallpapers}/bin/wallpapers";
        ".local/bin/wallpapers".executable = true;
        ".local/bin/add-sudo-credential".source =
          "${addSudoCredential}/bin/add-sudo-credential";
        ".local/bin/add-sudo-credential".executable = true;
        ".mozilla/native-messaging-hosts/com.1password.1password.json".text =
          builtins.toJSON {
            name = "com.1password.1password";
            description = "1Password Browser Support";
            path = "/run/wrappers/bin/1Password-BrowserSupport";
            type = "stdio";
            allowed_extensions = [ "{d634138d-c276-4fc8-924b-40a0ea21d284}" ];
          };
      };

      home.activation.desktopDirs = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run mkdir -p ${escapeShellArg "${home}/Sync"} \
          ${escapeShellArg "${home}/.local/share/opencode"} \
          ${escapeShellArg "${home}/.local/state/opencode"} \
          ${escapeShellArg "${home}/.cache/opencode"} \
          ${escapeShellArg "${config.xdg.configHome}/gtk-3.0"}
        run chmod 0700 ${escapeShellArg "${home}/Sync"} \
          ${escapeShellArg "${home}/.local/share/opencode"} \
          ${escapeShellArg "${home}/.local/state/opencode"} \
          ${escapeShellArg "${home}/.cache/opencode"}

        bookmarks=${escapeShellArg "${config.xdg.configHome}/gtk-3.0/bookmarks"}
        if [ ! -L "$bookmarks" ] && [ -z "''${DRY_RUN:-}" ]; then
          tmp="$bookmarks.hm.$$"
          {
            printf 'file://%s Home\n' ${escapeShellArg home}
            printf 'file://%s Documents\n' ${escapeShellArg "${home}/Documents"}
            printf 'file://%s Downloads\n' ${escapeShellArg "${home}/Downloads"}
            printf 'file://%s Pictures\n' ${escapeShellArg "${home}/Pictures"}
            printf 'file://%s Repos\n' ${escapeShellArg "${home}/Repos"}
            printf 'file://%s Sync\n' ${escapeShellArg "${home}/Sync"}
            printf 'trash:/// Trash\n'
            if [ -f "$bookmarks" ]; then
              while IFS= read -r line || [ -n "$line" ]; do
                [ -n "$line" ] || continue
                uri=''${line%% *}
                case "$uri" in
                  ${bookmarkUrisPattern}) continue ;;
                esac
                printf '%s\n' "$line"
              done < "$bookmarks"
            fi
          } > "$tmp"
          mv -f "$tmp" "$bookmarks"
        fi
      '';

      systemd.user.services.ssh-agent = {
        Unit = {
          Description = "OpenSSH authentication agent for the smortress sudo tap";
          After = [ "default.target" ];
        };
        Service = {
          UMask = "0077";
          ExecStartPre = [
            "-${pkgs.coreutils}/bin/mkdir -p -m 0700 %h/.ssh"
            "-${pkgs.coreutils}/bin/rm -f %h/.ssh/agent.sock"
          ];
          ExecStart = "${pkgs.openssh}/bin/ssh-agent -D -a %h/.ssh/agent.sock";
          Environment = "SUDO_CREDENTIAL_WAIT=100";
          ExecStartPost = "${addSudoCredential}/bin/add-sudo-credential";
          Restart = "on-failure";
        };
        Install.WantedBy = [ "default.target" ];
      };

      systemd.user.services.yubikey-touch-detector = {
        Unit = {
          Description = "Desktop notifications when a YubiKey is waiting for a touch";
          After = [ "graphical-session.target" ];
          PartOf = [ "graphical-session.target" ];
        };
        Service = {
          ExecStart = "${lib.getExe pkgs.yubikey-touch-detector} --notify";
          Restart = "on-failure";
          RestartSec = 5;
        };
        Install.WantedBy = [ "graphical-session.target" ];
      };

      systemd.user.services.wallpapers = {
        Unit = {
          Description = "Mirror the public wallpaper tree into ~/Pictures/Wallpapers";
          After = [ "graphical-session.target" ];
        };
        Service = {
          Type = "oneshot";
          ExecStart = "${wallpapers}/bin/wallpapers sync";
          TimeoutStartSec = "20min";
          Restart = "on-failure";
          RestartSec = 30;
        };
      };

      systemd.user.timers.wallpapers = {
        Unit.Description = "Daily wallpaper mirror";
        Timer = {
          OnCalendar = "*-*-* 04:20:00";
          RandomizedDelaySec = "30min";
          Persistent = true;
          Unit = "wallpapers.service";
        };
        Install.WantedBy = [ "timers.target" ];
      };
    };
}
