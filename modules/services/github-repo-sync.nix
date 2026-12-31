{ inputs, lib, ... }:
let
  packageFor = pkgs: pkgs.callPackage ../../packages/github-repo-sync/package.nix { };
  aclRepairFor = pkgs: pkgs.callPackage ../../packages/github-mirror-acl/package.nix { };
in
{
  flake.modules.nixos.github-repo-sync =
    { config, lib, pkgs, ... }:
    let
      cfg = config.homelab.githubRepoSync;
      reposRoot = "${cfg.home}/Repos/github.com/smores56";
    in
    {
      options.homelab.githubRepoSync = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Enable the mirror-only checkout updater service and timer.";
        };
        package = lib.mkOption {
          type = lib.types.package;
          default = packageFor pkgs;
          description = "Checkout updater package.";
        };
        user = lib.mkOption {
          type = lib.types.str;
          default = "smores";
          description = "User running the checkout updater.";
        };
        group = lib.mkOption {
          type = lib.types.str;
          default = "smores";
          description = "Group running the checkout updater.";
        };
        home = lib.mkOption {
          type = lib.types.str;
          default = config.homelab.base.users.smores.home;
          description = "Home whose Repos/github.com/smores56 tree is scanned.";
        };
        mirror = lib.mkOption {
          type = lib.types.str;
          default = "/var/srv/github/github/repositories";
          description = "Read-only mirror base: local path or git:// URL.";
        };
      };

      config = lib.mkIf cfg.enable {
        systemd.services.github-repo-sync = {
          description = "Fast-forward clean GitHub checkouts from the smortress mirror";
          documentation = [ "https://github.com/smores56/homelab-nix" ];
          wants = [ "network-online.target" ];
          after = [
            "network-online.target"
            "local-fs.target"
          ];
          unitConfig.RequiresMountsFor =
            [ cfg.home ] ++ lib.optionals (lib.hasPrefix "/" cfg.mirror) [ cfg.mirror ];
          environment = {
            HOME = cfg.home;
            GITHUB_REPO_SYNC_MIRROR = cfg.mirror;
            GIT_TERMINAL_PROMPT = "0";
            GIT_CONFIG_GLOBAL = "/dev/null";
            GIT_CONFIG_SYSTEM = "/dev/null";
          };
          serviceConfig = {
            Type = "oneshot";
            User = cfg.user;
            Group = cfg.group;
            ExecStart = lib.getExe cfg.package;
            TimeoutStartSec = 3600;
            NoNewPrivileges = true;
            PrivateTmp = true;
            ProtectSystem = "strict";
            ProtectHome = true;
            ProtectProc = "invisible";
            ProcSubset = "pid";
            ProtectKernelTunables = true;
            ProtectKernelModules = true;
            ProtectControlGroups = true;
            ProtectClock = true;
            ProtectHostname = true;
            LockPersonality = true;
            RestrictRealtime = true;
            RestrictSUIDSGID = true;
            SystemCallArchitectures = "native";
            InaccessiblePaths = [
              "-/run/credentials"
              "-/run/secrets"
              "-/run/keys"
              "-${cfg.home}/.ssh"
              "-${cfg.home}/.config"
              "-${cfg.home}/.local"
              "-${cfg.home}/.cache"
              "-${cfg.home}/.gnupg"
              "-${cfg.home}/.password-store"
              "-${cfg.home}/.gitconfig"
              "-${cfg.home}/.git-credentials"
              "-${cfg.home}/.netrc"
              "-${cfg.home}/.bash_history"
              "-${cfg.home}/.zsh_history"
            ];
            ReadWritePaths = [ "-${reposRoot}" ];
          };
        };

        systemd.timers.github-repo-sync = {
          description = "Reconcile GitHub checkouts from the smortress mirror";
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnBootSec = "30s";
            OnCalendar = "*-*-* *:*:00";
            Persistent = true;
            AccuracySec = "5s";
            Unit = "github-repo-sync.service";
          };
        };
      };
    };

  perSystem = { pkgs, ... }:
    let
      package = packageFor pkgs;
      aclRepair = aclRepairFor pkgs;
      server = inputs.self.nixosConfigurations.smortress.config;
      laptop = inputs.self.nixosConfigurations.smorespro.config;
      edge = inputs.self.nixosConfigurations.smoresnet.config;
      codingGuest = inputs.self.nixosConfigurations.agent-coding.config;
      assistantGuest = inputs.self.nixosConfigurations.agent-assistant.config;

      hasUpdater =
        cfg:
        let
          svc = cfg.systemd.services.github-repo-sync;
          timer = cfg.systemd.timers.github-repo-sync;
          reposRoot = "${svc.environment.HOME}/Repos/github.com/smores56";
        in
        svc.serviceConfig.Type == "oneshot"
        && lib.hasSuffix "/bin/github-repo-sync" svc.serviceConfig.ExecStart
        && svc.serviceConfig.NoNewPrivileges == true
        && svc.serviceConfig.PrivateTmp == true
        && svc.serviceConfig.ProtectSystem == "strict"
        && svc.serviceConfig.ProtectHome == true
        && lib.elem "-/run/credentials" svc.serviceConfig.InaccessiblePaths
        && lib.elem "-/run/secrets" svc.serviceConfig.InaccessiblePaths
        && lib.elem svc.environment.HOME svc.unitConfig.RequiresMountsFor
        && svc.environment.GIT_CONFIG_GLOBAL == "/dev/null"
        && svc.environment.GIT_CONFIG_SYSTEM == "/dev/null"
        && svc.environment.GIT_TERMINAL_PROMPT == "0"
        && svc.serviceConfig.ReadWritePaths == [ "-${reposRoot}" ]
        && !(svc.serviceConfig ? LoadCredential)
        && !(svc.serviceConfig ? ImportCredential)
        && lib.all (
          name: !(lib.hasInfix "TOKEN" name || lib.hasInfix "SECRET" name)
        ) (builtins.attrNames svc.environment)
        && timer.wantedBy == [ "timers.target" ]
        && timer.timerConfig.OnBootSec == "30s"
        && timer.timerConfig.OnCalendar == "*-*-* *:*:00"
        && timer.timerConfig.Persistent == true
        && timer.timerConfig.Unit == "github-repo-sync.service";

      serverSvc = server.systemd.services.github-repo-sync;
      laptopSvc = laptop.systemd.services.github-repo-sync;
      edgeSvc = edge.systemd.services.github-repo-sync;
      codingSvc = codingGuest.systemd.services.github-repo-sync;
      codingShareOk = lib.any (
        share:
        share.proto == "virtiofs"
        && share.tag == "github-mirror"
        && share.source == "/var/srv/github/github/repositories"
        && share.mountPoint == "/srv/github"
        && (share.readOnly or false) == true
      ) codingGuest.microvm.shares;

      check = ok: msg: { inherit ok msg; };
      namedChecks = [
        (check (hasUpdater server) "smortress updater service/timer")
        (check (serverSvc.serviceConfig.User == "smores" && serverSvc.serviceConfig.Group == "smores")
          "smortress updater user/group")
        (check (serverSvc.environment.HOME == "/var/home/smores") "smortress updater HOME")
        (check (serverSvc.environment.GITHUB_REPO_SYNC_MIRROR == "/var/srv/github/github/repositories")
          "smortress updater local mirror")
        (check (serverSvc.unitConfig.RequiresMountsFor == [ "/var/home/smores" "/var/srv/github/github/repositories" ])
          "smortress updater mirror mount ordering")
        (check (hasUpdater laptop) "smorespro updater service/timer")
        (check (laptopSvc.serviceConfig.User == "smores" && laptopSvc.serviceConfig.Group == "smores")
          "smorespro updater user/group")
        (check (laptopSvc.environment.HOME == "/var/home/smores") "smorespro updater HOME")
        (check (laptopSvc.environment.GITHUB_REPO_SYNC_MIRROR == "git://github-mirror.stonecat-jazz.ts.net:9418")
          "smorespro updater tailnet mirror URL")
        (check (hasUpdater edge) "smoresnet updater service/timer")
        (check (edgeSvc.serviceConfig.User == "smores" && edgeSvc.serviceConfig.Group == "smores")
          "smoresnet updater user/group")
        (check (edgeSvc.environment.HOME == "/var/home/smores") "smoresnet updater HOME")
        (check (edgeSvc.environment.GITHUB_REPO_SYNC_MIRROR == "git://github-mirror.stonecat-jazz.ts.net:9418")
          "smoresnet updater tailnet mirror URL")
        (check (hasUpdater codingGuest) "agent-coding updater service/timer")
        (check (codingSvc.serviceConfig.User == "coding" && codingSvc.serviceConfig.Group == "coding")
          "agent-coding updater user/group")
        (check (codingSvc.environment.HOME == "/var/lib/state/agent/coding") "agent-coding updater HOME")
        (check (codingSvc.environment.GITHUB_REPO_SYNC_MIRROR == "/srv/github")
          "agent-coding updater read-only mirror path")
        (check (codingSvc.unitConfig.RequiresMountsFor == [ "/var/lib/state/agent/coding" "/srv/github" ])
          "agent-coding updater mirror mount ordering")
        (check codingShareOk "agent-coding read-only mirror share")
        (check (lib.all (share: share.source != "/var/srv/github") codingGuest.microvm.shares)
          "agent-coding must not mount the whole raw github tree")
        (check (!(assistantGuest.systemd.services ? github-repo-sync)) "agent-assistant has no updater service")
        (check (!(assistantGuest.systemd.timers ? github-repo-sync)) "agent-assistant has no updater timer")
        (check
          (lib.all (p: (p.pname or "") != "github-repo-sync") assistantGuest.environment.systemPackages)
          "agent-assistant has no updater package")
        (check (server.homelab.tailscaleServe.routes != [ ]) "host Tailscale routes exist")
        (check
          (lib.any (
            route:
            route.service == "svc:github-mirror"
            && route.protocol == "tcp"
            && route.port == 9418
            && route.target == "tcp://127.0.0.1:9418"
          ) server.homelab.tailscaleServe.routes)
          "smortress advertises the read-only git mirror route")
      ];
      failed = builtins.filter (c: !c.ok) namedChecks;
    in
    {
      packages.github-repo-sync = package;
      checks.github-repo-sync-package = package;
      checks.service-github-repo-sync =
        if failed == [ ] then
          pkgs.writeText "check-service-github-repo-sync" "ok\n"
        else
          throw "service-github-repo-sync check failed: ${lib.concatMapStringsSep "; " (c: c.msg) failed}";
      checks.github-mirror-acl-repair = pkgs.runCommand "check-github-mirror-acl-repair" {
        nativeBuildInputs = [
          pkgs.acl
          pkgs.bash
          pkgs.coreutils
          pkgs.findutils
          pkgs.gnugrep
          pkgs.gnused
        ];
      } ''
        set -euo pipefail
        repair=${aclRepair}/bin/github-mirror-acl-repair
        grep -Fq -- '--remove-all --modify' "$repair"
        grep -Fq -- '-newerct' "$repair"
        root="$TMPDIR/tree"
        marker="$TMPDIR/state/acl.marker"
        mkdir -p "$root/repo/repository" "$(dirname "$marker")"
        if setfacl -m u:967:r-x,u:1000:r-x,d:u:967:r-x,d:u:1000:r-x,u:1001:rwx,d:u:1001:rwx,m::rwx,d:m::rwx "$root" 2>/dev/null; then
          chmod 700 "$root/repo" "$root/repo/repository"
          touch "$root/repo/repository/obj"
          chmod 600 "$root/repo/repository/obj"
          printf '#!/bin/sh\n' > "$root/repo/repository/hook"
          chmod 755 "$root/repo/repository/hook"
          setfacl -m u:967:rwx,g:1000:rwx,u:1001:rwx,m::rwx "$root/repo/repository/hook"
          "$repair" "$root" "$marker"
          getfacl -n -p "$root/repo" | grep -x 'user:967:r-x' >/dev/null
          getfacl -n -p "$root/repo" | grep -x 'user:1000:r-x' >/dev/null
          getfacl -n -p "$root/repo" | grep -x 'default:user:967:r-x' >/dev/null
          getfacl -n -p "$root/repo" | grep -x 'default:user:1000:r-x' >/dev/null
          if getfacl -n -p "$root/repo" | grep -E '^(user|group):(967|1000):.*w' >/dev/null; then exit 1; fi
          if getfacl -n -p "$root/repo" | grep -E '^user:1001:' >/dev/null; then exit 1; fi
          getfacl -n -p "$root/repo/repository/obj" | grep -x 'user:967:r--' >/dev/null
          getfacl -n -p "$root/repo/repository/obj" | grep -x 'user:1000:r--' >/dev/null
          if getfacl -n -p "$root/repo/repository/obj" | grep -E '^(user|group):(967|1000):.*w' >/dev/null; then exit 1; fi
          test "$(stat -c %a "$root/repo/repository/hook")" = 755
          getfacl -n -p "$root/repo/repository/hook" | grep -x 'user:967:r--' >/dev/null
          if getfacl -n -p "$root/repo/repository/hook" | grep -E '^(group:(1000|1001)|user:1001):|^user:(967|1000):.*w' >/dev/null; then exit 1; fi
          grep -Eq '^[0-9]+(\.[0-9]+)?$' "$marker"
          sleep 0.05
          touch -d '2030-01-01' "$marker"
          chmod 700 "$root/repo"
          "$repair" "$root" "$marker"
          getfacl -n -p "$root/repo" | grep -x 'user:967:r-x' >/dev/null
          getfacl -n -p "$root/repo" | grep -x 'user:1000:r-x' >/dev/null
          getfacl -n -p "$root/repo" | grep -x 'default:user:967:r-x' >/dev/null
          test "$(stat -c %a "$root/repo/repository/hook")" = 755
        else
          shim="$TMPDIR/shim"
          mkdir -p "$shim"
          cat > "$shim/setfacl" <<'EOF'
#!${pkgs.bash}/bin/bash
printf '%s\n' "$*" >> "$SETFACL_LOG"
EOF
          chmod +x "$shim/setfacl"
          sed '/^export PATH=/d' "$repair" > "$TMPDIR/repair-under-test"
          fake_root="$TMPDIR/fake-tree"
          fake_repo="$fake_root/github/repositories/repo"
          fake_marker="$TMPDIR/fake-state/acl.marker"
          mkdir -p "$fake_repo" "$fake_root/github/issues" "$(dirname "$fake_marker")"
          touch "$fake_repo/old" "$fake_root/github/issues/issue" "$fake_root/.mirror-write.lock"
          chmod 640 "$fake_root/.mirror-write.lock"
          export SETFACL_LOG="$TMPDIR/setfacl.log"
          PATH="$shim:$PATH" bash "$TMPDIR/repair-under-test" "$fake_root" "$fake_marker" github-mirror
          grep -Fq -- '--physical --remove-all --modify u:967:r-x,u:1000:r-x -- ' "$SETFACL_LOG"
          grep -Fq -- '--physical --remove-all --modify u:967:r-x,u:1000:r-x,d:u:967:r-x,d:u:1000:r-x -- ' "$SETFACL_LOG"
          grep -Fq -- '--physical --remove-all --modify u:967:r--,u:1000:r-- -- ' "$SETFACL_LOG"
          grep -Fq -- '--physical --modify u:github-mirror:r-x,d:u:github-mirror:r-x -- ' "$SETFACL_LOG"
          grep -Fq -- '--physical --modify u:github-mirror:r-- -- ' "$SETFACL_LOG"
          grep -Fq -- "$fake_repo/old" "$SETFACL_LOG"
          test "$(stat -c %a "$fake_root/.mirror-write.lock")" = 600
          extra_lines=$(grep -F -- 'u:github-mirror' "$SETFACL_LOG")
          if grep -Fq -- "$fake_root/.mirror-write.lock" <<<"$extra_lines"; then exit 1; fi
          if grep -Fq -- "$fake_root/github/issues/issue" <<<"$extra_lines"; then exit 1; fi
          grep -Eq '^[0-9]+(\.[0-9]+)?$' "$fake_marker"
          test ! -e "$fake_marker.pending"
          sleep 0.05
          touch "$fake_repo/new"
          : > "$SETFACL_LOG"
          PATH="$shim:$PATH" bash "$TMPDIR/repair-under-test" "$fake_root" "$fake_marker" github-mirror
          grep -Fq -- "$fake_repo/new" "$SETFACL_LOG"
          if grep -Fq -- "$fake_repo/old" "$SETFACL_LOG"; then exit 1; fi
          if PATH="$shim:$PATH" bash "$TMPDIR/repair-under-test" "$fake_root" "$fake_marker" 'bad:user' >/dev/null 2>&1; then exit 1; fi
        fi
        touch $out
      '';
    };
}
