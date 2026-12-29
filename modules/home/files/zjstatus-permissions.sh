cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/zellij"
cache="$cache_dir/permissions.kdl"
mkdir -p "$cache_dir"
tmp="$cache.tmp.$$"
if [ -f "$cache" ]; then
  awk '
    BEGIN { skip = 0 }
    /^[[:space:]]*zjstatus[[:space:]]*\{/ { skip = 1; next }
    skip {
      if ($0 ~ /^[[:space:]]*\}[[:space:]]*$/) skip = 0
      next
    }
    { print }
  ' "$cache" > "$tmp"
else
  : > "$tmp"
fi
if [ -s "$tmp" ]; then
  printf '\n' >> "$tmp"
fi
printf 'zjstatus {\n    ChangeApplicationState\n    ReadApplicationState\n    RunCommands\n}\n' >> "$tmp"
chmod 600 "$tmp"
mv "$tmp" "$cache"
