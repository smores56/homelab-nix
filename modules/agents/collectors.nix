{ config, inputs, ... }:
let
  inherit (inputs.nixpkgs) lib;

  commonModule = config.flake.modules.nixos.agent-common;

  mbsyncConfigText =
    cfg: emailDir: ''
      IMAPStore fastmail-remote
      Host ${cfg.mail.host}
      Port ${toString cfg.mail.port}
      User ${cfg.mail.user}
      PassCmd "cat \"$CREDENTIALS_DIRECTORY/${cfg.mail.credential}\""
      AuthMechs LOGIN
      SSLType IMAPS
      PipelineDepth 30

      MaildirStore fastmail-local
      SubFolders Verbatim
      # Trailing slash is required by mbsync: Path is the Maildir root.
      Path ${emailDir}/
      Inbox ${emailDir}/INBOX

      Channel fastmail
      Far :fastmail-remote:
      Near :fastmail-local:
      Patterns *
      Create Near
      SyncState ${cfg.stateDir}/mbsync
      # Download-only: Sync Pull never uploads local flags, moves or deletions
      # to Fastmail, Remove/Expunge Near keeps the local mirror aligned with
      # remote deletes, and SyncState persists isync's journal under state.
      Sync Pull
      Remove Near
      Expunge Near
    '';

  beetsConfigText =
    cfg: ''
      directory: ${cfg.musicDir}
      library: ${cfg.stateDir}/beets/library.db
      plugins: []
      import:
        write: yes
        copy: no
        move: no
        incremental: yes
        resume: no
        quiet_fallback: skip
        timid: no
        log: ${cfg.stateDir}/beets/beet.log
      paths:
        default: $albumartist/$album%aunique{}/$track - $title
        singleton: Non-Album/$artist - $title
        comp: Compilations/$album%aunique{}/$track - $title
    '';

  serviceHardening = {
    NoNewPrivileges = true;
    ProtectSystem = "strict";
    ProtectHome = true;
    PrivateTmp = true;
    ProtectKernelTunables = true;
    ProtectKernelModules = true;
    ProtectControlGroups = true;
    ProtectClock = true;
    ProtectHostname = true;
    LockPersonality = true;
    RestrictRealtime = true;
    RestrictSUIDSGID = true;
    SystemCallArchitectures = "native";
  };

  # isync and vdirsyncer create files/dirs with explicit 0600/0700 modes, which
  # masks inherited ACLs and hides new data from the assistant (uid 967) and
  # smores. Restore the raw-tree ACL entries on collector-owned paths changed
  # since the marker; raw roots and pre-existing smores-owned files are skipped
  # because a non-owner cannot change their ACLs. The scan-start marker keeps
  # changes made during a scan visible to the next pass.
  mkAclRepair =
    pkgs:
    pkgs.writeShellApplication {
      name = "collectors-acl-repair";
      runtimeInputs = [
        pkgs.acl
        pkgs.coreutils
        pkgs.findutils
      ];
      text = ''
        set -euo pipefail
        target=$1
        marker=$2
        mkdir -p "$(dirname "$marker")"
        start_marker="$marker.start"
        touch "$start_marker"
        trap 'rm -f "$start_marker"' EXIT
        changed=()
        if [ -e "$marker" ]; then
          changed=(-newer "$marker")
        fi
        dir_acl='u::rwx,u:1001:rwx,u:967:r-x,u:1000:rwx,g::r-x,m::rwx,o::---,d:u::rwx,d:u:1001:rwx,d:u:967:r-x,d:u:1000:rwx,d:g::r-x,d:m::rwx,d:o::---'
        file_acl='u::rw-,u:1001:rw-,u:967:r--,u:1000:rw-,g::r--,m::rw-,o::---'
        find "$target" -uid "$(id -u)" -type d "''${changed[@]}" \
          -exec setfacl --physical --modify "$dir_acl" -- {} +
        find "$target" -uid "$(id -u)" -type f "''${changed[@]}" \
          -exec setfacl --physical --modify "$file_acl" -- {} +
        mv -f "$start_marker" "$marker"
      '';
    };

  collectorsModule =
    { config, lib, pkgs, ... }:
    let
      cfg = config.homelab.agents.collectors;
      financePackage = cfg.finance.package;
      mbsyncConfig = pkgs.writeText "mbsyncrc" (mbsyncConfigText cfg cfg.emailDir);
      beetsConfig = pkgs.writeText "beets-config.yaml" (beetsConfigText cfg);
      sslCertFile = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
      mounts = dirs: lib.concatStringsSep " " dirs;

      aclRepair = mkAclRepair pkgs;
      repairAcl =
        target: name:
        "${aclRepair}/bin/collectors-acl-repair ${lib.escapeShellArg target} ${lib.escapeShellArg "${cfg.stateDir}/acl-repair/${name}.marker"}";
      repairEmails = repairAcl cfg.emailDir "email";
      repairCalendar = repairAcl cfg.calendarDir "calendar";
      repairFinance = repairAcl cfg.financeDir "finance";
      repairHistory = repairAcl cfg.historyDir "history";
      repairMusic = repairAcl cfg.musicDir "music";
      repairs = [
        {
          enable = cfg.mail.enable;
          target = cfg.emailDir;
          unit = "mbsync.service";
          command = repairEmails;
        }
        {
          enable = cfg.calendar.enable;
          target = cfg.calendarDir;
          unit = "vdirsyncer@fastmail.service";
          command = repairCalendar;
        }
        {
          enable = cfg.finance.enable;
          target = cfg.financeDir;
          unit = "finance.service";
          command = repairFinance;
        }
        {
          enable = cfg.history.enable;
          target = cfg.historyDir;
          unit = "ffsclient-history.service";
          command = repairHistory;
        }
        {
          enable = cfg.beets.enable;
          target = cfg.musicDir;
          unit = "beets-import.service";
          command = repairMusic;
        }
      ];
      enabledRepairs = builtins.filter (repair: repair.enable) repairs;
    in
    {
      options.homelab.agents.collectors = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Enable the outbound-only collectors guest configuration.";
        };

        user = lib.mkOption {
          type = lib.types.str;
          default = "collectors";
          description = "Service user for collector jobs.";
        };

        group = lib.mkOption {
          type = lib.types.str;
          default = "collectors";
          description = "Service group for collector jobs.";
        };

        uid = lib.mkOption {
          type = lib.types.ints.between 1 65535;
          default = 1000;
          description = "Collector uid; keep 1000 to match the data and state directories.";
        };

        gid = lib.mkOption {
          type = lib.types.ints.between 1 65535;
          default = 1000;
          description = "Collector gid; keep 1000 to match the data and state directories.";
        };

        createUser = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Create the collector service user/group.";
        };

        stateDir = lib.mkOption {
          type = lib.types.str;
          default = "/var/lib/state/collectors";
          description = "Persistent collector state directory.";
        };

        emailDir = lib.mkOption {
          type = lib.types.str;
          default = "/srv/email";
          description = "Maildir mirror directory.";
        };

        calendarDir = lib.mkOption {
          type = lib.types.str;
          default = "/srv/calendar";
          description = "Calendar mirror directory.";
        };

        financeDir = lib.mkOption {
          type = lib.types.str;
          default = "/srv/finance";
          description = "SimpleFIN and hledger output directory.";
        };

        historyDir = lib.mkOption {
          type = lib.types.str;
          default = "/srv/history";
          description = "Firefox history snapshot directory.";
        };

        sdlcDir = lib.mkOption {
          type = lib.types.str;
          default = "/srv/sdlc";
          description = "Raw SDLC export directory read by the assistant.";
        };

        musicDir = lib.mkOption {
          type = lib.types.str;
          default = "/srv/music";
          description = "Music library organized by beets.";
        };

        mail = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Enable the download-only Fastmail mbsync service and timer.";
          };
          host = lib.mkOption {
            type = lib.types.str;
            default = "imap.fastmail.com";
            description = "IMAP host.";
          };
          port = lib.mkOption {
            type = lib.types.port;
            default = 993;
            description = "IMAP TLS port.";
          };
          user = lib.mkOption {
            type = lib.types.str;
            default = "user@fastmail.com";
            example = "user@fastmail.com";
            description = "Fastmail account address; set on the host.";
          };
          credential = lib.mkOption {
            type = lib.types.str;
            default = "COLLECTORS_MAIL_PASSWORD";
            description = "Systemd credential name for the Fastmail mail app password.";
          };
        };

        calendar = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Enable the read-only vdirsyncer service and timer.";
          };
          url = lib.mkOption {
            type = lib.types.str;
            default = "https://caldav.fastmail.com/dav/";
            description = "CalDAV collection URL.";
          };
          user = lib.mkOption {
            type = lib.types.str;
            default = cfg.mail.user;
            description = "CalDAV username (defaults to the mail address).";
          };
          credential = lib.mkOption {
            type = lib.types.str;
            default = "COLLECTORS_CAL_PASSWORD";
            description = "Systemd credential name for the Fastmail calendar app password.";
          };
        };

        finance = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Enable the SimpleFIN finance fetch and hledger check.";
          };
          package = lib.mkOption {
            type = lib.types.package;
            default = pkgs.callPackage ../../packages/collectors-finance/package.nix { };
            description = "collectors-finance package.";
          };
          credential = lib.mkOption {
            type = lib.types.str;
            default = "COLLECTORS_SIMPLEFIN_URL";
            description = "Systemd credential name for the SimpleFIN access URL.";
          };
        };

        history = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Enable the Firefox Sync history snapshot service and timer.";
          };
          sessionFile = lib.mkOption {
            type = lib.types.str;
            default = "${cfg.stateDir}/ffs/session.secret";
            description = "Operator-created Firefox Sync session file; absent skips the pass.";
          };
          egressProxy = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = "http://agent-gateway:18012";
            description = "Egress proxy URL used by ffsclient, or null.";
          };
        };

        beets = {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Install the manual beets import service (no timer).";
          };
        };
      };

      config = lib.mkIf cfg.enable {
        users.users.${cfg.user} = lib.mkIf cfg.createUser {
          isSystemUser = true;
          uid = cfg.uid;
          group = cfg.group;
          home = cfg.stateDir;
          createHome = false;
          shell = pkgs.bash;
        };
        users.groups.${cfg.group} = lib.mkIf cfg.createUser {
          gid = cfg.gid;
        };

        systemd.tmpfiles.rules = [
          "d ${cfg.stateDir} 0700 ${cfg.user} ${cfg.group} -"
          "d ${cfg.stateDir}/mbsync 0700 ${cfg.user} ${cfg.group} -"
          "d ${cfg.stateDir}/vdirsyncer 0700 ${cfg.user} ${cfg.group} -"
          "d ${cfg.stateDir}/ffs 0700 ${cfg.user} ${cfg.group} -"
          "d ${cfg.stateDir}/beets 0700 ${cfg.user} ${cfg.group} -"
        ];

        systemd.services.collectors-acl-repair = lib.mkIf (enabledRepairs != [ ]) {
          description = "Repair raw-dataset ACL masks after restrictive-mode collector writes";
          wantedBy = [ "multi-user.target" ];
          before = map (repair: repair.unit) enabledRepairs;
          unitConfig.RequiresMountsFor = [ cfg.stateDir ] ++ map (repair: repair.target) enabledRepairs;
          serviceConfig = serviceHardening // {
            Type = "oneshot";
            User = cfg.user;
            Group = cfg.group;
            UMask = "0077";
            TimeoutStartSec = 3600;
            ExecStart = map (repair: repair.command) enabledRepairs;
            ReadWritePaths = [ cfg.stateDir ] ++ map (repair: repair.target) enabledRepairs;
          };
        };

        systemd.services.mbsync = lib.mkIf cfg.mail.enable {
          description = "Mirror Fastmail folders into ${cfg.emailDir} (download-only)";
          after = [ "network-online.target" ];
          wants = [ "network-online.target" ];
          unitConfig.RequiresMountsFor = mounts [
            cfg.emailDir
            cfg.stateDir
          ];
          environment = {
            SSL_CERT_FILE = sslCertFile;
          };
          serviceConfig = serviceHardening // {
            Type = "oneshot";
            User = cfg.user;
            Group = cfg.group;
            UMask = "0077";
            # Initial full-account Maildir sync takes longer than 15 minutes.
            TimeoutStartSec = 7200;
            ImportCredential = [ cfg.mail.credential ];
            ExecStart = "${pkgs.isync}/bin/mbsync -c ${mbsyncConfig} -a";
            ExecStartPost = repairEmails;
            ReadWritePaths = [
              cfg.emailDir
              cfg.stateDir
            ];
            RestrictAddressFamilies = [
              "AF_INET"
              "AF_INET6"
            ];
          };
        };

        systemd.timers.mbsync = lib.mkIf cfg.mail.enable {
          description = "Every fifteen minutes, mirror Fastmail into ${cfg.emailDir}";
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = "*-*-* *:00/15:00";
            AccuracySec = "1m";
            Persistent = true;
            Unit = "mbsync.service";
          };
        };

        services.vdirsyncer = lib.mkIf cfg.calendar.enable {
          enable = true;
          jobs.fastmail = {
            user = cfg.user;
            group = cfg.group;
            forceDiscover = true;
            timerConfig = {
              OnCalendar = "*-*-* *:00/15:00";
              AccuracySec = "1m";
              Persistent = true;
            };
            config = {
              statusPath = "${cfg.stateDir}/vdirsyncer/status";
              general = { };
              # vdirsyncer rejects a pair and storage sharing a name.
              pairs.fastmail_sync = {
                a = "fastmail";
                b = "local";
                collections = [ "from a" ];
                conflict_resolution = "a wins";
              };
              storages = {
                fastmail = {
                  type = "caldav";
                  url = cfg.calendar.url;
                  username = cfg.calendar.user;
                  "password.fetch" = [
                    "command"
                    "/bin/sh"
                    "-c"
                    "cat \"$CREDENTIALS_DIRECTORY/${cfg.calendar.credential}\""
                  ];
                  read_only = true;
                };
                local = {
                  type = "filesystem";
                  path = cfg.calendarDir;
                  fileext = ".ics";
                };
              };
            };
          };
        };

        systemd.services."vdirsyncer@fastmail" = lib.mkIf cfg.calendar.enable {
          unitConfig.RequiresMountsFor = mounts [
            cfg.calendarDir
            cfg.stateDir
          ];
          environment = {
            SSL_CERT_FILE = sslCertFile;
          };
          serviceConfig = {
            ImportCredential = [ cfg.calendar.credential ];
            ExecStartPost = repairCalendar;
            ReadWritePaths = [
              cfg.calendarDir
              cfg.stateDir
            ];
          };
        };

        systemd.services.finance = lib.mkIf cfg.finance.enable {
          description = "Fetch SimpleFIN data and write the hledger journal in ${cfg.financeDir}";
          after = [ "network-online.target" ];
          wants = [ "network-online.target" ];
          unitConfig.RequiresMountsFor = mounts [
            cfg.financeDir
            cfg.stateDir
          ];
          environment = {
            FINANCE_DIR = cfg.financeDir;
            FINANCE_ACCOUNTS = "${cfg.financeDir}/accounts.json";
            FINANCE_CREDENTIAL_NAME = cfg.finance.credential;
            SSL_CERT_FILE = sslCertFile;
          };
          serviceConfig = serviceHardening // {
            Type = "oneshot";
            User = cfg.user;
            Group = cfg.group;
            UMask = "0077";
            TimeoutStartSec = 300;
            ImportCredential = [ cfg.finance.credential ];
            ExecStart = "${financePackage}/bin/collectors-finance";
            ExecStartPost = [
              repairFinance
              "${pkgs.hledger}/bin/hledger -f ${cfg.financeDir}/finance.journal check"
            ];
            ReadWritePaths = [
              cfg.financeDir
              cfg.stateDir
            ];
            RestrictAddressFamilies = [
              "AF_INET"
              "AF_INET6"
            ];
          };
        };

        systemd.timers.finance = lib.mkIf cfg.finance.enable {
          description = "Daily at 06:30 America/New_York, fetch SimpleFIN into ${cfg.financeDir}";
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = "*-*-* 06:30:00 America/New_York";
            AccuracySec = "1m";
            Persistent = true;
            Unit = "finance.service";
          };
        };

        systemd.services.ffsclient-history = lib.mkIf cfg.history.enable {
          description = "Snapshot Firefox Sync history into ${cfg.historyDir}";
          after = [ "network-online.target" ];
          wants = [ "network-online.target" ];
          unitConfig = {
            ConditionPathExists = cfg.history.sessionFile;
            RequiresMountsFor = mounts [
              cfg.historyDir
              cfg.stateDir
            ];
          };
          environment = {
            HOME = cfg.stateDir;
            SSL_CERT_FILE = sslCertFile;
          }
          // lib.optionalAttrs (cfg.history.egressProxy != null) {
            HTTPS_PROXY = cfg.history.egressProxy;
            HTTP_PROXY = cfg.history.egressProxy;
            NO_PROXY = "localhost,127.0.0.1,::1";
          };
          serviceConfig = serviceHardening // {
            Type = "oneshot";
            User = cfg.user;
            Group = cfg.group;
            UMask = "0077";
            TimeoutStartSec = 300;
            ExecStart = "${lib.getExe pkgs.firefox-sync-client} list history --decoded --format json --minimized-json --sessionfile ${cfg.history.sessionFile} -o ${cfg.historyDir}/history.json";
            ExecStartPost = repairHistory;
            ReadWritePaths = [
              cfg.historyDir
              cfg.stateDir
            ];
            RestrictAddressFamilies = [
              "AF_INET"
              "AF_INET6"
            ];
          };
        };

        systemd.timers.ffsclient-history = lib.mkIf cfg.history.enable {
          description = "Every fifteen minutes, snapshot Firefox Sync history into ${cfg.historyDir}";
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = "*-*-* *:00/15:00";
            AccuracySec = "1m";
            Persistent = true;
            Unit = "ffsclient-history.service";
          };
        };

        systemd.services.beets-import = lib.mkIf cfg.beets.enable {
          description = "Organize and import music into ${cfg.musicDir} with beets";
          after = [ "local-fs.target" ];
          unitConfig = {
            ConditionPathIsDirectory = cfg.musicDir;
            RequiresMountsFor = mounts [
              cfg.musicDir
              cfg.stateDir
            ];
          };
          environment = {
            BEETSDIR = "${cfg.stateDir}/beets";
            HOME = "${cfg.stateDir}/beets";
            PYTHONDONTWRITEBYTECODE = "1";
          };
          serviceConfig = serviceHardening // {
            Type = "oneshot";
            User = cfg.user;
            Group = cfg.group;
            UMask = "0077";
            TimeoutStartSec = 3600;
            ExecStart = "${lib.getExe pkgs.beets} -c ${beetsConfig} import -q ${cfg.musicDir}";
            ExecStartPost = repairMusic;
            ReadWritePaths = [
              cfg.musicDir
              cfg.stateDir
            ];
            RestrictAddressFamilies = [ "AF_UNIX" ];
          };
        };
      };
    };

  testSystem = lib.nixosSystem {
    system = "x86_64-linux";
    modules = [
      collectorsModule
      {
        system.stateVersion = "26.05";
        fileSystems."/" = {
          device = "/dev/null";
          fsType = "ext4";
        };
        boot.loader.grub.enable = false;
        homelab.agents.collectors.mail.user = "owner@example.com";
      }
    ];
  };

  collectors = testSystem.config;
  cfg = collectors.homelab.agents.collectors;
in
{
  guests.collectors = {
    address = "10.0.0.25";
    port = 18019;
    domain = null;
    user = null;
    group = null;
    hostModule = {
      homelab.storage.stateDirs = [
        {
          path = "/var/lib/state/collectors";
          mode = "0750";
          user = "1000";
          group = "1000";
        }
        {
          path = "/var/lib/state/collectors/mbsync";
          mode = "0750";
          user = "1000";
          group = "1000";
        }
        {
          path = "/var/lib/state/collectors/vdirsyncer";
          mode = "0750";
          user = "1000";
          group = "1000";
        }
        {
          path = "/var/lib/state/collectors/ffs";
          mode = "0750";
          user = "1000";
          group = "1000";
        }
        {
          path = "/var/lib/state/collectors/beets";
          mode = "0750";
          user = "1000";
          group = "1000";
        }
      ];
      homelab.backups.jobs.feeds = {
        sources = [
          "/raw/email"
          "/raw/calendar"
          "/raw/finance"
          "/raw/history"
          "/raw/sdlc"
          "/state/collectors"
        ];
      };
      homelab.guestNetwork.egress = [ "collectors" ];
      homelab.guestNetwork.mesh = [
        {
          from = "collectors";
          to = "agent-gateway";
          ports = [ 18012 ];
        }
      ];
    };
    module =
      { ... }:
      {
        imports = [
          collectorsModule
          commonModule
        ];
        homelab.agents.collectors.mail.user = "sam.mohr@fastmail.com";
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
    credentials = {
      fastmail-mail-password = {
        credential = "COLLECTORS_MAIL_PASSWORD";
        sopsFile = ../../secrets/smortress/collectors.yaml;
        key = "collectors-fastmail-mail-password";
        format = "yaml";
      };
      fastmail-calendar-password = {
        credential = "COLLECTORS_CAL_PASSWORD";
        sopsFile = ../../secrets/smortress/collectors.yaml;
        key = "collectors-fastmail-calendar-password";
        format = "yaml";
      };
      simplefin-access-url = {
        credential = "COLLECTORS_SIMPLEFIN_URL";
        sopsFile = ../../secrets/smortress/collectors.yaml;
        key = "collectors-simplefin-access-url";
        format = "yaml";
      };
    };
  };

  flake.modules.nixos.agent-collectors = collectorsModule;

  perSystem = { pkgs, ... }:
    let
      financePkg = pkgs.callPackage ../../packages/collectors-finance/package.nix { };
      joined = x: if builtins.isList x then lib.concatStringsSep " " x else x;
      guestCfg = inputs.self.nixosConfigurations.collectors.config;
      hostCfg = inputs.self.nixosConfigurations.smortress.config;
      wiringCfg = guestCfg.homelab.agents.collectors;
      ifaceFor = name:
        (builtins.head inputs.self.nixosConfigurations.${name}.config.microvm.interfaces).id;
      addressFor = name:
        lib.head (
          lib.splitString "/" (
            builtins.head inputs.self.nixosConfigurations.${name}.config.systemd.network.networks."10-guest".address
          )
        );
      egressRule = name:
        ''iifname "${ifaceFor name}" ip saddr ${addressFor name} ip daddr != 10.0.0.0/24 accept'';
      meshRule = from: to: ports:
        ''iifname "${ifaceFor from}" ip saddr ${addressFor from} ip daddr ${addressFor to} tcp dport { ${lib.concatMapStringsSep ", " toString ports} } accept'';
      credentialFiles = lib.attrByPath [ "microvm" "credentialFiles" ] { } guestCfg;
      expectedCredentials = {
        fastmail-mail-password = {
          credential = "COLLECTORS_MAIL_PASSWORD";
          key = "collectors-fastmail-mail-password";
        };
        fastmail-calendar-password = {
          credential = "COLLECTORS_CAL_PASSWORD";
          key = "collectors-fastmail-calendar-password";
        };
        simplefin-access-url = {
          credential = "COLLECTORS_SIMPLEFIN_URL";
          key = "collectors-simplefin-access-url";
        };
      };
      secretOk = attr:
        let
          name = "collectors-${attr}";
          secret = hostCfg.sops.secrets.${name};
        in
        builtins.hasAttr name hostCfg.sops.secrets
        && secret.key == expectedCredentials.${attr}.key
        && secret.format == "yaml"
        && secret.owner == "microvm"
        && secret.mode == "0400"
        && secret.restartUnits == [ "microvm@collectors.service" ]
        && lib.hasSuffix "secrets/smortress/collectors.yaml" (toString secret.sopsFile);
      credentialOk = attr:
        credentialFiles.${expectedCredentials.${attr}.credential} or null
        == "/run/secrets/collectors-${attr}";
      expectedShares = [
        {
          proto = "virtiofs";
          tag = "state";
          source = "/var/lib/state/collectors";
          mountPoint = "/var/lib/state/collectors";
          readOnly = false;
        }
        {
          proto = "virtiofs";
          tag = "email";
          source = "/var/srv/email";
          mountPoint = "/srv/email";
          readOnly = false;
        }
        {
          proto = "virtiofs";
          tag = "calendar";
          source = "/var/srv/calendar";
          mountPoint = "/srv/calendar";
          readOnly = false;
        }
        {
          proto = "virtiofs";
          tag = "finance";
          source = "/var/srv/finance";
          mountPoint = "/srv/finance";
          readOnly = false;
        }
        {
          proto = "virtiofs";
          tag = "history";
          source = "/var/srv/history";
          mountPoint = "/srv/history";
          readOnly = false;
        }
        {
          proto = "virtiofs";
          tag = "music";
          source = "/var/srv/music";
          mountPoint = "/srv/music";
          readOnly = false;
        }
        {
          proto = "virtiofs";
          tag = "sdlc";
          source = "/var/srv/sdlc";
          mountPoint = "/srv/sdlc";
          readOnly = false;
        }
      ];
      wiringOk =
        lib.all (x: x) [
          (lib.all (rule: lib.elem rule hostCfg.systemd.tmpfiles.rules) [
            "d /var/lib/state/collectors 0750 1000 1000 -"
            "d /var/lib/state/collectors/mbsync 0750 1000 1000 -"
            "d /var/lib/state/collectors/vdirsyncer 0750 1000 1000 -"
            "d /var/lib/state/collectors/ffs 0750 1000 1000 -"
            "d /var/lib/state/collectors/beets 0750 1000 1000 -"
          ])
          (hostCfg.homelab.backups.jobs.feeds.sources == [
            "/raw/email"
            "/raw/calendar"
            "/raw/finance"
            "/raw/history"
            "/raw/sdlc"
            "/state/collectors"
          ])
          (hostCfg.services.restic.backups.feeds-r2.paths == [
            "/raw/email"
            "/raw/calendar"
            "/raw/finance"
            "/raw/history"
            "/raw/sdlc"
            "/state/collectors"
          ])
          (lib.elem "collectors" hostCfg.homelab.guestNetwork.egress)
          (lib.any (
            m: m.from == "collectors" && m.to == "agent-gateway" && m.ports == [ 18012 ]
          ) hostCfg.homelab.guestNetwork.mesh)
          (lib.hasInfix (egressRule "collectors") hostCfg.networking.firewall.extraForwardRules)
          (lib.hasInfix (meshRule "collectors" "agent-gateway" [ 18012 ]) hostCfg.networking.firewall.extraForwardRules)
          (lib.all secretOk (builtins.attrNames expectedCredentials))
          (lib.all credentialOk (builtins.attrNames expectedCredentials))
          (map (s: {
            inherit (s) proto tag source mountPoint readOnly;
          }) guestCfg.microvm.shares == expectedShares)
        ];
      checked = [
        {
          name = "defaults";
          ok =
            cfg.user == "collectors"
            && cfg.uid == 1000
            && cfg.gid == 1000
            && cfg.stateDir == "/var/lib/state/collectors"
            && collectors.users.users.collectors.uid == 1000
            && collectors.users.groups.collectors.gid == 1000;
        }
        {
          name = "mbsync-config";
          ok =
            let
              text = mbsyncConfigText cfg cfg.emailDir;
            in
            lib.hasInfix "Host imap.fastmail.com" text
            && lib.hasInfix "User owner@example.com" text
            && lib.hasInfix "PassCmd \"cat \\\"$CREDENTIALS_DIRECTORY/COLLECTORS_MAIL_PASSWORD\\\"\"" text
            && lib.hasInfix "Sync Pull" text
            && lib.hasInfix "Remove Near" text
            && lib.hasInfix "Expunge Near" text
            && lib.hasInfix "Path /srv/email/" text
            && lib.hasInfix "SyncState /var/lib/state/collectors/mbsync" text;
        }
        {
          name = "mbsync-service";
          ok =
            collectors.systemd.services.mbsync.enable
            && collectors.systemd.services.mbsync.serviceConfig.ImportCredential == [
              "COLLECTORS_MAIL_PASSWORD"
            ]
            && lib.hasInfix "mbsync -c" collectors.systemd.services.mbsync.serviceConfig.ExecStart
            && lib.hasSuffix " -a" collectors.systemd.services.mbsync.serviceConfig.ExecStart
            && lib.elem "timers.target" collectors.systemd.timers.mbsync.wantedBy
            && collectors.systemd.timers.mbsync.timerConfig.OnCalendar == "*-*-* *:00/15:00"
            && collectors.systemd.timers.mbsync.timerConfig.Persistent == true;
        }
        {
          name = "vdirsyncer";
          ok =
            let
              job = collectors.services.vdirsyncer.jobs.fastmail;
            in
            collectors.services.vdirsyncer.enable
            && job.forceDiscover
            && job.config.statusPath == "/var/lib/state/collectors/vdirsyncer/status"
            && !(job.config.pairs ? fastmail)
            && job.config.pairs.fastmail_sync.a == "fastmail"
            && job.config.pairs.fastmail_sync.b == "local"
            && job.config.pairs.fastmail_sync.collections == [ "from a" ]
            && job.config.storages.fastmail.url == "https://caldav.fastmail.com/dav/"
            && job.config.storages.fastmail.username == "owner@example.com"
            && job.config.storages.fastmail.read_only == true
            && job.config.storages.local.path == "/srv/calendar"
            && lib.any (x: lib.hasInfix "CREDENTIALS_DIRECTORY/COLLECTORS_CAL_PASSWORD" x) job.config.storages.fastmail."password.fetch"
            && collectors.systemd.services."vdirsyncer@fastmail".serviceConfig.ImportCredential == [
              "COLLECTORS_CAL_PASSWORD"
            ]
            && lib.hasInfix "vdirsyncer" (joined collectors.systemd.services."vdirsyncer@fastmail".serviceConfig.ExecStart)
            && collectors.systemd.timers."vdirsyncer@fastmail".timerConfig.OnCalendar == "*-*-* *:00/15:00";
        }
        {
          name = "finance";
          ok =
            collectors.systemd.services.finance.enable
            && collectors.systemd.services.finance.serviceConfig.ImportCredential == [
              "COLLECTORS_SIMPLEFIN_URL"
            ]
            && lib.hasSuffix "/bin/collectors-finance" collectors.systemd.services.finance.serviceConfig.ExecStart
            && lib.hasInfix "hledger -f /srv/finance/finance.journal check" (joined collectors.systemd.services.finance.serviceConfig.ExecStartPost)
            && collectors.systemd.timers.finance.timerConfig.OnCalendar == "*-*-* 06:30:00 America/New_York"
            && collectors.systemd.timers.finance.timerConfig.Persistent == true;
        }
        {
          name = "history";
          ok =
            collectors.systemd.services.ffsclient-history.unitConfig.ConditionPathExists == "/var/lib/state/collectors/ffs/session.secret"
            && lib.hasInfix "list history --decoded --format json --minimized-json" collectors.systemd.services.ffsclient-history.serviceConfig.ExecStart
            && lib.hasInfix "--sessionfile /var/lib/state/collectors/ffs/session.secret" collectors.systemd.services.ffsclient-history.serviceConfig.ExecStart
            && lib.hasInfix "-o /srv/history/history.json" collectors.systemd.services.ffsclient-history.serviceConfig.ExecStart
            && collectors.systemd.services.ffsclient-history.environment.HTTPS_PROXY == "http://agent-gateway:18012"
            && collectors.systemd.timers.ffsclient-history.timerConfig.OnCalendar == "*-*-* *:00/15:00";
        }
        {
          name = "beets";
          ok =
            collectors.systemd.services.beets-import.enable
            && !(collectors.systemd.timers ? beets-import)
            && collectors.systemd.services.beets-import.environment.BEETSDIR == "/var/lib/state/collectors/beets"
            && lib.hasInfix "directory: /srv/music" (beetsConfigText cfg)
            && lib.hasInfix "library: /var/lib/state/collectors/beets/library.db" (beetsConfigText cfg);
        }
        {
          name = "acl-repair";
          ok =
            let
              repair = collectors.systemd.services.collectors-acl-repair;
              expected = [
                {
                  target = "/srv/email";
                  marker = "acl-repair/email.marker";
                }
                {
                  target = "/srv/calendar";
                  marker = "acl-repair/calendar.marker";
                }
                {
                  target = "/srv/finance";
                  marker = "acl-repair/finance.marker";
                }
                {
                  target = "/srv/history";
                  marker = "acl-repair/history.marker";
                }
                {
                  target = "/srv/music";
                  marker = "acl-repair/music.marker";
                }
              ];
              hasCommand =
                target: marker: service:
                let
                  post = joined (service.serviceConfig.ExecStartPost or "");
                in
                lib.hasInfix "collectors-acl-repair" post
                && lib.hasInfix target post
                && lib.hasInfix marker post;
              commands = repair.serviceConfig.ExecStart;
            in
            lib.elem "multi-user.target" repair.wantedBy
            && repair.serviceConfig.User == "collectors"
            && repair.serviceConfig.Type == "oneshot"
            && lib.length commands == lib.length expected
            && lib.all (
              item:
              lib.any (cmd: lib.hasInfix item.target cmd && lib.hasInfix item.marker cmd) commands
            ) expected
            && lib.all (unit: lib.elem unit repair.before) [
              "mbsync.service"
              "vdirsyncer@fastmail.service"
              "finance.service"
              "ffsclient-history.service"
              "beets-import.service"
            ]
            && hasCommand "/srv/email" "acl-repair/email.marker" collectors.systemd.services.mbsync
            && hasCommand "/srv/calendar" "acl-repair/calendar.marker" collectors.systemd.services."vdirsyncer@fastmail"
            && hasCommand "/srv/finance" "acl-repair/finance.marker" collectors.systemd.services.finance
            && hasCommand "/srv/history" "acl-repair/history.marker" collectors.systemd.services.ffsclient-history
            && hasCommand "/srv/music" "acl-repair/music.marker" collectors.systemd.services.beets-import;
        }
      ];
      ok = lib.all (c: c.ok) checked;
      failed = map (c: c.name) (builtins.filter (c: !c.ok) checked);
    in
    {
      packages.collectors-finance = financePkg;
      checks.agents-collectors = pkgs.writeText "check-agents-collectors" (
        if ok then "ok\n" else throw "agents-collectors check failed: ${lib.concatStringsSep ", " failed}"
      );
      checks.agents-collectors-wiring =
        if wiringCfg.mail.user != "sam.mohr@fastmail.com" || wiringCfg.calendar.user != "sam.mohr@fastmail.com" then
          throw "agents-collectors-wiring check failed: mail.user=${wiringCfg.mail.user} calendar.user=${wiringCfg.calendar.user}"
        else
          pkgs.writeText "check-agents-collectors-wiring" (
            if wiringOk then "ok\n" else throw "agents-collectors-wiring check failed"
          );
      checks.agents-collectors-finance = pkgs.runCommand "check-agents-collectors-finance" {
        nativeBuildInputs = [
          financePkg
          pkgs.python3
          pkgs.coreutils
        ];
      } ''
        set -euo pipefail
        export HOME="$TMPDIR"
        mkdir -p "$TMPDIR/finance"
        cat > "$TMPDIR/accountset.json" <<'JSON'
        {
          "accounts": [
            {
              "id": "acct-1",
              "name": "Checking",
              "currency": "USD",
              "transactions": [
                {"id": "t-cleared", "posted": 1767225600, "amount": "-12.50", "description": "Cafe", "pending": false},
                {"id": "t-pending", "posted": 1767312000, "amount": "100.00", "description": "Pay", "pending": true},
                {"id": "t-undated", "amount": "1.00", "description": "Unknown", "pending": false}
              ]
            }
          ]
        }
        JSON
        printf '%s\n' '{"acct-1": "assets:bank:checking"}' > "$TMPDIR/finance/accounts.json"
        export FINANCE_DIR="$TMPDIR/finance"
        export FINANCE_ACCOUNTS="$TMPDIR/finance/accounts.json"
        export FINANCE_ACCOUNTS_TEMPLATE="$TMPDIR/missing.json"
        export FINANCE_ACCOUNTSET="$TMPDIR/accountset.json"
        collectors-finance > "$TMPDIR/summary.json"
        python3 - <<'PY'
        import json
        from pathlib import Path
        root = Path(__import__("os").environ["TMPDIR"])
        finance = root / "finance"
        summary = json.loads((root / "summary.json").read_text())
        assert summary == {"accounts": 1, "journal_changed": True, "skipped": 1, "transactions": 3}, summary
        provider = json.loads((finance / "provider.json").read_text())
        assert provider["accounts"][0]["id"] == "acct-1"
        rows = json.loads((finance / "transactions.json").read_text())
        assert len(rows) == 3 and rows[0]["account"] == "assets:bank:checking"
        journal = (finance / "finance.journal").read_text()
        for needle in (
            "account assets:bank:checking",
            "account expenses:unknown",
            "2026-01-01 * Cafe",
            "2026-01-02 ! Pay",
        ):
            assert needle in journal, needle
        assert "Unknown" not in journal
        csv_text = (finance / "transactions.csv").read_text()
        assert "date,status,account_id,account,transaction_id,amount,currency,description,pending" in csv_text
        assert "t-pending" in csv_text
        account_file = finance / "accounts.json"
        assert account_file.read_text() == '{"acct-1": "assets:bank:checking"}\n'
        before = (finance / "finance.journal").stat()
        import subprocess
        result = subprocess.run(["collectors-finance"], capture_output=True, text=True, check=True)
        assert json.loads(result.stdout)["journal_changed"] is False
        assert (finance / "finance.journal").stat().st_ino == before.st_ino
        PY
        touch $out
      '';
      checks.agents-collectors-acl-repair = pkgs.runCommand "check-agents-collectors-acl-repair" {
        nativeBuildInputs = [
          pkgs.acl
          pkgs.coreutils
          pkgs.findutils
          pkgs.gnugrep
        ];
      } ''
        set -euo pipefail
        repair=${mkAclRepair pkgs}/bin/collectors-acl-repair
        root="$TMPDIR/tree"
        marker="$TMPDIR/state/acl-repair/email.marker"
        mkdir -p "$root"
        # The Nix sandbox filesystem may not support POSIX ACLs; exercise the
        # repair whenever it does.
        if setfacl -m u:967:r-x,d:u:967:r-x,u:1000:rwx,d:u:1000:rwx,u:1001:rwx,d:u:1001:rwx,m::rwx,d:m::rwx "$root" 2>/dev/null; then
          mkdir -p "$root/INBOX/cur"
          chmod 700 "$root/INBOX" "$root/INBOX/cur"
          touch "$root/INBOX/cur/msg"
          chmod 600 "$root/INBOX/cur/msg"
          "$repair" "$root" "$marker"
          getfacl -p "$root/INBOX" | grep -qx 'mask::rwx'
          getfacl -p "$root/INBOX" | grep -qx 'user:967:r-x'
          getfacl -p "$root/INBOX" | grep -qx 'default:user:967:r-x'
          getfacl -p "$root/INBOX/cur/msg" | grep -qx 'mask::rw-'
          getfacl -p "$root/INBOX/cur/msg" | grep -qx 'user:967:r--'
          test -f "$marker"
          touch -d '1 hour ago' "$marker"
          mkdir -p "$root/INBOX/new"
          chmod 700 "$root/INBOX/new"
          touch "$root/INBOX/new/msg2"
          chmod 600 "$root/INBOX/new/msg2"
          "$repair" "$root" "$marker"
          getfacl -p "$root/INBOX/new" | grep -qx 'mask::rwx'
          getfacl -p "$root/INBOX/new/msg2" | grep -qx 'mask::rw-'
        fi
        touch $out
      '';
    };
}
