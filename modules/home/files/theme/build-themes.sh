#!/usr/bin/env bash
# Build every base16 theme variant at build time so theme switching only moves
# symlinks: ghostty/theme, zellij/config.kdl and mitos/themes/active.toml.
set -euo pipefail

schemes_dir=$1
out=$2
home_dir=$3
editor_themes_dir=$4

mkdir -p "$out"

editor_theme() {
  case $1 in
    tokyo-night-dark) printf '%s\n' tokyonight ;;
    tokyo-night-storm) printf '%s\n' tokyonight_storm ;;
    tokyo-night-moon) printf '%s\n' tokyonight_moon ;;
    tokyo-night-light) printf '%s\n' tokyonight_day ;;
    everforest) printf '%s\n' everforest_dark ;;
    gruvbox-dark) printf '%s\n' gruvbox ;;
    gruvbox-light) printf '%s\n' gruvbox_light ;;
    kanagawa-dragon) printf '%s\n' kanagawa-dragon ;;
    *) printf '%s\n' "${1//-/_}" ;;
  esac
}

shopt -s nullglob
for file in "$schemes_dir"/*.yaml; do
  slug=$(basename "$file" .yaml)
  name=
  declare -A colors=()
  ok=1
  while IFS='=' read -r key value; do
    case $key in
      name) name=$value ;;
      base??) colors[$key]=$value ;;
    esac
  done < <(awk '
    function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s); return s }
    function unquote(s, q, rest, idx) {
      s = trim(s)
      if (length(s) >= 1) {
        q = substr(s, 1, 1)
        if (q == "\"" || q == "\047") {
          rest = substr(s, 2)
          idx = index(rest, q)
          if (idx > 0) return substr(rest, 1, idx - 1)
        }
      }
      sub(/[[:space:]]*#.*$/, "", s)
      return trim(s)
    }
    /^name:/ { print "name=" unquote(substr($0, index($0, ":") + 1)) }
    /^[[:space:]]*base[0-9A-Fa-f][0-9A-Fa-f]:/ {
      key = trim(substr($0, 1, index($0, ":") - 1))
      print key "=" unquote(substr($0, index($0, ":") + 1))
    }
  ' "$file")

  for i in 00 01 02 03 04 05 06 07 08 09 0A 0B 0C 0D 0E 0F; do
    value=${colors[base$i]:-}
    if [[ ! $value =~ ^#[0-9A-Fa-f]{6}$ ]]; then
      ok=0
      break
    fi
  done
  ((ok)) || continue
  [[ -n $name ]] || name=$slug

  editor=$(editor_theme "$slug")
  # Only offer schemes Mitos has a built-in theme to inherit from.
  if [[ ! -f "$editor_themes_dir/$editor.toml" ]]; then
    continue
  fi

  dir="$out/$slug"
  mkdir -p "$dir"

  {
    printf '# %s\n' "$name"
    printf 'background = %s\n' "${colors[base00]}"
    printf 'foreground = %s\n' "${colors[base05]}"
    printf 'cursor-color = %s\n' "${colors[base05]}"
    printf 'selection-background = %s\n' "${colors[base05]}"
    printf 'selection-foreground = %s\n' "${colors[base02]}"
    printf 'palette = 0=%s\n' "${colors[base00]}"
    printf 'palette = 1=%s\n' "${colors[base08]}"
    printf 'palette = 2=%s\n' "${colors[base0B]}"
    printf 'palette = 3=%s\n' "${colors[base0A]}"
    printf 'palette = 4=%s\n' "${colors[base0D]}"
    printf 'palette = 5=%s\n' "${colors[base0E]}"
    printf 'palette = 6=%s\n' "${colors[base0C]}"
    printf 'palette = 7=%s\n' "${colors[base05]}"
    printf 'palette = 8=%s\n' "${colors[base03]}"
    printf 'palette = 9=%s\n' "${colors[base08]}"
    printf 'palette = 10=%s\n' "${colors[base0B]}"
    printf 'palette = 11=%s\n' "${colors[base0A]}"
    printf 'palette = 12=%s\n' "${colors[base0D]}"
    printf 'palette = 13=%s\n' "${colors[base0E]}"
    printf 'palette = 14=%s\n' "${colors[base0C]}"
    printf 'palette = 15=%s\n' "${colors[base06]}"
  } > "$dir/ghostty-theme"

  cat > "$dir/zellij-config.kdl" <<EOF
default_shell "fish"
// Sessions, tabs and panes start in the operator's home instead of the cwd of
// whatever launched them (file manager, editor, a subdirectory).
// zellij does not expand ~.
default_cwd "$home_dir"
// A resurrected tab outlives the processes that owned it and leaves stale
// panes behind.
session_serialization false
show_startup_tips false

// One zjstatus bar: current title at the left, tab icons and mode at the right.
default_layout "minimal"

theme "ansi"

// One constant session per machine, so a bare zellij lands where the launchers do.
session_name "main"
attach_to_session true

// A tab left at its default name with one pane shows that pane's title in its
// frame instead of "Tab #N".
pane_frame_style "titles"

ui {
    pane_frames {
        rounded_corners true
        // The bars draw "Zellij (main)"; the name is noise once every machine
        // runs one constant session. Keeps the branding, drops the parens.
        hide_session_name true
    }
}

// The standalone \`zellij terminal\` window. The built-in ansi theme has no
// terminal_colors table, so the active scheme lives here, in the slots
// ~/.config/ghostty/theme uses.
terminal {
    // A command another program opens in Zellij (the app menu's -e, a file
    // manager) lands as a tab in the focused session instead of a new one.
    terminal_requests "existing_session"
    font "CaskaydiaCove NFM"
    // SemiBold reads better than Regular over the translucent background.
    font_weight "semibold"
    opacity 0.9
    blur true
    font_size 12
    theme {
        background "${colors[base00]}"
        black "${colors[base00]}"
        red "${colors[base08]}"
        green "${colors[base0B]}"
        yellow "${colors[base0A]}"
        blue "${colors[base0D]}"
        magenta "${colors[base0E]}"
        cyan "${colors[base0C]}"
        white "${colors[base05]}"
        bright_black "${colors[base03]}"
        bright_red "${colors[base08]}"
        bright_green "${colors[base0B]}"
        bright_yellow "${colors[base0A]}"
        bright_blue "${colors[base0D]}"
        bright_magenta "${colors[base0E]}"
        bright_cyan "${colors[base0C]}"
        bright_white "${colors[base06]}"
    }
}

keybinds {
    normal {
        // Alt+arrows belong to the terminal apps (word jumps).
        unbind "Alt Left" "Alt Right" "Alt Up" "Alt Down" "Ctrl q"

        bind "Ctrl Alt Left"  { MoveFocusOrTab "Left"; }
        bind "Ctrl Alt Right" { MoveFocusOrTab "Right"; }
        bind "Ctrl Alt Down"  { MoveFocus "Down"; }
        bind "Ctrl Alt Up"    { MoveFocus "Up"; }
    }
}
EOF

  cat > "$dir/mitos-active.toml" <<EOF
# Home Manager renders this file for the "$slug" scheme.
inherits = "$editor"
"ui.background" = {}
EOF
done
