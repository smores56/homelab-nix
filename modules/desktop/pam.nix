{ ... }:
{
  flake.modules.nixos.desktop-pam =
    { config, lib, pkgs, ... }:
    let
      u2fSettings = pin: {
        authfile = "/etc/u2f_mappings";
        cue = true;
        userpresence = 1;
        pinverification = pin;
      };
      sudoAuth = config.security.pam.services.sudo.rules.auth;
    in
    {
      # Public credential handles only; no private key material is committed.
      environment.etc."u2f_mappings" = {
        source = ./files/u2f_mappings;
        mode = "0644";
      };

      environment.systemPackages = [ pkgs.pam_u2f ];

      # Never enable pam_u2f globally: that would add it to sshd and greetd.
      # Each user-facing service gets the rule explicitly below.
      security.pam.u2f.enable = lib.mkForce false;

      security.pam.services.login.u2f.enable = true;
      security.pam.services.login.rules.auth.u2f = {
        enable = lib.mkForce true;
        control = lib.mkForce "sufficient";
        settings = lib.mkForce (u2fSettings 1);
      };

      # Keep the local touch-only U2F gate plus the faillock stack used on the
      # old image when smortress's pam_rssh sudo gate is disabled.
      security.pam.services.sudo = {
        u2f.enable = true;
        logFailures = true;
        rules.auth = {
          faillock = {
            enable = lib.mkForce true;
            control = lib.mkForce "required";
            args = lib.mkForce [
              "preauth"
              "deny=5"
              "unlock_time=300"
            ];
          };
          u2f = {
            enable = lib.mkForce true;
            control = lib.mkForce "[success=2 default=ignore]";
            settings = lib.mkForce (u2fSettings 0);
          };
          unix.control = lib.mkForce "[success=1 default=ignore]";
          faillock_authfail = {
            enable = true;
            order = sudoAuth.unix.order + 100;
            control = "[default=die]";
            modulePath = "${config.security.pam.package}/lib/security/pam_faillock.so";
            args = [
              "authfail"
              "deny=5"
              "unlock_time=300"
            ];
          };
          faillock_authsucc = {
            enable = true;
            order = sudoAuth.unix.order + 200;
            control = "sufficient";
            modulePath = "${config.security.pam.package}/lib/security/pam_faillock.so";
            args = [
              "authsucc"
              "deny=5"
              "unlock_time=300"
            ];
          };
        };
      };

      # polkit's PAM helper looks at the service-level flag to relax its
      # sandbox for /dev/hidraw and ProtectHome.
      security.pam.services.polkit-1.u2f.enable = true;
      security.pam.services.polkit-1.rules.auth.u2f = {
        enable = lib.mkForce true;
        control = lib.mkForce "sufficient";
        settings = lib.mkForce (u2fSettings 0);
      };

      security.polkit.enable = true;
    };
}
