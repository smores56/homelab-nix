{ lib, config, inputs, ... }:
let
  guests = config.guests;

  pinFor =
    name: g:
    if builtins.hasAttr g.nixpkgs inputs then
      inputs.${g.nixpkgs}
    else
      throw "guests.${name}: flake input `${g.nixpkgs}` is missing; add a nixpkgs pin for this guest";

  # Host-side tap name, capped at Linux's 15-byte IFNAMSIZ limit.
  interfaceFor = name: "vm-" + builtins.substring 0 8 (builtins.hashString "sha256" "guest-if:${name}");

  # Locally administered unicast MAC address derived from the guest name.
  macFor =
    name:
    let
      hash = builtins.hashString "sha256" "guest-mac:${name}";
    in
    lib.concatStringsSep ":" (
      [ "02" ] ++ lib.genList (i: builtins.substring (i * 2) 2 hash) 5
    );

  # Unique link-local address for the host side of each point-to-point tap.
  gatewayFor =
    name:
    let
      hash = builtins.hashString "sha256" "guest-gw:${name}";
      octet = i: 1 + lib.mod (lib.fromHexString (builtins.substring (i * 2) 2 hash)) 253;
    in
    "169.254.${toString (octet 0)}.${toString (octet 1)}";

  guestModule =
    name: g:
    let
      iface = interfaceFor name;
      mac = macFor name;
      gateway = gatewayFor name;
    in
    { lib, pkgs, ... }:
    {
      networking.hostName = name;
      system.stateVersion = g.stateVersion;
      microvm.hypervisor = "qemu";
      microvm.mem = lib.mkDefault g.mem;
      microvm.vcpu = lib.mkDefault g.vcpu;
      microvm.interfaces = [
        {
          type = "tap";
          id = iface;
          inherit mac;
        }
      ];
      networking.useNetworkd = lib.mkDefault true;
      networking.nameservers = lib.mkDefault [
        "1.1.1.1"
        "8.8.8.8"
      ];
      systemd.network.networks."10-guest" = {
        matchConfig.MACAddress = mac;
        DHCP = "no";
        address = [ "${g.address}/32" ];
        routes = [
          {
            Destination = "0.0.0.0/0";
            Gateway = gateway;
            GatewayOnLink = true;
          }
        ];
      };
      networking.firewall = {
        enable = true;
        allowedTCPPorts = [ g.port ];
      };
      # The host creates the tap before QEMU starts; point its side at the
      # guest and route traffic to the guest's /32 through that link.
      microvm.binScripts.tap-up = lib.mkAfter ''
        ${pkgs.iproute2}/bin/ip addr replace ${gateway}/32 dev ${iface}
        ${pkgs.iproute2}/bin/ip route replace ${g.address}/32 dev ${iface}
      '';
      microvm.credentialFiles = lib.mapAttrs' (
        cname: cred: lib.nameValuePair cred.credential "/run/secrets/${name}-${cname}"
      ) g.credentials;
      users.users = lib.optionalAttrs (g.user != null) {
        ${g.user} = {
          isSystemUser = lib.mkDefault true;
          group = g.group;
          uid = lib.mkForce g.uid;
        };
      };
      users.groups = lib.optionalAttrs (g.group != null) {
        ${g.group}.gid = lib.mkForce g.gid;
      };
      assertions = lib.optional (g.user != null && g.group == null) {
        assertion = false;
        message = "guests.${name}: group must be set when user is set";
      };
    };

  mkGuestSystem =
    name: g:
    let
      pin = pinFor name g;
    in
    pin.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        inputs.microvm.nixosModules.microvm
        (guestModule name g)
        g.module
      ];
    };

  guestSystems = lib.mapAttrs mkGuestSystem guests;

  makeGuestsHostModule =
    { guests, systems }:
    { lib, pkgs, config, ... }:
    {
      imports = [
        inputs.microvm.nixosModules.host
        inputs.sops-nix.nixosModules.sops
      ];

      microvm.vms = lib.mapAttrs (name: _: {
        evaluatedConfig = systems.${name};
        restartIfChanged = true;
      }) guests;

      # microvm.nix triggers a restart on the guest toplevel; the runner package
      # carries memory, CPU, devices and shares too, so include it as well.
      systemd.services = lib.mapAttrs' (name: _: lib.nameValuePair "microvm@${name}" {
        restartTriggers = [ systems.${name}.config.microvm.declaredRunner ];
      }) guests;

      boot.kernel.sysctl."net.ipv4.ip_forward" = lib.mkDefault 1;
      networking.nftables.enable = lib.mkDefault true;
      networking.firewall.filterForward = true;
      networking.firewall.extraForwardRules = lib.concatStrings (
        lib.mapAttrsToList (name: g: ''
          iifname "${config.services.tailscale.interfaceName}" oifname "${interfaceFor name}" ip daddr ${g.address} tcp dport ${toString g.port} accept
        '') guests
      );
      # Each tap carries exactly one guest; drop spoofed source addresses
      # before routing so per-source forward/NAT rules cannot be bypassed.
      networking.nftables.tables.homelab_guest_source = {
        family = "ip";
        content = ''
          chain prerouting {
            type filter hook prerouting priority raw; policy accept;
            ${lib.concatStrings (lib.mapAttrsToList (name: g: ''
              iifname "${interfaceFor name}" ip saddr != ${g.address} drop
            '') guests)}
          }
        '';
      };

      sops.secrets = lib.listToAttrs (
        lib.concatLists (
          lib.mapAttrsToList (
            name: g:
            lib.mapAttrsToList (cname: cred: {
              name = "${name}-${cname}";
              value = {
                sopsFile = cred.sopsFile;
                key = if cred.key != null then cred.key else cname;
                format = cred.format;
                owner = "microvm";
                mode = "0400";
                restartUnits = [ "microvm@${name}.service" ];
              };
            }) g.credentials
          ) guests
        )
      );
    };

  guestsHostModule = makeGuestsHostModule {
    inherit guests;
    systems = guestSystems;
  };

  makeProxyModule = guests: { lib, ... }: {
    services.caddy = {
      enable = true;
      virtualHosts = lib.mapAttrs' (
        _: g: lib.nameValuePair g.domain { extraConfig = "reverse_proxy ${g.address}:${toString g.port}"; }
      ) (lib.filterAttrs (_: g: g.domain != null) guests);
    };
  };

  proxyModule = makeProxyModule guests;

  # A small synthetic guest for evaluating the template without adding another
  # guest to the flake outputs.
  testGuest = name: {
    module = {
      microvm.shares = [
        {
          proto = "virtiofs";
          tag = "data";
          source = "/var/srv/test";
          mountPoint = "/data";
          readOnly = true;
        }
      ];
    };
    address = "10.0.0.99";
    port = 1234;
    domain = "test.example.com";
    nixpkgs = "nixpkgs";
    stateVersion = "26.05";
    mem = 512;
    vcpu = 1;
    user = name;
    group = name;
    uid = 967;
    gid = 967;
    credentials.db-password = {
      credential = "DB_PASSWORD";
      sopsFile = ../README.md;
      key = "db-password";
      format = "yaml";
    };
  };

  checkGuest =
    name: g:
    let
      guest = (mkGuestSystem name g).config;
      iface = builtins.head guest.microvm.interfaces;
      net = guest.systemd.network.networks."10-guest";
      tapUp = guest.microvm.binScripts.tap-up;
      failedAssertions = builtins.filter (a: !a.assertion) guest.assertions;
      userOk = g.user == null || (guest.users.users.${g.user}.uid == g.uid && guest.users.users.${g.user}.group == g.group);
      groupOk = g.group == null || guest.users.groups.${g.group}.gid == g.gid;
      credsOk = lib.all (
        cname:
        let
          cred = g.credentials.${cname};
        in
        guest.microvm.credentialFiles.${cred.credential} == "/run/secrets/${name}-${cname}"
      ) (builtins.attrNames g.credentials);
      # QEMU fw_cfg names are limited to 55 bytes including the systemd
      # credential prefix, so longer names make the microVM fail to launch.
      credentialPrefix = "opt/io.systemd.credentials/";
      maxCredentialName = 55 - builtins.stringLength credentialPrefix;
      longCredentials = builtins.filter (
        credName: builtins.stringLength credName > maxCredentialName
      ) (builtins.attrNames guest.microvm.credentialFiles);
      networkOk =
        net.address == [ "${g.address}/32" ]
        && net.matchConfig.MACAddress == iface.mac
        && builtins.any (r: r.Destination == "0.0.0.0/0" && r.GatewayOnLink) net.routes
        && lib.hasInfix "ip addr replace" tapUp
        && lib.hasInfix "ip route replace ${g.address}/32 dev ${iface.id}" tapUp;
    in
    if guest.networking.hostName != name then
      throw "guest check failed: ${name} hostName"
    else if guest.system.stateVersion != g.stateVersion then
      throw "guest check failed: ${name} stateVersion"
    else if guest.microvm.hypervisor != "qemu" then
      throw "guest check failed: ${name} hypervisor"
    else if guest.microvm.mem != g.mem || guest.microvm.vcpu != g.vcpu then
      throw "guest check failed: ${name} resources"
    else if longCredentials != [ ] then
      throw "guest check failed: ${name} credential names exceed QEMU fw_cfg limit: ${lib.concatStringsSep ", " longCredentials}"
    else if iface.type != "tap" || builtins.stringLength iface.id > 15 || !(lib.hasPrefix "02:" iface.mac) then
      throw "guest check failed: ${name} interface"
    else if !guest.networking.useNetworkd then
      throw "guest check failed: ${name} networkd"
    else if !networkOk then
      throw "guest check failed: ${name} static network"
    else if !(builtins.elem g.port guest.networking.firewall.allowedTCPPorts) then
      throw "guest check failed: ${name} firewall port"
    else if !credsOk then
      throw "guest check failed: ${name} credential files"
    else if !userOk then
      throw "guest check failed: ${name} user uid/gid"
    else if !groupOk then
      throw "guest check failed: ${name} group gid"
    else if failedAssertions != [ ] then
      throw "guest check failed: ${name} assertions: ${lib.concatMapStrings (a: a.message + "\n") failedAssertions}"
    else
      true;

  checkHost =
    let
      spec = testGuest "test";
      systems = {
        test = mkGuestSystem "test" spec;
      };
      hostSystem = inputs.nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          (makeGuestsHostModule {
            guests = {
              test = spec;
            };
            inherit systems;
          })
          (makeProxyModule {
            test = spec;
            nodomain = spec // {
              domain = null;
            };
          })
          {
            system.stateVersion = "26.05";
            networking.hostName = "guest-host-test";
            boot.loader.grub.enable = false;
            sops.age.keyFile = "/run/keys/test-age-key";
            fileSystems."/" = {
              device = "/dev/null";
              fsType = "ext4";
            };
          }
        ];
      };
      host = hostSystem.config;
      guest = systems.test.config;
      iface = builtins.head guest.microvm.interfaces;
      failedAssertions = builtins.filter (a: !a.assertion) host.assertions;
    in
    if !(host.microvm.vms ? test) then
      throw "guest host check failed: microvm.vms.test missing"
    else if host.microvm.vms.test.evaluatedConfig.config.networking.hostName != "test" then
      throw "guest host check failed: microvm.vms.test evaluatedConfig"
    else if !host.microvm.vms.test.restartIfChanged then
      throw "guest host check failed: restartIfChanged"
    else if !(builtins.elem guest.microvm.declaredRunner host.systemd.services."microvm@test".restartTriggers) then
      throw "guest host check failed: runner restart trigger missing"
    else if !(lib.hasInfix "ip route replace 10.0.0.99/32 dev ${iface.id}" guest.microvm.binScripts.tap-up) then
      throw "guest host check failed: tap route missing"
    else if !(lib.hasInfix "iifname \"tailscale0\" oifname \"${iface.id}\" ip daddr 10.0.0.99 tcp dport 1234 accept" host.networking.firewall.extraForwardRules) then
      throw "guest host check failed: firewall forward rule missing"
    else if !host.networking.nftables.enable then
      throw "guest host check failed: nftables disabled"
    else if host.networking.firewall.backend != "nftables" then
      throw "guest host check failed: firewall backend is not nftables"
    else if !host.networking.firewall.filterForward then
      throw "guest host check failed: forward filter disabled"
    else if !(host.networking.nftables.tables ? homelab_guest_source) then
      throw "guest host check failed: guest source table missing"
    else if !(lib.hasInfix "iifname \"${iface.id}\" ip saddr != 10.0.0.99 drop" host.networking.nftables.tables.homelab_guest_source.content) then
      throw "guest host check failed: guest source rule missing"
    else if !(host.sops.secrets ? "test-db-password") then
      throw "guest host check failed: sops secret missing"
    else if host.sops.secrets."test-db-password".owner != "microvm" then
      throw "guest host check failed: sops secret owner"
    else if host.sops.secrets."test-db-password".key != "db-password" then
      throw "guest host check failed: sops secret key"
    else if host.sops.secrets."test-db-password".format != "yaml" then
      throw "guest host check failed: sops secret format"
    else if host.sops.secrets."test-db-password".mode != "0400" then
      throw "guest host check failed: sops secret mode"
    else if host.sops.secrets."test-db-password".restartUnits != [ "microvm@test.service" ] then
      throw "guest host check failed: sops secret restartUnits"
    else if guest.microvm.credentialFiles.DB_PASSWORD != "/run/secrets/test-db-password" then
      throw "guest host check failed: credential file path"
    else if !(guest.fileSystems ? "/data") || guest.fileSystems."/data".fsType != "virtiofs" then
      throw "guest host check failed: virtiofs share mount"
    else if !(host.systemd.tmpfiles.settings."10-microvm" ? "/var/srv/test") then
      throw "guest host check failed: virtiofs share host tmpfiles"
    else if !host.services.caddy.enable then
      throw "guest host check failed: caddy disabled"
    else if builtins.attrNames host.services.caddy.virtualHosts != [ "test.example.com" ] then
      throw "guest host check failed: caddy virtual hosts"
    else if !(lib.hasInfix "reverse_proxy 10.0.0.99:1234" host.services.caddy.virtualHosts."test.example.com".extraConfig) then
      throw "guest host check failed: caddy reverse proxy"
    else if host.boot.kernel.sysctl."net.ipv4.ip_forward" != 1 then
      throw "guest host check failed: ip_forward"
    else if failedAssertions != [ ] then
      throw "guest host check failed: host assertions: ${lib.concatMapStrings (a: a.message + "\n") failedAssertions}"
    else
      true;

  checkActualHost =
    let
      hostSystem = inputs.nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        modules = [
          guestsHostModule
          proxyModule
          {
            system.stateVersion = "26.05";
            networking.hostName = "guest-host-actual-test";
            boot.loader.grub.enable = false;
            sops.age.keyFile = "/run/keys/test-age-key";
            fileSystems."/" = {
              device = "/dev/null";
              fsType = "ext4";
            };
          }
        ];
      };
      host = hostSystem.config;
      expectedVms = builtins.attrNames guests;
      expectedProxy = builtins.filter (d: d != null) (map (g: g.domain) (builtins.attrValues guests));
      missingForwardRule = builtins.filter (
        name:
        let
          g = guests.${name};
        in
        !(lib.hasInfix "ip daddr ${g.address} tcp dport ${toString g.port} accept" host.networking.firewall.extraForwardRules)
      ) expectedVms;
      failedAssertions = builtins.filter (a: !a.assertion) host.assertions;
    in
    if builtins.attrNames host.microvm.vms != expectedVms then
      throw "guest actual-host check failed: microvm.vms mismatch"
    else if missingForwardRule != [ ] then
      throw "guest actual-host check failed: forward rules for ${lib.concatStringsSep ", " missingForwardRule}"
    else if !host.networking.firewall.filterForward then
      throw "guest actual-host check failed: forward filter disabled"
    else if !(host.networking.nftables.tables ? homelab_guest_source) then
      throw "guest actual-host check failed: guest source table missing"
    else if !(lib.all (d: builtins.hasAttr d host.services.caddy.virtualHosts) expectedProxy) then
      throw "guest actual-host check failed: caddy virtual hosts"
    else if failedAssertions != [ ] then
      throw "guest actual-host check failed: assertions: ${lib.concatMapStrings (a: a.message + "\n") failedAssertions}"
    else
      true;
in
{
  imports = [ inputs.flake-parts.flakeModules.modules ];

  options.guests = lib.mkOption {
    default = { };
    type = lib.types.attrsOf (
      lib.types.submodule (
        { name, config, ... }:
        {
          options = {
            module = lib.mkOption {
              type = lib.types.deferredModule;
              default = { };
              description = "NixOS module for this guest's service configuration.";
            };
            address = lib.mkOption {
              type = lib.types.str;
              description = "Stable IPv4 address of the guest on the host-side guest network.";
            };
            port = lib.mkOption {
              type = lib.types.port;
              description = "TCP port the guest service listens on.";
            };
            domain = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Optional public hostname served by the edge proxy.";
            };
            nixpkgs = lib.mkOption {
              type = lib.types.str;
              default = "nixpkgs-${name}";
              description = "Flake input name of this guest's nixpkgs pin.";
            };
            stateVersion = lib.mkOption {
              type = lib.types.str;
              default = "26.05";
              description = "system.stateVersion for the guest.";
            };
            mem = lib.mkOption {
              type = lib.types.ints.positive;
              default = 512;
              description = "Guest RAM in megabytes (microvm.mem).";
            };
            vcpu = lib.mkOption {
              type = lib.types.ints.positive;
              default = 1;
              description = "Guest virtual CPU count (microvm.vcpu).";
            };
            user = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = name;
              description = "Guest user pinned to uid/gid for shared file ownership.";
            };
            group = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = config.user;
              description = "Guest group pinned to gid for shared file ownership.";
            };
            uid = lib.mkOption {
              type = lib.types.ints.between 1 65535;
              default = 1000;
              description = "Fixed guest uid used on shared folders.";
            };
            gid = lib.mkOption {
              type = lib.types.ints.between 1 65535;
              default = config.uid;
              description = "Fixed guest gid used on shared folders.";
            };
            credentials = lib.mkOption {
              type = lib.types.attrsOf (
                lib.types.submodule (
                  { name, ... }:
                  {
                    options = {
                      credential = lib.mkOption {
                        type = lib.types.str;
                        default = name;
                        description = "systemd credential name inside the guest.";
                      };
                      sopsFile = lib.mkOption {
                        type = lib.types.path;
                        description = "SOPS-encrypted host secret file.";
                      };
                      key = lib.mkOption {
                        type = lib.types.nullOr lib.types.str;
                        default = null;
                        description = "Key in sopsFile; defaults to the credential attribute name.";
                      };
                      format = lib.mkOption {
                        type = lib.types.enum [ "yaml" "json" "binary" "dotenv" "ini" ];
                        default = "yaml";
                        description = "SOPS file format.";
                      };
                    };
                  }
                )
              );
              default = { };
              description = "Host SOPS secrets passed into the guest as systemd credentials.";
            };
          };
        }
      )
    );
  };

  config = {
    systems = [ "x86_64-linux" ];
    flake.nixosConfigurations = guestSystems;
    flake.modules.nixos.guests = guestsHostModule;
    flake.modules.nixos.proxy = proxyModule;

    perSystem = { pkgs, ... }: {
      checks.guest-template = pkgs.writeText "guest-template-check" (
        if
          lib.all (name: checkGuest name guests.${name}) (builtins.attrNames guests)
          && checkGuest "test" (testGuest "test")
          && checkHost
          && checkActualHost
        then
          "ok\n"
        else
          throw "guest template check failed"
      );
    };
  };
}
