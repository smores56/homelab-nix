{ inputs, config, lib, ... }:
let
  edgeSystem = inputs.nixpkgs.lib.nixosSystem {
    system = "x86_64-linux";
    modules = [
      config.flake.modules.nixos.base
      config.flake.modules.nixos.edge
      {
        networking.hostName = "smoresnet";
      }
    ];
  };
  edge = edgeSystem.config;
  edgeBreakGlassSystem = inputs.nixpkgs.lib.nixosSystem {
    system = "x86_64-linux";
    modules = [
      config.flake.modules.nixos.base
      config.flake.modules.nixos.edge
      {
        networking.hostName = "smoresnet";
        homelab.edge.network.breakGlassPublicSsh = true;
      }
    ];
  };
  edgeBreakGlass = edgeBreakGlassSystem.config;
  host = inputs.self.nixosConfigurations.smoresnet.config;
  site = edgeSystem.pkgs.callPackage ../../packages/edge-site/package.nix { };
  guestDomains = map (g: g.domain) (
    lib.filter (g: g.domain != null) (lib.attrValues config.guests)
  );
in
{
  perSystem = { pkgs, ... }: {
    checks.edge-modules-eval =
      let
        fail = message: throw "edge-modules-eval: ${message}";
      in
      if !(lib.all (a: a.assertion) edge.assertions) then
        fail (lib.concatStringsSep "; " (
          map (a: a.message) (lib.filter (a: !a.assertion) edge.assertions)
        ))
      else if edge.networking.interfaces.eth0.ipv4.addresses != [
        {
          address = "192.236.188.99";
          prefixLength = 26;
        }
      ] then
        fail "static address mismatch"
      else if !(edge.networking.defaultGateway.address == "192.236.188.65" && edge.networking.defaultGateway.interface == "eth0") then
        fail "default gateway mismatch"
      else if edge.networking.firewall.allowedTCPPorts != [ 443 ] then
        fail "public TCP ports are not exactly 443"
      else if edge.networking.firewall.allowedUDPPorts != [ 41641 ] then
        fail "public UDP ports are not exactly 41641"
      else if !edge.networking.firewall.allowPing then
        fail "ping is not enabled"
      else if edge.networking.useDHCP || edge.networking.interfaces.eth0.useDHCP then
        fail "static edge network must not use DHCP"
      else if edge.networking.firewall.interfaces.tailscale0.allowedTCPPorts != [ 22 ] then
        fail "tailscale0 is not SSH-only"
      else if edge.boot.loader.systemd-boot.enable then
        fail "BIOS edge must not enable systemd-boot"
      else if !(edge.boot.loader.grub.enable && edge.boot.loader.grub.devices == [ "/dev/vda" ]) then
        fail "BIOS edge GRUB is not configured on /dev/vda"
      else if edge.services.openssh.settings.PermitRootLogin != "prohibit-password" then
        fail "root SSH is not key-only"
      else if edge.services.openssh.settings.AllowUsers != [ "root" ] then
        fail "SSH is not root-only"
      else if edge.services.openssh.authorizedKeysInHomedir then
        fail "SSH must use authorized_keys.d, not home authorized_keys"
      else if !(edge.services.caddy.enable && !edge.services.caddy.openFirewall) then
        fail "Caddy enable/openFirewall mismatch"
      else if !(lib.all (domain: edge.services.caddy.virtualHosts ? ${domain}) guestDomains) then
        fail "a guest domain is missing its Caddy virtual host"
      else if !(edge.services.caddy.virtualHosts ? "cache.sammohr.dev") then
        fail "cache virtual host is missing"
      else if !(edge.systemd.services ? recovery-reader) then
        fail "recovery-reader service is missing"
      else if !(edge.systemd.services ? recovery-copyparty) then
        fail "recovery-copyparty service is missing"
      else if !(lib.all
        (path: lib.any (k: k.path == path) edge.services.openssh.hostKeys)
        [
          "/etc/ssh/ssh_host_ed25519_key"
          "/etc/ssh/ssh_host_ecdsa_key"
          "/etc/ssh/ssh_host_rsa_key"
        ]) then
        fail "old SSH host key paths are not all configured"
      else
        pkgs.runCommand "check-edge-modules-eval" { } ''
          touch $out
        '';

    checks.edge-break-glass =
      if edgeBreakGlass.networking.firewall.allowedTCPPorts == [ 22 443 ] then
        pkgs.runCommand "check-edge-break-glass" { } ''
          touch $out
        ''
      else
        throw "edge-break-glass: expected [ 22 443 ], got ${builtins.toJSON edgeBreakGlass.networking.firewall.allowedTCPPorts}";

    # Temporary host-level firewall guard for the migration break-glass.
    # Update this expected list (and remove the check) when break-glass is removed.
    checks.edge-host-firewall =
      if host.networking.firewall.allowedTCPPorts == [ 22 443 ] then
        pkgs.runCommand "check-edge-host-firewall" { } ''
          touch $out
        ''
      else
        throw "edge-host-firewall: expected temporary break-glass [ 22 443 ], got ${builtins.toJSON host.networking.firewall.allowedTCPPorts}";

    checks.edge-caddy-config = pkgs.runCommand "check-edge-caddy-config"
      {
        nativeBuildInputs = [
          pkgs.caddy
          pkgs.gnugrep
        ];
      }
      ''
        set -eu
        export HOME="$TMPDIR"
        config=${edge.services.caddy.configFile}
        caddy validate --config "$config" --adapter caddyfile
        grep -q 'admin off' "$config"
        grep -q 'auto_https disable_redirects' "$config"
        grep -q 'key_type p384' "$config"
        grep -q 'protocols tls1.2 tls1.3' "$config"
        grep -q 'disable_http_challenge' "$config"
        grep -q 'forward_auth 127.0.0.1:9898' "$config"
        grep -q 'header_up -Authorization' "$config"
        grep -q '@cache path /nix-cache-info /\*.narinfo /nar/\*' "$config"
        grep -q 'redir https://sammohr.dev{uri} 301' "$config"
        grep -q 'redir https://github.com/smores56/resume/releases/latest/download/samuel-mohr-resume.pdf 302' "$config"
        grep -q 'redir https://github.com/smores56/keyboards 301' "$config"
        grep -q 'respond /.well-known/mta-sts.txt' "$config"
        grep -q 'mode: testing' "$config"
        grep -q "Content-Security-Policy" "$config"
        grep -q 'X-Robots-Tag noindex' "$config"
        grep -q 'Cache-Control "private, no-store"' "$config"
        test -f ${site}/sammohr.dev/index.html
        test -f ${site}/sammohr.dev/collage.jpg
        test -f ${site}/sammohr.dev/collage-small.jpg
        test -f ${site}/style.css
        test -f ${site}/favicon.ico
        test -f ${site}/fonts/work-sans-latin.woff2
        touch $out
      '';

    checks.edge-recovery-units = pkgs.runCommand "check-edge-recovery-units"
      {
        nativeBuildInputs = [ pkgs.gnugrep ];
      }
      ''
        set -eu
        reader=${edge.systemd.units."recovery-reader.service".unit}/recovery-reader.service
        copyparty=${edge.systemd.units."recovery-copyparty.service".unit}/recovery-copyparty.service
        grep -q 'LoadCredential=family-password-hash:' "$reader"
        grep -q 'LoadCredential=restic-password:' "$reader"
        grep -q 'LoadCredential=r2-access-key-id:' "$reader"
        grep -q 'LoadCredential=r2-secret-access-key:' "$reader"
        grep -q 'AmbientCapabilities=CAP_SYS_ADMIN' "$reader"
        grep -q 'DeviceAllow=/dev/fuse rw' "$reader"
        grep -q 'RuntimeDirectory=recovery' "$reader"
        grep -q 'CacheDirectory=recovery' "$reader"
        grep -q -- '--host 127.0.0.1' "$reader"
        grep -q -- '--port 9898' "$reader"
        grep -q -- '-i 127.0.0.1' "$copyparty"
        grep -q -- '-p 3923' "$copyparty"
        grep -q -- '--http-only' "$copyparty"
        grep -q -- '--no-bauth' "$copyparty"
        grep -q -- '-v /run/recovery/view::r' "$copyparty"
        grep -q -- '--hist /var/lib/copyparty/hist' "$copyparty"
        ! grep -q 'recovery.secret.json' "$reader"
        touch $out
      '';

    checks.edge-copyparty-view = pkgs.runCommand "check-edge-copyparty-view"
      {
        nativeBuildInputs = [
          pkgs.copyparty
          pkgs.curl
          pkgs.python3
          pkgs.gnugrep
          pkgs.coreutils
          pkgs.findutils
        ];
      }
      ''
        set -eu
        export HOME="$TMPDIR/home"
        export XDG_CONFIG_HOME="$TMPDIR/config"
        mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$TMPDIR/corpus/state" "$TMPDIR/view" "$TMPDIR/hist"
        printf 'recovery\n' > "$TMPDIR/corpus/state/file.txt"
        ln -s "$TMPDIR/corpus/state" "$TMPDIR/view/state"
        find "$TMPDIR/view" "$TMPDIR/corpus" -mindepth 1 -printf '%p\n' | sort > "$TMPDIR/before"
        copyparty -i 127.0.0.1 -p 3923 --http-only --no-bauth --no-robots \
          --no-thumb --no-html --no-readme --no-logues --no-del --no-mv --unpost 0 \
          --hist "$TMPDIR/hist" -v "$TMPDIR/view::r" > "$TMPDIR/log" 2>&1 &
        pid=$!
        trap 'kill "$pid" 2>/dev/null || true' EXIT
        up=
        i=0
        while [ "$i" -lt 50 ]; do
          if curl -fsS --max-time 2 -o /dev/null http://127.0.0.1:3923/ 2>/dev/null; then
            up=1
            break
          fi
          i=$((i + 1))
          sleep 0.2
        done
        test -n "$up" || { cat "$TMPDIR/log" >&2; exit 1; }
        curl -fsS http://127.0.0.1:3923/state/ | grep -q file.txt
        test "$(curl -fsS http://127.0.0.1:3923/state/file.txt)" = recovery
        test "$(curl -sS -o /dev/null -w '%{http_code}' -r 0-3 http://127.0.0.1:3923/state/file.txt)" = 206
        test "$(curl -sS -o /dev/null -w '%{http_code}' -X PROPFIND -H 'Depth: 1' http://127.0.0.1:3923/state/)" = 207
        curl -fsS -o "$TMPDIR/state.zip" 'http://127.0.0.1:3923/state/?zip'
        python3 -c 'import sys, zipfile; names = zipfile.ZipFile(sys.argv[1]).namelist(); sys.exit(0 if any(n.endswith("file.txt") for n in names) else 1)' "$TMPDIR/state.zip"
        find "$TMPDIR/view" "$TMPDIR/corpus" -mindepth 1 -printf '%p\n' | sort > "$TMPDIR/after"
        cmp -s "$TMPDIR/before" "$TMPDIR/after"
        kill "$pid" 2>/dev/null || true
        touch $out
      '';
  };
}
