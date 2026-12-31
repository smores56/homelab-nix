{ ... }:
{
  flake.modules.homeManager.agents =
    { config, lib, pkgs, ... }:
    let
      sessionVars = "${config.home.sessionVariablesPackage}/etc/profile.d/hm-session-vars.sh";
      opencodePackage = "${pkgs.opencode}/bin/opencode";

      opencode = pkgs.writeShellApplication {
        name = "opencode";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.jq
        ];
        text = ''
          umask 077

          real=''${OPENCODE_BIN:-${opencodePackage}}
          if [ ! -x "$real" ]; then
            printf 'opencode: no binary at %s\n' "$real" >&2
            exit 1
          fi

          config=''${XDG_CONFIG_HOME:-$HOME/.config}
          state=''${XDG_STATE_HOME:-$HOME/.local/state}
          host=$(uname -n)
          local_url=http://127.0.0.1:49374
          remote_url=''${OPENCODE_REMOTE_URL:-https://agent.stonecat-jazz.ts.net}
          registration=$state/opencode/service.json
          agent_password_file=$config/opencode/remote-password

          # An endpoint the caller names is theirs; do not stack --server on --standalone.
          for arg in "$@"; do
            case $arg in
              --server | --server=* | --standalone) exec "$real" "$@" ;;
            esac
          done

          # These manage this machine's install, service, config or pairing, not a session.
          case ''${1:-} in
            service | upgrade | uninstall | completions | debug | auth | mcp | plugin | pair | serve | acp | reload | --help | -h | --version | -v)
              exec "$real" "$@"
              ;;
          esac

          url=$local_url
          if [ "''${OPENCODE_LOCAL:-0}" != 1 ] && [ "''${OPENCODE_REMOTE:-0}" = 1 ] && [ "$host" != smortress ]; then
            url=$remote_url
          fi

          if [ "$url" = "$local_url" ] && [ "$host" != smortress ]; then
            # The laptop's local endpoint is OpenCode Desktop's shared service;
            # its password is generated into the service registration.
            if [ ! -r "$registration" ]; then
              printf 'opencode: no local OpenCode service registration at %s\n' "$registration" >&2
              exit 1
            fi
            password=$(jq -r '.password // ""' "$registration" 2>/dev/null || true)
            if [ -z "$password" ]; then
              printf 'opencode: no password in %s\n' "$registration" >&2
              exit 1
            fi
            if ! OPENCODE_PASSWORD=$password "$real" --server "$local_url" api server.info >/dev/null 2>&1; then
              printf 'opencode: the local OpenCode server at %s is not answering\n' "$local_url" >&2
              exit 1
            fi
          else
            # The smortress coding guest (and the remote coding server) use the
            # guest's configured OPENCODE_SERVER_PASSWORD.
            if [ ! -r "$agent_password_file" ]; then
              printf 'opencode: no coding-server password at %s\n' "$agent_password_file" >&2
              exit 1
            fi
            password=$(cat "$agent_password_file")
          fi

          OPENCODE_PASSWORD=$password
          export OPENCODE_PASSWORD
          exec "$real" --server "$url" "$@"
        '';
      };

      opencodeLocal = pkgs.writeShellApplication {
        name = "opencode-local";
        text = ''
          OPENCODE_LOCAL=1
          export OPENCODE_LOCAL
          exec ${opencode}/bin/opencode "$@"
        '';
      };

      opencodeAssistant = pkgs.writeShellApplication {
        name = "opencode-assistant";
        runtimeInputs = [ pkgs.coreutils ];
        text = ''
          umask 077

          real=''${OPENCODE_BIN:-${opencodePackage}}
          if [ ! -x "$real" ]; then
            printf 'opencode-assistant: no binary at %s\n' "$real" >&2
            exit 1
          fi

          config=''${XDG_CONFIG_HOME:-$HOME/.config}
          url=''${OPENCODE_ASSISTANT_REMOTE_URL:-https://assistant.stonecat-jazz.ts.net}
          if [ "$(uname -n)" = smortress ]; then
            url=http://127.0.0.1:49376
          fi
          password_file=$config/opencode/assistant-password

          for arg in "$@"; do
            case $arg in
              --server | --server=* | --standalone) exec "$real" "$@" ;;
            esac
          done

          case ''${1:-} in
            service | upgrade | uninstall | completions | debug | auth | mcp | plugin | pair | serve | acp | reload | --help | -h | --version | -v)
              exec "$real" "$@"
              ;;
          esac

          if [ ! -r "$password_file" ]; then
            printf 'opencode-assistant: no assistant-server password at %s\n' "$password_file" >&2
            exit 1
          fi

          OPENCODE_PASSWORD=$(cat "$password_file")
          export OPENCODE_PASSWORD
          exec "$real" --server "$url" "$@"
        '';
      };
    in
    {
      programs.opencode = {
        enable = true;
        settings = {
          shell = "{env:HOME}/.config/shell/opencode/bash";
          worktree.directory = ".worktrees";
          compaction.buffer = "60%";
          experimental.home_memory = true;
        };
        cli = {
          theme.name = "system";
          animations = true;
          session = {
            image_preview = true;
            new_location = "inherit";
            permissions = "autoaccept";
          };
          tabs = {
            scope = "global";
            layout = "vertical";
          };
          experimental.compaction_fold = true;
          scroll.acceleration = true;
          prompt.image_preview = true;
          attention = {
            notifications = true;
            sound = true;
          };
        };
        context = ./files/agents/AGENTS.md;
        skills = {
          agents-run = ../agents/files/skills/agents-run;
          design-brainstorm = ../agents/files/skills/design-brainstorm;
          grill-me = ../agents/files/skills/grill-me;
          research = ../agents/files/skills/research;
          resolve-pr = ../agents/files/skills/resolve-pr;
          review = ../agents/files/skills/review;
          sdlc = ../agents/files/skills/sdlc;
          test-driven-development = ../agents/files/skills/test-driven-development;
        };
      };

      xdg.configFile."shell/opencode/bash" = {
        executable = true;
        text = ''
          #!/bin/sh
          # OpenCode's configured shell: source the shared environment before
          # every non-interactive command; interactive terminals keep the user's shell.
          case ''${1:-} in
            -c)
              env_file=${sessionVars}
              [ -r "$env_file" ] && . "$env_file"
              if [ -z "''${AGENT_BROWSER_CDP:-}" ]; then
                export AGENT_BROWSER_CDP=http://127.0.0.1:9222
              fi
              exec ${pkgs.bash}/bin/bash -c "if command -v wt >/dev/null 2>&1; then eval \"\$(wt config shell init bash)\"; fi''\n$2"
              ;;
            *)
              shell=''${SHELL:-${pkgs.bash}/bin/bash}
              [ "$shell" = "$0" ] && shell=${pkgs.bash}/bin/bash
              exec "$shell" "$@"
              ;;
          esac
        '';
      };

      # OpenCode skips symlinked plugin entrypoints, so copy the two plugin
      # trees into the config directory as real files on every activation.
      home.activation.opencodePlugins = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
        target="${config.xdg.configHome}/opencode/plugins"
        run mkdir -p "$target"
        run rm -rf "$target/idle-compact" "$target/one-coordinator"
        run cp -r ${../agents/files/opencode/plugins}/idle-compact "$target/idle-compact"
        run cp -r ${../agents/files/opencode/plugins}/one-coordinator "$target/one-coordinator"
        run chmod -R u+w "$target/idle-compact" "$target/one-coordinator"
      '';

      home.file.".local/bin/opencode".source = "${opencode}/bin/opencode";
      home.file.".local/bin/opencode".executable = true;
      home.file.".local/bin/opencode-local".source = "${opencodeLocal}/bin/opencode-local";
      home.file.".local/bin/opencode-local".executable = true;
      home.file.".local/bin/opencode-assistant".source = "${opencodeAssistant}/bin/opencode-assistant";
      home.file.".local/bin/opencode-assistant".executable = true;

      home.sessionVariables = {
        OPENCODE_REMOTE_URL = "https://agent.stonecat-jazz.ts.net";
        OPENCODE_ASSISTANT_REMOTE_URL = "https://assistant.stonecat-jazz.ts.net";
      };
    };
}
