{ config, inputs, lib, ... }:
let
  codingModule = config.flake.modules.nixos.agent-coding;
  assistantModule = config.flake.modules.nixos.agent-assistant;
  gatewayModule = config.flake.modules.nixos.agent-gateway;
  browserModule = config.flake.modules.nixos.agent-browser;
  inferenceModule = config.flake.modules.nixos.agent-inference;
  collectorsModule = config.flake.modules.nixos.agent-collectors;

  agentHosts = ''
    10.0.0.22 agent-gateway
    10.0.0.23 agent-browser
    10.0.0.24 inference
    10.0.0.50 warpgate
  '';
in
{
  guests.agent-coding = {
    address = "10.0.0.20";
    port = 49374;
    domain = null;
    mem = 2304;
    vcpu = 2;
    user = null;
    group = null;
    module =
      { ... }:
      {
        imports = [ codingModule ];
        networking.extraHosts = agentHosts;
        microvm.credentialFiles = {
          OPENCODE_SERVER_PASSWORD = "/run/secrets/agent-coding-password";
        };
        microvm.shares = [
          {
            proto = "virtiofs";
            tag = "state";
            source = "/var/lib/state/agent/coding";
            mountPoint = "/var/lib/state/agent/coding";
          }
          {
            proto = "virtiofs";
            tag = "documents";
            source = "/var/home/smores/Documents";
            mountPoint = "/var/home/smores/Documents";
          }
        ];
        homelab.agents.coding.warpgateHost = "warpgate";
      };
  };

  guests.agent-assistant = {
    address = "10.0.0.21";
    port = 49376;
    domain = null;
    mem = 2304;
    vcpu = 2;
    user = null;
    group = null;
    module =
      { ... }:
      {
        imports = [ assistantModule ];
        networking.extraHosts = agentHosts;
        microvm.credentialFiles = {
          OPENCODE_SERVER_PASSWORD = "/run/secrets/agent-assistant-password";
        };
        microvm.shares = [
          {
            proto = "virtiofs";
            tag = "state";
            source = "/var/lib/state/agent/local";
            mountPoint = "/var/lib/state/agent/local";
          }
          {
            proto = "virtiofs";
            tag = "files";
            source = "/var/srv/files";
            mountPoint = "/srv/files";
            readOnly = true;
          }
          {
            proto = "virtiofs";
            tag = "todos";
            source = "/var/srv/files/todos";
            mountPoint = "/srv/files/todos";
          }
          {
            proto = "virtiofs";
            tag = "notes";
            source = "/var/srv/files/notes";
            mountPoint = "/srv/files/notes";
          }
          {
            proto = "virtiofs";
            tag = "photos";
            source = "/var/srv/photos";
            mountPoint = "/srv/photos";
            readOnly = true;
          }
          {
            proto = "virtiofs";
            tag = "music";
            source = "/var/srv/music";
            mountPoint = "/srv/music";
            readOnly = true;
          }
          {
            proto = "virtiofs";
            tag = "books";
            source = "/var/srv/books";
            mountPoint = "/srv/books";
            readOnly = true;
          }
          {
            proto = "virtiofs";
            tag = "email";
            source = "/var/srv/email";
            mountPoint = "/var/lib/state/agent/local/email";
            readOnly = true;
          }
          {
            proto = "virtiofs";
            tag = "calendar";
            source = "/var/srv/calendar";
            mountPoint = "/var/lib/state/agent/local/calendar";
            readOnly = true;
          }
          {
            proto = "virtiofs";
            tag = "finance";
            source = "/var/srv/finance";
            mountPoint = "/srv/finance";
            readOnly = true;
          }
          {
            proto = "virtiofs";
            tag = "history";
            source = "/var/srv/history";
            mountPoint = "/srv/history";
            readOnly = true;
          }
          {
            proto = "virtiofs";
            tag = "sdlc";
            source = "/var/srv/sdlc";
            mountPoint = "/srv/sdlc";
            readOnly = true;
          }
        ];
      };
  };

  guests.agent-gateway = {
    address = "10.0.0.22";
    port = 18011;
    domain = null;
    user = null;
    group = null;
    hostModule = {
      homelab.guestNetwork.mesh = [
        {
          from = "agent-gateway";
          to = "immich";
          ports = [ 2283 ];
        }
      ];
      sops.secrets.agent-immich-api-key = {
        sopsFile = ../../secrets/smortress/agent-gateway.yaml;
        format = "yaml";
        owner = "microvm";
        mode = "0400";
        restartUnits = [ "microvm@agent-gateway.service" ];
      };
    };
    module =
      { ... }:
      {
        imports = [ gatewayModule ];
        microvm.credentialFiles = {
          AGENT_IMMICH_API_KEY = "/run/secrets/agent-immich-api-key";
          AGENT_CODING_GITHUB_TOKEN = "/run/secrets/agent-coding-github-token";
          AGENT_TINYFISH_API_KEY = "/run/secrets/agent-tinyfish-api-key";
        };
      };
  };

  guests.agent-browser = {
    address = "10.0.0.23";
    port = 9222;
    domain = null;
    mem = 2304;
    vcpu = 2;
    user = null;
    group = null;
    module =
      { ... }:
      {
        imports = [ browserModule ];
      };
  };

  guests.inference = {
    address = "10.0.0.24";
    port = 8080;
    domain = null;
    mem = 8192;
    vcpu = 4;
    user = null;
    group = null;
    module =
      { ... }:
      {
        imports = [ inferenceModule ];
        # GPU PCI addresses verified in IOMMU group 16 on smortress.
        homelab.agents.inference.pciDevices = [
          "0000:08:00.0"
          "0000:08:00.1"
        ];
      };
  };

  guests.collectors = {
    address = "10.0.0.25";
    port = 18019;
    domain = null;
    user = null;
    group = null;
    module =
      { ... }:
      {
        imports = [ collectorsModule ];
        homelab.agents.collectors.mail.user = "sam.mohr@fastmail.com";
        networking.extraHosts = agentHosts;
        microvm.credentialFiles = {
          COLLECTORS_MAIL_PASSWORD = "/run/secrets/collectors-fastmail-mail-password";
          COLLECTORS_CAL_PASSWORD = "/run/secrets/collectors-fastmail-calendar-password";
          COLLECTORS_SIMPLEFIN_URL = "/run/secrets/collectors-simplefin-access-url";
        };
        microvm.shares = [
          {
            proto = "virtiofs";
            tag = "state";
            source = "/var/lib/state/collectors";
            mountPoint = "/var/lib/state/collectors";
          }
          {
            proto = "virtiofs";
            tag = "email";
            source = "/var/srv/email";
            mountPoint = "/srv/email";
          }
          {
            proto = "virtiofs";
            tag = "calendar";
            source = "/var/srv/calendar";
            mountPoint = "/srv/calendar";
          }
          {
            proto = "virtiofs";
            tag = "finance";
            source = "/var/srv/finance";
            mountPoint = "/srv/finance";
          }
          {
            proto = "virtiofs";
            tag = "history";
            source = "/var/srv/history";
            mountPoint = "/srv/history";
          }
          {
            proto = "virtiofs";
            tag = "music";
            source = "/var/srv/music";
            mountPoint = "/srv/music";
          }
          {
            proto = "virtiofs";
            tag = "sdlc";
            source = "/var/srv/sdlc";
            mountPoint = "/srv/sdlc";
          }
        ];
      };
  };

  perSystem = { pkgs, ... }:
    let
      cfg = inputs.self.nixosConfigurations.collectors.config.homelab.agents.collectors;
    in
    {
      checks.agents-collectors-wiring =
        if cfg.mail.user == "sam.mohr@fastmail.com" && cfg.calendar.user == "sam.mohr@fastmail.com" then
          pkgs.writeText "check-agents-collectors-wiring" "ok\n"
        else
          throw "agents-collectors-wiring check failed: mail.user=${cfg.mail.user} calendar.user=${cfg.calendar.user}";

      checks.agents-gpu-wiring =
        let
          guest = inputs.self.nixosConfigurations.inference.config;
          host = inputs.self.nixosConfigurations.smortress.config;
          lib = inputs.nixpkgs.lib;
          gpuPaths = [
            "0000:08:00.0"
            "0000:08:00.1"
          ];
          ok =
            lib.all (x: x) [
              (guest.homelab.agents.inference.mode == "gpu")
              (guest.homelab.agents.inference.pciDevices == gpuPaths)
              (guest.homelab.gpu.guest.enable == true)
              (guest.nixpkgs.config.cudaCapabilities == [ "8.6" ])
              (map (d: d.path) guest.microvm.devices == gpuPaths)
              (lib.elem "nvidia" guest.services.xserver.videoDrivers)
              (host.homelab.gpu.host.enable == true)
              (host.homelab.gpu.host.iommu == "amd")
              (host.homelab.gpu.host.deviceIds == [
                "10de:2204"
                "10de:1aef"
              ])
              (lib.elem "amd_iommu=on" host.boot.kernelParams)
              (lib.elem "iommu=pt" host.boot.kernelParams)
              (lib.elem "vfio-pci.ids=10de:2204,10de:1aef" host.boot.kernelParams)
              (!lib.elem "nvidia" host.services.xserver.videoDrivers)
            ];
        in
        if ok then
          pkgs.writeText "check-agents-gpu-wiring" "ok\n"
        else
          throw "agents-gpu-wiring check failed";
    };
}
