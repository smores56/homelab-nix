{ ... }:
{
  flake.modules.homeManager.git =
    { config, lib, pkgs, ... }:
    let
      reposRoot = "~/Repos";
    in
    {
      programs.git = {
        enable = true;
        ignores = [
          ".worktrees/"
        ];
        includes = [
          { path = "~/.config/git/local.inc"; }
        ];
        # Timers read every registered repo from maintenance.repo, including
        # the untracked local.inc entries written by the post-checkout hook.
        maintenance = {
          enable = true;
          repositories = [ ];
        };
        settings = {
          init = {
            defaultBranch = "main";
            templateDir = "${config.home.homeDirectory}/.config/git/template";
          };
          pull.rebase = true;
          push.autoSetupRemote = true;
          push.default = "upstream";
          fetch.prune = true;
          rebase = {
            autoStash = true;
            autosquash = true;
            updateRefs = true;
          };
          merge = {
            conflictstyle = "zdiff3";
            ff = "only";
          };
          alias.squash = "merge --squash --ff";
          rerere.enabled = true;
          diff = {
            algorithm = "histogram";
            colorMoved = "default";
          };
          difftool.prompt = false;
          pager.difftool = true;
          column.ui = "auto";
          help.autocorrect = "prompt";
          url."https://github.com/".insteadOf = [
            "git@github.com:"
            "ssh://git@github.com/"
          ];
          user = {
            name = "Sam Mohr";
            email = "sam@sammohr.dev";
          };
          ghq.root = reposRoot;
          smores = {
            flow = "local";
            reposRoot = reposRoot;
            reposDepth = 3;
          };
        };
      };

      programs.difftastic = {
        enable = true;
        git = {
          enable = true;
          mode = "both";
        };
      };

      programs.gh = {
        enable = true;
        settings = {
          aliases = {
            co = "pr checkout";
            pv = "pr view";
          };
          editor = "ms";
          git_protocol = "https";
        };
        extensions = [ pkgs.gh-stack ];
        gitCredentialHelper.enable = true;
      };

      programs.ssh = {
        enable = true;
        package = pkgs.openssh;
        enableDefaultConfig = false;
        settings = {
          "*" = {
            ControlMaster = "auto";
            ControlPath = "~/.cache/ssh-%C";
            ControlPersist = "10m";
            IdentityAgent = "~/.1password/agent.sock";
          };
          smortress = {
            HostName = "smortress";
            User = "smores";
            IdentityFile = "~/.ssh/id_smortress";
            IdentitiesOnly = true;
            IdentityAgent = "~/.ssh/agent.sock";
            ForwardAgent = true;
            ControlMaster = "no";
            StrictHostKeyChecking = "accept-new";
          };
          smoresnet = {
            HostName = "smoresnet";
            User = "smores";
            IdentityFile = "~/.ssh/id_smortress";
            IdentitiesOnly = true;
            ForwardAgent = false;
            StrictHostKeyChecking = "accept-new";
          };
        };
      };

      home.file.".config/git/template/hooks/post-checkout" = {
        source = ./files/git/post-checkout;
        executable = true;
      };

      home.activation.sshPermissions = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
        if [ -d "${config.home.homeDirectory}/.ssh" ]; then
          run chmod 0700 "${config.home.homeDirectory}/.ssh"
        fi
        if [ -e "${config.home.homeDirectory}/.ssh/id_smortress" ]; then
          run chmod 0600 "${config.home.homeDirectory}/.ssh/id_smortress"
        fi
      '';
    };
}
