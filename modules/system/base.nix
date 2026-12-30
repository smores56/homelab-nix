{ inputs, ... }:
{
  flake.modules.nixos.base =
    { config, lib, pkgs, ... }:
    let
      cfg = config.homelab.base;
      pam = config.security.pam.package;
      sudoPam = config.security.pam.services.sudo;
    in
    {
      imports = [ inputs.sops-nix.nixosModules.sops ];

      options.homelab.base = {
        users.smores = {
          uid = lib.mkOption {
            type = lib.types.int;
            default = 1000;
            description = ''
              UID of the smores account. Verify this against the live host
              before moving it; file ownership and ACLs depend on it.
            '';
          };
          gid = lib.mkOption {
            type = lib.types.int;
            default = 1000;
            description = "GID of the smores group (verified against the live host before moving).";
          };
          home = lib.mkOption {
            type = lib.types.str;
            default = "/var/home/smores";
            description = "Home directory of the smores account.";
          };
          shell = lib.mkOption {
            type = lib.types.package;
            default = pkgs.zsh;
            description = "Login shell of the smores account.";
          };
          extraGroups = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ "wheel" ];
            description = "Supplementary groups for the smores account.";
          };
          passwordHashFile = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = "/run/secrets-for-users/smores-password-hash";
            description = ''
              Runtime file holding the smores password hash. The default path is
              where sops-nix installs a `neededForUsers` secret named
              `smores-password-hash`. The file is allowed to be absent at
              evaluation/build time; without it the account has no password.
            '';
          };
          authorizedKeys = lib.mkOption {
            type = lib.types.listOf lib.types.singleLineStr;
            default = [
              "ecdsa-sha2-nistp384 AAAAE2VjZHNhLXNoYTItbmlzdHAzODQAAAAIbmlzdHAzODQAAABhBCJSfpDlTHnr5KOVXdZSDb5zT+Ak8zVDw0AVBJFZ6DHxHvFJ+6R2sUquzxuZITISySF1qEVZ60g7D5zrK7nzIC4dFO3LsjwXzK78uoE0D0gIH2EMi9mcoITWoIpMpVKZ4w== smores@smortress"
            ];
            description = ''
              Public SSH login keys for smores, shared by default across all
              hosts and installed under `/etc/ssh/authorized_keys.d/smores`.
            '';
          };
        };

        users.root.authorizedKeys = lib.mkOption {
          type = lib.types.listOf lib.types.singleLineStr;
          default = [ ];
          description = ''
            Public SSH keys for root, installed under
            `/etc/ssh/authorized_keys.d/root`.
          '';
        };

        ssh.allowUsers = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [
            "smores"
            "root"
          ];
          description = "Accounts allowed to log in over SSH.";
        };

        ssh.allowAgentForwarding = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Allow SSH agent forwarding (needed by smortress sudo rssh).";
        };

        sudo.useRssh = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            Use pam_rssh with the forwarded agent as the sudo touch factor.
            Laptop can disable this for its local pam_u2f factor.
          '';
        };

        sudo.authorizedKeys = lib.mkOption {
          type = lib.types.listOf lib.types.singleLineStr;
          default = [ ];
          description = ''
            Public FIDO/SSH keys accepted by pam_rssh for sudo, installed at
            `/etc/ssh/sudo_authorized_keys`. Keep the login key out of this
            file so a login key cannot satisfy the sudo touch factor.
          '';
        };

        tailscale.operator = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = ''
            Optional Tailscale operator account (`tailscale set --operator`).
            Set to `smores` on the laptop; leave null elsewhere.
          '';
        };

        sops.ageKeyFile = lib.mkOption {
          type = lib.types.str;
          default = "/var/lib/homelab/age/keys.txt";
          description = ''
            Runtime path of the host's age identity for sops-nix. The key is
            staged outside the repository and never enters the Nix store.
          '';
        };
      };

      config = {
        system.stateVersion = "26.05";
        nix.settings.experimental-features = [ "nix-command" "flakes" ];
        boot.loader.systemd-boot.enable = lib.mkDefault true;
        # Placeholder so hosts without a disk definition evaluate; disko
        # hardware modules override it.
        fileSystems."/" = lib.mkDefault {
          device = "/dev/x";
          fsType = "ext4";
        };

        # Both accounts are immutable and share the smores password hash from
        # the common users secret, read at activation; without it they are
        # key-only. Both authorize SSH keys through authorized_keys.d.
        users.mutableUsers = false;
        users.groups.smores.gid = cfg.users.smores.gid;
        users.users.smores = {
          isNormalUser = true;
          uid = cfg.users.smores.uid;
          group = "smores";
          home = cfg.users.smores.home;
          shell = cfg.users.smores.shell;
          createHome = true;
          extraGroups = cfg.users.smores.extraGroups;
          hashedPasswordFile = cfg.users.smores.passwordHashFile;
          openssh.authorizedKeys.keys = cfg.users.smores.authorizedKeys;
        };
        users.users.root = {
          hashedPasswordFile = cfg.users.smores.passwordHashFile;
          openssh.authorizedKeys.keys = cfg.users.root.authorizedKeys;
        };
        # The old hosts use zsh as the login shell; keep its stock NixOS setup.
        programs.zsh.enable = lib.mkDefault true;

        # sops-nix decrypts only with the host's runtime age identity. The
        # smores password hash is shared by every host through the common
        # multi-recipient file; per-host secrets live in their own files.
        sops.secrets.smores-password-hash = {
          sopsFile = ../../secrets/common.yaml;
          format = "yaml";
          neededForUsers = true;
        };
        sops.age = {
          keyFile = cfg.sops.ageKeyFile;
          generateKey = false;
          sshKeyPaths = [ ];
        };
        sops.gnupg.sshKeyPaths = [ ];
        systemd.tmpfiles.rules = [
          "d /var/lib/homelab 0711 root root -"
          "d /var/lib/homelab/age 0700 root root -"
        ];

        services.openssh = {
          enable = true;
          # NixOS opens port 22 on every interface when openFirewall is true.
          openFirewall = false;
          authorizedKeysInHomedir = false;
          settings = {
            PasswordAuthentication = false;
            KbdInteractiveAuthentication = false;
            PermitRootLogin = "prohibit-password";
            PermitEmptyPasswords = false;
            PubkeyAuthentication = true;
            AllowUsers = cfg.ssh.allowUsers;
            X11Forwarding = false;
            AllowTcpForwarding = false;
            AllowStreamLocalForwarding = false;
            AllowAgentForwarding = cfg.ssh.allowAgentForwarding;
            PermitUserRC = false;
            MaxAuthTries = 10;
            LoginGraceTime = 60;
            AcceptEnv = [ "LANG" "LC_*" ];
          };
          # Keep loopback key-only too, in case a future module adds a
          # password-auth drop-in.
          extraConfig = ''
            Match Address 127.0.0.1,::1
              PasswordAuthentication no
              KbdInteractiveAuthentication no
              PermitRootLogin prohibit-password
              PermitEmptyPasswords no
          '';
        };

        # Default-drop firewall: only the Tailscale interface gets SSH and
        # Syncthing; no interface is added to trustedInterfaces. nftables is
        # the firewall backend so guest forwarding and desktop extraInputRules
        # (both nft syntax) are enforced.
        networking.nftables.enable = lib.mkDefault true;
        networking.firewall = {
          enable = true;
          allowPing = lib.mkDefault false;
          interfaces.${config.services.tailscale.interfaceName} = {
            allowedTCPPorts = [ 22 22000 ];
            allowedUDPPorts = [ 22000 ];
          };
        };

        # Tailscale SSH stays off; state is joined/preserved by the operator.
        services.tailscale = {
          enable = true;
          openFirewall = false;
          extraUpFlags = lib.mkDefault [ "--ssh=false" ];
          extraSetFlags = [ "--ssh=false" ]
            ++ lib.optional (cfg.tailscale.operator != null) "--operator=${cfg.tailscale.operator}";
        };

        # Shared sudo policy: 30-minute per-TTY timestamp, logged subcommands,
        # SOPS identity variables stripped at the sudo boundary. NixOS keeps
        # SSH_AUTH_SOCK when security.pam.rssh is enabled.
        security.sudo = {
          wheelNeedsPassword = true;
          extraConfig = ''
            Defaults timestamp_timeout=30
            Defaults timestamp_type=tty
            Defaults log_subcmds
            Defaults env_delete += "SOPS_AGE_KEY SOPS_AGE_KEY_FILE SOPS_AGE_KEY_CMD SOPS_AGE_RECIPIENT SOPS_AGE_SSH_PRIVATE_KEY_CMD SOPS_AGE_SSH_PRIVATE_KEY_FILE"
          '';
        };

        environment.etc = lib.mkIf cfg.sudo.useRssh {
          "ssh/sudo_authorized_keys" = {
            mode = "0600";
            text = lib.concatStringsSep "\n" cfg.sudo.authorizedKeys
              + lib.optionalString (cfg.sudo.authorizedKeys != [ ]) "\n";
          };
        };

        # pam_rssh is the touch factor; pam_unix is the password fallback.
        # The two faillock rows plus the success=N jumps mirror the server's
        # old PAM stack: a success clears the tally, and only a failed
        # password reaches authfail.
        security.pam = lib.mkIf cfg.sudo.useRssh {
          rssh = {
            enable = lib.mkDefault true;
            settings = {
              auth_key_file = "/etc/ssh/sudo_authorized_keys";
              cue = true;
            };
          };
          services.sudo = {
            rssh = true;
            logFailures = true;
            rules.auth = {
              faillock.args = lib.mkForce [
                "preauth"
                "deny=5"
                "unlock_time=300"
              ];
              rssh.control = lib.mkForce "[success=2 default=ignore]";
              unix.control = lib.mkForce "[success=1 default=ignore]";
              faillock_authfail = {
                order = sudoPam.rules.auth.unix.order + 100;
                control = "[default=die]";
                modulePath = "${pam}/lib/security/pam_faillock.so";
                args = lib.mkForce [
                  "authfail"
                  "deny=5"
                  "unlock_time=300"
                ];
              };
              faillock_authsucc = {
                order = sudoPam.rules.auth.unix.order + 200;
                control = "sufficient";
                modulePath = "${pam}/lib/security/pam_faillock.so";
                args = lib.mkForce [
                  "authsucc"
                  "deny=5"
                  "unlock_time=300"
                ];
              };
            };
          };
        };

        assertions = [
          {
            assertion = !config.services.openssh.openFirewall;
            message = "base: services.openssh.openFirewall must stay false; port 22 is opened only by the firewall module (tailnet, or the temporary edge migration break-glass).";
          }
          {
            assertion = lib.all (iface: iface == "lo") config.networking.firewall.trustedInterfaces;
            message = "base: do not trust interfaces other than loopback in networking.firewall.trustedInterfaces.";
          }
          {
            assertion = config.networking.firewall.backend == "nftables";
            message = "base: the firewall backend must be nftables; the guest and desktop rules use nft syntax.";
          }
        ];

        system.checks = [
          (pkgs.runCommand "check-base-policy"
            {
              nativeBuildInputs = [ pkgs.gnugrep ];
            }
            ''
              sshd=${config.environment.etc."ssh/sshd_config".source}
              sudoers=${config.environment.etc.sudoers.source}
              sudo_pam=${config.environment.etc."pam.d/sudo".source}

              grep -qE '^PasswordAuthentication no$' "$sshd"
              grep -qE '^KbdInteractiveAuthentication no$' "$sshd"
              grep -qE '^PermitRootLogin prohibit-password$' "$sshd"
              grep -qE '^PubkeyAuthentication yes$' "$sshd"
              grep -qE '^AllowUsers ${lib.concatStringsSep " " cfg.ssh.allowUsers}$' "$sshd"
              grep -qE '^AllowTcpForwarding no$' "$sshd"
              grep -qE '^AllowStreamLocalForwarding no$' "$sshd"
              grep -qE '^AllowAgentForwarding ${if cfg.ssh.allowAgentForwarding then "yes" else "no"}$' "$sshd"
              grep -qE '^PermitUserRC no$' "$sshd"
              grep -qE '^X11Forwarding no$' "$sshd"
              grep -qE '^AuthorizedKeysFile /etc/ssh/authorized_keys\.d/%u$' "$sshd"
              ! grep -qE '%h/\.ssh/authorized_keys' "$sshd"

              grep -q 'timestamp_timeout=30' "$sudoers"
              grep -q 'timestamp_type=tty' "$sudoers"
              grep -q 'log_subcmds' "$sudoers"
              grep -q 'SOPS_AGE_KEY_FILE' "$sudoers"
              ${lib.optionalString cfg.sudo.useRssh ''
                grep -q 'SSH_AUTH_SOCK' "$sudoers"

                grep -q 'pam_faillock.so preauth deny=5 unlock_time=300' "$sudo_pam"
                grep -q 'success=2 default=ignore.*libpam_rssh.so.*auth_key_file=/etc/ssh/sudo_authorized_keys cue' "$sudo_pam"
                grep -q 'success=1 default=ignore.*pam_unix.so' "$sudo_pam"
                grep -q 'pam_faillock.so authfail deny=5 unlock_time=300' "$sudo_pam"
                grep -q 'pam_faillock.so authsucc deny=5 unlock_time=300' "$sudo_pam"
              ''}

              touch $out
            ''
          )
        ];
      };
    };
}
