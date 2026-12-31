{ config, inputs, lib, ... }:
let
  commonModule = config.flake.modules.nixos.agent-common;
  collectorsModule = config.flake.modules.nixos.agent-collectors;
in
{
  guests.collectors = {
    address = "10.0.0.25";
    port = 18019;
    domain = null;
    user = null;
    group = null;
    module =
      { ... }:
      {
        imports = [
          collectorsModule
          commonModule
        ];
        homelab.agents.collectors.mail.user = "sam.mohr@fastmail.com";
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
    };
}
