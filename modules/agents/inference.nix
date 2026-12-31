{ inputs, config, ... }:
let
  inherit (inputs.nixpkgs) lib;

  gpuGuestModule = config.flake.modules.nixos.gpu-guest;
  commonModule = config.flake.modules.nixos.agent-common;

  inferenceModule =
    { config, lib, pkgs, ... }:
    let
      cfg = config.homelab.agents.inference;
      gpu = cfg.mode == "gpu";
      package =
        if cfg.package != null then
          cfg.package
        else if gpu then
          pkgs.llama-cpp-cuda
        else
          pkgs.llama-cpp;
    in
    {
      options.homelab.agents.inference = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Enable the llama.cpp model server guest configuration.";
        };

        mode = lib.mkOption {
          type = lib.types.enum [
            "gpu"
            "cpu"
          ];
          default = "gpu";
          description = ''
            GPU mode uses the CUDA llama.cpp package and enables the guest
            NVIDIA driver/passthrough module. CPU mode uses the stock CPU
            package and omits GPU layers so the model can run without a card.
          '';
        };

        package = lib.mkOption {
          type = lib.types.nullOr lib.types.package;
          default = null;
          description = "Override the llama-cpp package selected by mode.";
        };

        listenAddress = lib.mkOption {
          type = lib.types.str;
          default = "0.0.0.0";
          description = "Address llama-server binds inside the inference guest.";
        };

        port = lib.mkOption {
          type = lib.types.port;
          default = 8080;
          description = "llama-server port; the assistant reaches this port over the guest network.";
        };

        modelHostPath = lib.mkOption {
          type = lib.types.str;
          default = "/var/lib/cache/agent/model";
          description = ''
            Host directory holding the model shards. It is not backed up; the
            operator fetches the re-downloadable artifact by hand.
          '';
        };

        mountModels = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Mount modelHostPath read-only into the guest at modelsDir through virtiofs.";
        };

        modelsDir = lib.mkOption {
          type = lib.types.str;
          default = "/models";
          description = "Model mount point inside the guest.";
        };

        modelFile = lib.mkOption {
          type = lib.types.str;
          default = "Qwen4-35B-A3B-abliterated-UD-IQ4_XS-00001-of-00002.gguf";
          description = "First GGUF shard of the local model.";
        };

        alias = lib.mkOption {
          type = lib.types.str;
          default = "local-agent";
          description = "Model alias exposed by llama-server to OpenCode.";
        };

        contextSize = lib.mkOption {
          type = lib.types.ints.positive;
          default = 196608;
          description = "Shared context pool size for the model server.";
        };

        parallel = lib.mkOption {
          type = lib.types.ints.positive;
          default = 3;
          description = "Parallel llama-server slots sharing the unified KV pool.";
        };

        ubatchSize = lib.mkOption {
          type = lib.types.ints.positive;
          default = 128;
          description = "Physical maximum batch size; keeps the prompt graph in VRAM.";
        };

        flashAttn = lib.mkOption {
          type = lib.types.enum [
            "on"
            "off"
            "auto"
          ];
          default = "on";
          description = "Flash attention setting.";
        };

        cacheTypeK = lib.mkOption {
          type = lib.types.str;
          default = "q8_0";
          description = "KV cache data type for K.";
        };

        cacheTypeV = lib.mkOption {
          type = lib.types.str;
          default = "q8_0";
          description = "KV cache data type for V.";
        };

        gpuLayers = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 99;
          description = "Layers kept on the GPU in GPU mode.";
        };

        pciDevices = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          example = [
            "0000:01:00.0"
            "0000:01:00.1"
          ];
          description = ''
            Host PCI addresses for the inference guest GPU (sets the
            homelab.gpu.guest pci devices unless overridden there).
          '';
        };
      };

      config = lib.mkIf cfg.enable {
        homelab.gpu.guest.enable = lib.mkDefault gpu;
        homelab.gpu.guest.pciDevices = lib.mkDefault (if gpu then cfg.pciDevices else [ ]);

        microvm.shares = lib.optional cfg.mountModels {
          proto = "virtiofs";
          tag = "models";
          source = cfg.modelHostPath;
          mountPoint = cfg.modelsDir;
          readOnly = true;
        };

        systemd.services.llama-cpp.unitConfig.RequiresMountsFor =
          lib.optional cfg.mountModels cfg.modelsDir;

        services.llama-cpp = {
          enable = true;
          inherit package;
          openFirewall = true;
          settings =
            {
              host = cfg.listenAddress;
              port = cfg.port;
              model = "${cfg.modelsDir}/${cfg.modelFile}";
              "ctx-size" = cfg.contextSize;
              parallel = cfg.parallel;
              "kv-unified" = true;
              "ubatch-size" = cfg.ubatchSize;
              "flash-attn" = cfg.flashAttn;
              "cache-type-k" = cfg.cacheTypeK;
              "cache-type-v" = cfg.cacheTypeV;
              jinja = true;
              alias = cfg.alias;
              "load-mode" = "mmap";
              "lazy-mode" = "on";
              "override-tensor" = "per_layer_token_embd=CPU";
            }
            // lib.optionalAttrs gpu {
              "gpu-layers" = cfg.gpuLayers;
            };
        };

        networking.firewall.allowedTCPPorts = [ cfg.port ];
      };
    };

  agentInferenceModule = {
    imports = [
      gpuGuestModule
      inferenceModule
    ];
  };

  testBase = {
    system.stateVersion = "26.05";
    fileSystems."/" = {
      device = "/dev/null";
      fsType = "ext4";
    };
    boot.loader.grub.enable = false;
  };

  gpuTest = lib.nixosSystem {
    system = "x86_64-linux";
    modules = [
      inputs.microvm.nixosModules.microvm
      config.flake.modules.nixos.gpu-guest
      inferenceModule
      testBase
      {
        homelab.agents.inference = {
          mode = "gpu";
          pciDevices = [
            "0000:01:00.0"
            "0000:01:00.1"
          ];
        };
      }
    ];
  };

  cpuTest = lib.nixosSystem {
    system = "x86_64-linux";
    modules = [
      inputs.microvm.nixosModules.microvm
      config.flake.modules.nixos.gpu-guest
      inferenceModule
      testBase
      {
        homelab.agents.inference.mode = "cpu";
        homelab.gpu.guest.enable = false;
      }
    ];
  };

  gpu = gpuTest.config;
  cpu = cpuTest.config;
  gpuExec = gpu.systemd.services.llama-cpp.serviceConfig.ExecStart;
  cpuExec = cpu.systemd.services.llama-cpp.serviceConfig.ExecStart;
in
{
  guests.inference = {
    address = "10.0.0.24";
    port = 8080;
    domain = null;
    mem = 8192;
    vcpu = 4;
    user = null;
    group = null;
    hostModule = {
      homelab.storage.cacheDirs = [
        {
          path = "/var/lib/cache/agent";
          mode = "0755";
          user = "root";
          group = "root";
        }
        {
          path = "/var/lib/cache/agent/model";
          mode = "0751";
          user = "1000";
          group = "1000";
        }
      ];
    };
    module =
      { ... }:
      {
        imports = [
          agentInferenceModule
          commonModule
        ];
        # GPU PCI addresses verified in IOMMU group 16 on smortress.
        homelab.agents.inference.pciDevices = [
          "0000:08:00.0"
          "0000:08:00.1"
        ];
      };
  };

  flake.modules.nixos.agent-inference = agentInferenceModule;

  perSystem = { pkgs, ... }:
    let
      hostCfg = inputs.self.nixosConfigurations.smortress.config;
      ok =
        lib.all (x: x) [
          gpu.services.llama-cpp.enable
          (lib.hasPrefix "llama-cpp" (lib.getName gpu.services.llama-cpp.package))
          (lib.hasInfix "llama-server" gpuExec)
          (lib.hasInfix "--host 0.0.0.0" gpuExec)
          (lib.hasInfix "--port 8080" gpuExec)
          (lib.hasInfix "--model /models/Qwen4-35B-A3B-abliterated-UD-IQ4_XS-00001-of-00002.gguf" gpuExec)
          (lib.hasInfix "--ctx-size 196608" gpuExec)
          (lib.hasInfix "--parallel 3" gpuExec)
          (lib.hasInfix "--kv-unified" gpuExec)
          (lib.hasInfix "--ubatch-size 128" gpuExec)
          (lib.hasInfix "--flash-attn on" gpuExec)
          (lib.hasInfix "--cache-type-k q8_0" gpuExec)
          (lib.hasInfix "--cache-type-v q8_0" gpuExec)
          (lib.hasInfix "--jinja" gpuExec)
          (lib.hasInfix "--alias local-agent" gpuExec)
          (lib.hasInfix "--load-mode mmap" gpuExec)
          (lib.hasInfix "--lazy-mode on" gpuExec)
          (lib.hasInfix "--override-tensor per_layer_token_embd=CPU" gpuExec)
          (lib.hasInfix "--gpu-layers 99" gpuExec)
          gpu.homelab.gpu.guest.enable
          (gpu.homelab.gpu.guest.pciDevices != [ ])
          gpu.hardware.nvidia.enabled
          (lib.elem 8080 gpu.networking.firewall.allowedTCPPorts)
          (!cpu.homelab.gpu.guest.enable)
          cpu.services.llama-cpp.enable
          (!lib.hasInfix "--gpu-layers" cpuExec)
          (!(cpu.services.llama-cpp.settings ? "gpu-layers"))
          (lib.elem 8080 cpu.networking.firewall.allowedTCPPorts)
          (lib.any (s: s.mountPoint == "/models" && s.readOnly) gpu.microvm.shares)
          (lib.elem "/models" gpu.systemd.services.llama-cpp.unitConfig.RequiresMountsFor)
          (lib.elem "/models" cpu.systemd.services.llama-cpp.unitConfig.RequiresMountsFor)
          (lib.elem "d /var/lib/cache/agent 0755 root root -" hostCfg.systemd.tmpfiles.rules)
          (lib.elem "d /var/lib/cache/agent/model 0751 1000 1000 -" hostCfg.systemd.tmpfiles.rules)
        ];
    in
    {
      checks.agents-inference = pkgs.writeText "check-agents-inference" (
        if ok then "ok\n" else throw "agents-inference check failed: ${builtins.toJSON {
          gpu = gpu.systemd.services.llama-cpp.unitConfig.RequiresMountsFor or null;
          cpu = cpu.systemd.services.llama-cpp.unitConfig.RequiresMountsFor or null;
        }}"
      );

      checks.agents-gpu-wiring =
        let
          guest = inputs.self.nixosConfigurations.inference.config;
          host = inputs.self.nixosConfigurations.smortress.config;
          gpuPaths = [
            "0000:08:00.0"
            "0000:08:00.1"
          ];
          gpuWiringOk =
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
        if gpuWiringOk then
          pkgs.writeText "check-agents-gpu-wiring" "ok\n"
        else
          throw "agents-gpu-wiring check failed";
    };
}
