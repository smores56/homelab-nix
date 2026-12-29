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
            the public NIC never opens port 22.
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
            settings = {
              PasswordAuthentication = lib.mkForce false;
              KbdInteractiveAuthentication = lib.mkForce false;
              PermitRootLogin = lib.mkForce "prohibit-password";
              PermitEmptyPasswords = lib.mkForce false;
              PubkeyAuthentication = lib.mkForce true;
              X11Forwarding = lib.mkForce false;
              AllowAgentForwarding = lib.mkForce false;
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
