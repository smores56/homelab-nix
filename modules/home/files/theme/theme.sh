# Switch the active color scheme. Every scheme is built into the immutable
# bundle; switching only repoints symlinks, so it needs no Nix rebuild.

theme_bundle=${THEME_BUNDLE:?}
default_scheme=rose-pine-moon
state_dir=${XDG_STATE_HOME:-$HOME/.local/state}/theme
state_file=$state_dir/scheme.yaml
config_dir=${XDG_CONFIG_HOME:-$HOME/.config}

usage='usage: theme [list | current | set <slug> | ensure], or no argument to pick'

die() {
  printf 'theme: %s\n' "$*" >&2
  exit 1
}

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

list() {
  find "$theme_bundle" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort
}

state_slug() {
  [ -f "$state_file" ] || return 0
  sed -n 's/^slug: *"\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$state_file"
}

current() {
  if [ -f "$state_file" ]; then
    slug=$(state_slug)
    [ -n "$slug" ] || die "$state_file names no slug"
    printf '%s\n' "$slug"
  else
    printf '%s\n' "$default_scheme"
  fi
}

link_scheme() {
  local slug=$1 dir="$theme_bundle/$1"
  [ -d "$dir" ] || die "unknown scheme: $slug"
  mkdir -p "$config_dir/ghostty" "$config_dir/zellij" "$config_dir/mitos/themes"
  ln -sfn "$dir/ghostty-theme" "$config_dir/ghostty/theme"
  ln -sfn "$dir/zellij-config.kdl" "$config_dir/zellij/config.kdl"
  ln -sfn "$dir/mitos-active.toml" "$config_dir/mitos/themes/active.toml"
}

reload() {
  local uid
  uid=$(id -u)
  pkill -USR1 -U "$uid" -x ms 2>/dev/null || true
  pkill -USR2 -U "$uid" -x ghostty 2>/dev/null || true
}

write_state() {
  local slug=$1 tmp
  mkdir -p "$state_dir"
  tmp="$state_file.tmp.$$"
  printf 'editor: %s\nslug: "%s"\n' "$(editor_theme "$slug")" "$slug" > "$tmp"
  mv "$tmp" "$state_file"
}

set_scheme() {
  local slug=$1
  link_scheme "$slug"
  write_state "$slug"
  reload
}

ensure() {
  local slug
  slug=$(state_slug 2>/dev/null || true)
  if [ -z "$slug" ] || [ ! -d "$theme_bundle/$slug" ]; then
    slug=$default_scheme
    write_state "$slug"
  elif [ ! -f "$state_file" ]; then
    write_state "$slug"
  fi
  link_scheme "$slug"
}

pick() {
  local before start chosen
  before=$(current)
  start=$(list | awk -v s="$before" '$0 == s { print NR; exit }')
  start=${start:-1}
  if chosen=$(list | fzf --prompt 'theme> ' \
    --bind "load:pos($start)" \
    --bind "focus:execute-silent($0 __preview {})"); then
    set_scheme "$chosen"
  else
    link_scheme "$before"
    reload
  fi
}

case ${1:-} in
  '') pick ;;
  list) list ;;
  current) current ;;
  set) set_scheme "${2:?$usage}" ;;
  ensure) ensure ;;
  __preview) link_scheme "${2:?$usage}" ; reload ;;
  *) die "$usage" ;;
esac
