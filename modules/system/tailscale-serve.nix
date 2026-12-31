{ config, lib, ... }:
let
  estate = config.homelab.estate;
  serviceName = label: "svc:" + lib.replaceStrings [ "_" ] [ "-" ] label;
  routesForHost =
    host:
    lib.concatLists (
      lib.mapAttrsToList (
        label: service:
        lib.optionals (service.host == host) (
          map (route: {
            inherit (route) protocol port target;
            service = serviceName label;
          }) service.routes
        )
      ) estate.tailscale.services
    );
in
{
  flake.modules.nixos.tailscale-serve =
    { config, lib, pkgs, ... }:
    let
      cfg = config.homelab.tailscaleServe;
      tailscale = config.services.tailscale.package;
      declaredServices = lib.unique (map (route: route.service) cfg.routes);
      declaredServiceList = lib.concatStringsSep " " declaredServices;
      routeCommands = lib.concatMapStringsSep "\n" (
        route: ''
          if ! "$tailscale_bin" serve --bg --service=${lib.escapeShellArg route.service} \
            --${route.protocol}=${toString route.port} ${lib.escapeShellArg route.target}; then
            fail "could not advertise ${route.service} ${route.protocol}/${toString route.port} -> ${route.target}"
          fi
        ''
      ) cfg.routes;
      script = pkgs.writeShellApplication {
        name = "tailscale-serve";
        runtimeInputs = [
          tailscale
          pkgs.coreutils
          pkgs.jq
          pkgs.gawk
        ];
        text = ''
          set -euo pipefail
          tailscale_bin=${lib.escapeShellArg "${tailscale}/bin/tailscale"}

          fail() {
            echo "tailscale-serve: $*" >&2
            exit 1
          }

          # tailscale status exits 0 while tailscaled is still in NoState;
          # wait for Running so Serve has a netmap to configure.
          state=""
          ready=0
          for _ in $(seq 1 60); do
            if state=$("$tailscale_bin" status --json 2>/dev/null | jq -r '.BackendState // ""' 2>/dev/null) \
              && [ "$state" = "Running" ]; then
              ready=1
              break
            fi
            sleep 1
          done
          test "$ready" -eq 1 || fail "tailscaled did not become ready (BackendState=${state:-unknown})"

          ${routeCommands}

          # Match the old host-jobs script: remove retired Service handlers and
          # stale host-port handlers that no declaration owns anymore.
          status=$("$tailscale_bin" serve status --json 2>/dev/null) || {
            echo "tailscale-serve: could not read Serve status; not pruning retired routes" >&2
            status='{}'
          }

          prune_ok=true
          while IFS= read -r port; do
            [[ -n $port ]] || continue
            if ! "$tailscale_bin" serve --https="$port" off; then
              echo "tailscale-serve: could not turn off stale route https/$port" >&2
              prune_ok=false
              break
            fi
          done < <(
            jq -r '[.Web // {} | keys[] | split(":") | last | select(test("^[0-9]+$"))] | unique[]' \
              <<<"$status" 2>/dev/null || true
          )

          while IFS= read -r name; do
            [[ -n $name ]] || continue
            [[ " ${declaredServiceList} " == *" $name "* ]] && continue
            if ! "$tailscale_bin" serve clear "$name"; then
              echo "tailscale-serve: could not clear stale Service $name" >&2
              prune_ok=false
              break
            fi
          done < <(
            jq -r '[.Services // {} | keys[] | sub(":[0-9]+$"; "")] | unique[]' \
              <<<"$status" 2>/dev/null || true
          )
          $prune_ok || fail "Serve could not reconcile a retired route"

          "$tailscale_bin" serve status || true
        '';
      };
    in
    {
      options.homelab.tailscaleServe = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Declare the Tailscale Serve Service routes on this host.";
        };
        routes = lib.mkOption {
          type = lib.types.listOf (
            lib.types.submodule {
              options = {
                service = lib.mkOption {
                  type = lib.types.str;
                  description = "Tailscale Service name, for example svc:photos.";
                };
                protocol = lib.mkOption {
                  type = lib.types.enum [
                    "https"
                    "tcp"
                  ];
                  default = "https";
                  description = "Serve listener protocol.";
                };
                port = lib.mkOption {
                  type = lib.types.port;
                  default = 443;
                  description = "Externally advertised Serve port.";
                };
                target = lib.mkOption {
                  type = lib.types.str;
                  description = "Serve target URL, for example http://10.0.0.2:2283.";
                };
              };
            }
          );
          default = [ ];
          description = "Tailscale Serve Services advertised by this host (derived from homelab.estate.tailscale.services).";
        };
      };

      config = lib.mkMerge [
        {
          homelab.tailscaleServe.routes = routesForHost config.networking.hostName;
        }
        (lib.mkIf (cfg.enable && cfg.routes != [ ]) {
          systemd.services.tailscale-serve = {
            description = "Declare Tailscale Serve routes for homelab services";
            wants = [ "network-online.target" ];
            after = [
              "network-online.target"
              "tailscaled.service"
            ];
            requires = [ "tailscaled.service" ];
            wantedBy = [ "multi-user.target" ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              ExecStart = "${script}/bin/tailscale-serve";
              TimeoutStartSec = 120;
              PrivateTmp = true;
            };
          };
        })
      ];
    };
}
