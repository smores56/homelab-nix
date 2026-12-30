{ lib, ... }:
{
  flake.modules.nixos.edge-ssh =
    { config, lib, ... }:
    let
      cfg = config.homelab.edge.ssh;
    in
    {
      options.homelab.edge.ssh = {
        rootOnly = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            Allow root only over SSH. The edge has no interactive user account;
            by default the public NIC never opens port 22 (only the temporary
            migration break-glass option can open it).
          '';
        };
        authorizedKeys = lib.mkOption {
          type = lib.types.listOf lib.types.singleLineStr;
          default = [ ];
          description = ''
            Public SSH authorized keys for root. When non-empty this replaces
            the base module's root keys. Empty leaves the base module's
            homelab.base.users.root.authorizedKeys in charge. Never put a
            private key here.
          '';
        };
      };

      config = lib.mkMerge [
        {
          services.openssh = {
            enable = lib.mkDefault true;
            openFirewall = lib.mkForce false;
            authorizedKeysInHomedir = false;
            # Preserve the old edge's host-key paths (RSA, Ed25519 and the
            # ECDSA key at ssh_host_ecdsa_key rather than NixOS's default
            # ssh_host_ecdsa_nistp384_key name) plus the stock post-quantum
            # key. Setting hostKeys replaces the nixpkgs default list, so
            # keep all of them explicitly.
            hostKeys = [
              {
                type = "rsa";
                bits = 3072;
                path = "/etc/ssh/ssh_host_rsa_key";
              }
              {
                type = "ed25519";
                path = "/etc/ssh/ssh_host_ed25519_key";
              }
              {
                type = "ecdsa";
                bits = 256;
                path = "/etc/ssh/ssh_host_ecdsa_key";
              }
              {
                type = "mldsa44-ed25519";
                path = "/etc/ssh/ssh_host_mldsa44_ed25519_key";
              }
            ];
            settings = {
              PasswordAuthentication = lib.mkForce false;
              KbdInteractiveAuthentication = lib.mkForce false;
              PermitRootLogin = lib.mkForce "prohibit-password";
              PermitEmptyPasswords = lib.mkForce false;
              PubkeyAuthentication = lib.mkForce true;
              X11Forwarding = lib.mkForce false;
              AllowTcpForwarding = lib.mkForce false;
            };
          };
        }
        (lib.mkIf cfg.rootOnly {
          services.openssh.settings.AllowUsers = lib.mkForce [ "root" ];
        })
        (lib.mkIf (cfg.authorizedKeys != [ ]) {
          users.users.root.openssh.authorizedKeys.keys = lib.mkForce cfg.authorizedKeys;
        })
      ];
    };
}
