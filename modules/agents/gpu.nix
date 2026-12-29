{ inputs, ... }:
let
  inherit (inputs.nixpkgs) lib;

  gpuHostModule =
    { config, lib, ... }:
    let
      cfg = config.homelab.gpu.host;
    in
    {
      options.homelab.gpu.host = {
        enable = lib.mkEnableOption ''
          host-side IOMMU and VFIO setup for GPU passthrough to a microVM.
          This does not partition, format or modify disks; the operator sets
          the real PCI addresses and verifies the IOMMU groups.
        '';

        iommu = lib.mkOption {
          type = lib.types.enum [ "intel" "amd" ];
          default = "intel";
          description = ''
            Host CPU IOMMU driver. "intel" passes intel_iommu=on; "amd" passes
            amd_iommu=on. Both pass iommu=pt. Check the live CPU before
            enabling on the real server.
          '';
        };

        deviceIds = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          example = [
            "10de:2204"
            "10de:1aef"
          ];
          description = ''
            Optional vendor:device IDs for vfio-pci.ids early binding. Keep
            this aligned with the inference guest's pciDevices, or rely on
            microvm.nix's pci-setup binding when the guest starts.
          '';
        };

        extraKernelParams = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Additional host kernel parameters for passthrough.";
        };
      };

      config = lib.mkIf cfg.enable {
        boot.kernelParams = [
          (if cfg.iommu == "amd" then "amd_iommu=on" else "intel_iommu=on")
          "iommu=pt"
        ]
        ++ lib.optional (cfg.deviceIds != [ ]) (
          "vfio-pci.ids=${lib.concatStringsSep "," cfg.deviceIds}"
        )
        ++ cfg.extraKernelParams;

        boot.kernelModules = [
          "vfio"
          "vfio_iommu_type1"
          "vfio_pci"
        ];
        boot.initrd.kernelModules = [
          "vfio"
          "vfio_iommu_type1"
          "vfio_pci"
        ];

        # Keep the host's console framebuffer (efifb/simpledrm) available for
        # the LUKS passphrase and recovery; only blacklist the GPU's
        # accelerator drivers so the passthrough group is not claimed.
        boot.blacklistedKernelModules = [
          "nouveau"
          "nvidia"
          "nvidia_drm"
          "nvidia_modeset"
          "nvidia_uvm"
        ];

        assertions = [
          {
            assertion = !(lib.elem "nvidia" config.services.xserver.videoDrivers);
            message = "homelab.gpu.host: do not load the NVIDIA driver on the VFIO host.";
          }
          {
            assertion = !config.hardware.nvidia-container-toolkit.enable;
            message = "homelab.gpu.host: the passthrough host does not use nvidia-container-toolkit.";
          }
        ];
      };
    };

  gpuGuestModule =
    { config, lib, ... }:
    let
      cfg = config.homelab.gpu.guest;
    in
    {
      imports = [ inputs.microvm.nixosModules.microvm ];

      options.homelab.gpu.guest = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            Configure the NVIDIA driver and PCI passthrough devices inside a
            guest. Inference sets this off in CPU mode.
          '';
        };

        pciDevices = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          example = [
            "0000:01:00.0"
            "0000:01:00.1"
          ];
          description = ''
            Host PCI addresses assigned to this guest through microvm.devices.
            Leave empty until the live server's GPU addresses are verified.
          '';
        };

        branch = lib.mkOption {
          type = lib.types.str;
          default = "stable";
          description = "NVIDIA driver branch from boot.kernelPackages.nvidiaPackages.";
        };

        open = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            Use the open NVIDIA kernel modules (supported on Turing and later,
            including the RTX 3090). Set false for a card that needs the
            proprietary modules.
          '';
        };

        nvidiaSettings = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Install nvidia-settings in the headless guest.";
        };

        cudaCapabilities = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ "8.6" ];
          description = ''
            CUDA compute capabilities to build. The server's RTX 3090 is
            sm_86; avoid building all NVIDIA archs in CI and on the host.
          '';
        };
      };

      config = lib.mkIf cfg.enable {
        nixpkgs.config.allowUnfree = lib.mkDefault true;
        nixpkgs.config.cudaCapabilities = cfg.cudaCapabilities;

        microvm.devices = map (path: {
          bus = "pci";
          path = path;
        }) cfg.pciDevices;

        hardware.graphics.enable = lib.mkDefault true;
        services.xserver.videoDrivers = lib.mkDefault [ "nvidia" ];
        hardware.nvidia = {
          branch = lib.mkDefault cfg.branch;
          open = lib.mkDefault cfg.open;
          modesetting.enable = lib.mkDefault false;
          nvidiaSettings = lib.mkDefault cfg.nvidiaSettings;
        };
        hardware.nvidia-container-toolkit.enable = lib.mkDefault false;
        boot.kernelModules = lib.mkDefault [
          "nvidia"
          "nvidia_modeset"
          "nvidia_uvm"
        ];

        assertions = [
          {
            assertion = !config.hardware.nvidia-container-toolkit.enable;
            message = "homelab.gpu.guest: containers are not used; do not enable nvidia-container-toolkit.";
          }
        ];
      };
    };

  testBase = {
    system.stateVersion = "26.05";
    fileSystems."/" = {
      device = "/dev/null";
      fsType = "ext4";
    };
    boot.loader.grub.enable = false;
  };

  hostTest = lib.nixosSystem {
    system = "x86_64-linux";
    modules = [
      gpuHostModule
      testBase
      {
        homelab.gpu.host = {
          enable = true;
          iommu = "amd";
          deviceIds = [
            "10de:2204"
            "10de:1aef"
          ];
        };
      }
    ];
  };

  guestTest = lib.nixosSystem {
    system = "x86_64-linux";
    modules = [
      inputs.microvm.nixosModules.microvm
      gpuGuestModule
      testBase
      {
        homelab.gpu.guest = {
          enable = true;
          pciDevices = [
            "0000:01:00.0"
            "0000:01:00.1"
          ];
        };
      }
    ];
  };

  host = hostTest.config;
  guest = guestTest.config;
in
{
  flake.modules.nixos.gpu-host = gpuHostModule;
  flake.modules.nixos.gpu-guest = gpuGuestModule;

  perSystem = { pkgs, ... }:
    let
      ok =
        lib.all (x: x) [
          (lib.elem "amd_iommu=on" host.boot.kernelParams)
          (lib.elem "iommu=pt" host.boot.kernelParams)
          (lib.elem "vfio-pci.ids=10de:2204,10de:1aef" host.boot.kernelParams)
          (lib.elem "vfio_pci" host.boot.initrd.kernelModules)
          (lib.elem "nouveau" host.boot.blacklistedKernelModules)
          (!lib.elem "nvidia" host.services.xserver.videoDrivers)
          (!host.hardware.nvidia-container-toolkit.enable)
          (!lib.any (p: lib.hasPrefix "video=" p) host.boot.kernelParams)
          (lib.elem "nvidia" guest.services.xserver.videoDrivers)
          guest.hardware.nvidia.enabled
          (guest.hardware.nvidia.open == true)
          (guest.hardware.nvidia.branch == "stable")
          (guest.hardware.graphics.enable == true)
          (guest.nixpkgs.config.cudaCapabilities == [ "8.6" ])
          (!guest.hardware.nvidia-container-toolkit.enable)
          (map (d: d.path) guest.microvm.devices == [
            "0000:01:00.0"
            "0000:01:00.1"
          ])
        ];
    in
    {
      checks.agents-gpu = pkgs.writeText "check-agents-gpu" (
        if ok then "ok\n" else throw "agents-gpu check failed"
      );
    };
}
