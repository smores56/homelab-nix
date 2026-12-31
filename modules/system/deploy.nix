{ inputs, ... }:
{
  flake.modules.nixos.deploy = { config, pkgs, lib, ... }:
    let
      cfg = config.homelab.deploy;
      pingScript = pkgs.writeShellApplication {
        name = "comin-ping";
        runtimeInputs = [ pkgs.coreutils pkgs.curl pkgs.gawk ];
        text = ''
          notify_file=${lib.escapeShellArg cfg.notifyFile}
          notify_key=${lib.escapeShellArg cfg.notifyKey}
          status="''${COMIN_STATUS:-}"
          host="''${COMIN_HOSTNAME:-}"
          generation="''${COMIN_GENERATION:-}"
          git_sha="''${COMIN_GIT_SHA:-}"
          error="''${COMIN_ERROR_MSG:-}"

          if [ ! -r "$notify_file" ]; then
            printf 'comin-ping: notifications file %s is missing or unreadable; not paging\n' "$notify_file" >&2
            exit 0
          fi

          url=$(
            awk -v key="$notify_key" '
              /^[[:space:]]*#/ { next }
              {
                line = $0
                idx = index(line, ":")
                if (idx == 0) next
                k = substr(line, 1, idx - 1)
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", k)
                if (k != key) next
                v = substr(line, idx + 1)
                sub(/[[:space:]]+#.*$/, "", v)
                gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
                if (v != "") {
                  print v
                  exit
                }
              }
            ' "$notify_file" || true
          )
          if [ -z "$url" ]; then
            printf "comin-ping: no '%s' entry in %s; not paging\n" "$notify_key" "$notify_file" >&2
            exit 0
          fi

          case "$status" in
            done) target="$url" ;;
            *) target="''${url%/}/fail" ;;
          esac

          body=$(mktemp)
          trap 'rm -f "$body"' EXIT
          {
            printf 'host: %s\n' "$host"
            printf 'status: %s\n' "$status"
            printf 'generation: %s\n' "$generation"
            printf 'git_sha: %s\n' "$git_sha"
            printf 'error: %s\n' "$error"
          } > "$body"

          escaped=''${target//\\/\\\\}
          escaped=''${escaped//\"/\\\"}
          if ! printf 'url = "%s"\n' "$escaped" |
            curl --config - --fail --silent --show-error --max-time 10 \
              --data-binary "@$body" >/dev/null; then
            printf "comin-ping: failed to send page for '%s' (status %s)\n" "$notify_key" "$status" >&2
          fi
        '';
      };
    in
    {
      imports = [
        inputs.comin.nixosModules.default
        inputs.iets.nixosModules.default
        inputs.sops-nix.nixosModules.sops
      ];

      options.homelab.deploy = {
        notifyFile = lib.mkOption {
          type = lib.types.str;
          default = "/run/secrets/deploy-notify";
          description = "Root-only file with `key: url` healthchecks ping URLs.";
        };
        notifyKey = lib.mkOption {
          type = lib.types.str;
          default = "${config.networking.hostName}-deploy";
          description = "Key in the notifications file for this host's deploy check.";
        };
        pollPeriod = lib.mkOption {
          type = lib.types.ints.positive;
          default = 60;
          description = "Seconds between comin polls of the remote.";
        };
        sopsFile = lib.mkOption {
          type = lib.types.nullOr lib.types.path;
          default = null;
          description = ''
            Host SOPS file holding deploy-notify. Null omits the secret, for
            hosts without sops configuration such as comin-test.
          '';
        };
      };

      config = {
        sops.secrets = lib.mkIf (cfg.sopsFile != null) {
          deploy-notify = {
            sopsFile = cfg.sopsFile;
            format = "yaml";
          };
        };

        iets.classic.enable = true;
        # comin runs as a system service without HOME; iets needs a writable
        # cache to fetch the flake inputs in its locked file.
        systemd.services.comin.environment = {
          HOME = "/var/lib/comin";
          XDG_CACHE_HOME = "/var/lib/comin/cache";
        };
        systemd.tmpfiles.rules = [
          "d /var/lib/comin/cache 0700 root root -"
        ];
        services.comin = {
          enable = true;
          package = inputs.comin.packages.${pkgs.stdenv.hostPlatform.system}.default;
          repositoryType = "nix";
          systemAttr = config.networking.hostName;
          remotes = [
            {
              name = "origin";
              url = "https://github.com/smores56/homelab-nix.git";
              branches = {
                main = {
                  name = "main";
                  operation = "switch";
                };
                testing = {
                  name = "testing-${config.networking.hostName}";
                };
              };
              poller.period = cfg.pollPeriod;
            }
          ];
          exporter.listen_address = "127.0.0.1";
          postDeploymentCommand = "${pingScript}/bin/comin-ping";
        };
      };
    };
}
