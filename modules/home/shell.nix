{ ... }:
{
  flake.modules.homeManager.shell =
    { config, lib, pkgs, ... }:
    let
      home = config.home.homeDirectory;
      sessionVars = "${config.home.sessionVariablesPackage}/etc/profile.d/hm-session-vars.sh";
      ghToken = "${config.xdg.configHome}/gh/token";
      sshSocket = "${home}/.ssh/agent.sock";
      checkout = "${home}/Repos/github.com/smores56/homelab-nix";
      homelabNix = "${config.xdg.configHome}/homelab-nix";

      mkFishPlugin = name: src: pkgs.runCommand "fish-plugin-${name}-hm" { } ''
        mkdir -p "$out"
        for dir in functions conf.d completions; do
          if [ -d "${src}/$dir" ]; then
            ln -s "${src}/$dir" "$out/$dir"
          fi
        done
        if [ -f "${src}/key_bindings.fish" ]; then
          ln -s "${src}/key_bindings.fish" "$out/key_bindings.fish"
        fi
      '';
    in
    {
      xdg.configFile."homelab-nix".source =
        config.lib.file.mkOutOfStoreSymlink checkout;

      home.sessionPath = [
        "${home}/.local/bin"
        "${config.home.profileDirectory}/bin"
      ];

      home.sessionVariables = {
        EDITOR = "ms";
        VISUAL = "ms";
        PAGER = "bat";
        BAT_THEME = "ansi";
        MANPAGER = "sh -c 'col -bx | bat -l man -p'";
        GOPATH = "${config.xdg.dataHome}/go";
        GOMODCACHE = "${config.xdg.cacheHome}/go/mod";
        GOBIN = "${home}/.local/bin";
        SOPS_AGE_BIN = "${pkgs.age}/bin/age";
        SOPS_AGE_KEY_CMD = "${home}/.local/bin/sops-age-key";
        SDLC_REPO = "smores56/ai-sdlc-state";
        AI_SDLC_STATE = "${home}/Repos/github.com/smores56/ai-sdlc-state";
      };

      # zsh reads .zshenv even in non-interactive agent shells; bash and zsh rc
      # files remain user-owned.
      home.file.".zshenv".text = ''
        # Managed by Home Manager.
        unset ZDOTDIR
        if [ -r "${sessionVars}" ]; then
          . "${sessionVars}"
        fi
        if [ -r "${ghToken}" ] && [ -z "''${GH_TOKEN-}" ]; then
          IFS= read -r GH_TOKEN <"${ghToken}" || [ -n "''${GH_TOKEN-}" ]
          export GH_TOKEN
        fi
        if [ -z "''${SSH_AUTH_SOCK-}" ] && [ -S "${sshSocket}" ]; then
          SSH_AUTH_SOCK="${sshSocket}"
          export SSH_AUTH_SOCK
        fi
      '';

      programs.fish = {
        enable = true;
        # The old config had no generated completions; turning them off also
        # avoids running fish in build sandboxes.
        generateCompletions = false;
        plugins = [
          {
            name = "00-pure";
            src = mkFishPlugin "pure" pkgs.fishPlugins.pure.src;
          }
          {
            name = "10-async-prompt";
            src = mkFishPlugin "async-prompt" pkgs.fishPlugins.async-prompt.src;
          }
          {
            name = "20-done";
            src = mkFishPlugin "done" pkgs.fishPlugins.done.src;
          }
        ];

        shellAbbrs = {
          e = "$EDITOR";
          f = "yazi";
          g = "lazygit";
          l = "eza --icons --group-directories-first -lh";
          m = "mkdir -p";
          s = "sdlc list";
          d = ''home-manager switch --flake "$HOMELAB_NIX#$hostname"'';
          dc = "cd ~/Repos/github.com/smores56/homelab-nix";
          gw = "git worktree";
          copy = "fish_clipboard_copy";
          paste = "fish_clipboard_paste";
          ef = ''fd -t f | fzf | read f; and $EDITOR $f'';
          et = ''rg -n . | fzf -d : --nth 3.. | string replace -r '^([^:]+:\d+):.*' '$1' | read f; and $EDITOR $f'';
          w = ''printf "%s\n" root (path basename .worktrees/* 2>/dev/null) | fzf | read -l w; and c (test "$w" = root; and echo .; or echo .worktrees/$w)'';
          r = ''for d in ~/Repos/*/*/*/; set d (path normalize $d); printf "%s\t%s\n" (path basename $d) $d; end | fzf --with-nth 1 | read f; and c (string split -f2 \t $f)'';
          sm = "ssh smortress -t fish";
          sn = "ssh root@smoresnet -t fish";
          a = "opencode";
          al = "opencode-local";
          as = "opencode-assistant";
        };

        functions = {
          fish_title = ''
            if set -q argv[1]
              string shorten -m 30 -- $argv[1]
              return
            end
            fish_prompt_pwd_dir_length=$pure_shorten_window_title_current_directory_length prompt_pwd
          '';

          fish_greeting = "command -q pfetch; and pfetch";

          fish_right_prompt = ''
            contains -- --final-rendering $argv; and return
            set -l state ${config.xdg.stateHome}
            set -l failed 0
            if test -e $state/homelab-nix-apply.failed
              set failed 1
              set_color red
              echo -n "homelab-nix apply failed"
              set_color normal
            end
            set -l checkout ${checkout}
            set -l behind (git -C $checkout rev-list --count 'HEAD..@{u}' 2>/dev/null)
            string match -rq '^\d+$' -- "$behind"; or return
            test "$behind" -gt 0; or return
            test $failed = 1; and echo -n ' '
            set_color yellow
            echo -n "homelab-nix ↑$behind"
            set_color normal
          '';

          sv = {
            description = "print a cbonsai tree sized to the pane";
            body = ''
              if not command -q cbonsai
                printf 'sv: cbonsai is missing\n' >&2
                return 127
              end
              set -l rows (tput lines 2>/dev/null)
              set -l cols (tput cols 2>/dev/null)
              test -n "$rows"; or set rows 24
              test -n "$cols"; or set cols 80
              # Height grows about 0.75 lives, width about 2; both factors leave a margin.
              set -l life (math "min(($cols - 6) / 2, ($rows - 4) * 6 / 5)")
              test $life -lt 10; and set life 10
              test $life -gt 200; and set life 200
              command cbonsai -p -L $life -s (date +%s)
            '';
          };

          gc = {
            description = "clone a repository under the repositories root";
            body = ''
              if test (count $argv) -ne 1
                echo 'usage: gc owner/repo' >&2
                return 2
              end
              set -l parts (string split / -- $argv[1])
              if test (count $parts) -ne 2
                echo 'usage: gc owner/repo' >&2
                return 2
              end
              gh repo clone $argv[1] ${home}/Repos/github.com/$argv[1]
            '';
          };
        };

        shellInit = ''
          if test -r "${ghToken}"
            set -l gh_token (string trim -- (string collect < "${ghToken}"))
            if test -n "$gh_token"
              set -gx GH_TOKEN $gh_token
            end
          end
          if test -z "$SSH_AUTH_SOCK"; and test -S "${sshSocket}"
            set -gx SSH_AUTH_SOCK "${sshSocket}"
          end
        '';

        interactiveShellInit = ''
          set -g HOMELAB_NIX "${homelabNix}"
          set -g async_prompt_functions _pure_prompt_git fish_right_prompt
          # pure probes /proc/1/cgroup for containers, which hidepid hides on smortress.
          set -g pure_enable_container_detection false
          set -g __done_min_cmd_duration 10000
          set -g __done_exclude '^(ms|lazygit|yazi|zellij|bat)\b' '^git (?!push|pull|fetch)'
          set -g pure_shorten_window_title_current_directory_length 1
        '';
      };

      programs.zoxide = {
        enable = true;
        options = [ "--cmd" "c" ];
        enableFishIntegration = true;
        enableBashIntegration = false;
        enableZshIntegration = false;
        enableNushellIntegration = false;
      };
    };
}
