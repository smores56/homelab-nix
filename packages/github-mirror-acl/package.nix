{
  lib,
  writeShellApplication,
  acl,
  coreutils,
  findutils,
}:

writeShellApplication {
  name = "github-mirror-acl-repair";

  runtimeInputs = [
    acl
    coreutils
    findutils
  ];

  text = ''
    set -euo pipefail
    target=$1
    marker=$2
    extra_user=''${3:-}
    if [ -n "$extra_user" ] && [[ ! $extra_user =~ ^[A-Za-z_][A-Za-z0-9_.-]*$ ]]; then
      echo "github-mirror-acl-repair: invalid extra reader user: $extra_user" >&2
      exit 2
    fi
    marker_dir=$(dirname "$marker")
    mkdir -p "$marker_dir"
    tmp_marker="$marker.tmp"
    pending_marker="$marker.pending"
    trap 'rm -f "$tmp_marker"' EXIT
    scan_started=$(date -u +%s.%N)
    touch "$pending_marker"

    # The marker holds the wall-clock timestamp at which the last successful
    # scan started. ctime, unlike mtime, changes for chmod/setfacl/restore and
    # is not preserved by a restore, so the next incremental scan sees ACLs
    # that were cleared without a content change.
    since=
    if [ -s "$marker" ]; then
      IFS= read -r since < "$marker" || true
    fi
    changed=()
    if [[ $since =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
      changed=(-newerct "@$since")
    fi

    foreign=$(find "$target" ! -uid "$(id -u)" -print -quit)
    if [ -n "$foreign" ]; then
      echo "github-mirror-acl-repair: entry is not owned by uid $(id -u): $foreign" >&2
      exit 1
    fi

    control_paths=(
      "$target/.mirror-write.lock"
      "$target/.github-acl-repair.marker"
      "$target/.github-acl-repair.marker.pending"
      "$target/.github-acl-repair.marker.tmp"
    )
    exclude_expr=()
    for control in "''${control_paths[@]}"; do
      exclude_expr+=(! -path "$control")
    done

    reader_users='u:967:r-x,u:1000:r-x'
    reader_files='u:967:r--,u:1000:r--'
    reader_defaults='d:u:967:r-x,d:u:1000:r-x'
    dir_acl="$reader_users,$reader_defaults"
    file_acl=$reader_files

    # The root directory gets no default ACL so control files do not inherit
    # reader access; the mirror tree below it gets the canonical defaults.
    setfacl --physical --remove-all --modify "$reader_users" -- "$target"
    chmod go-w -- "$target"

    # Remove restored or unrelated ACLs and leave owner/group/other read and
    # execute bits alone; setfacl recalculates the mask only as far as the
    # reader entries require. Clear group/other write so restored files cannot
    # make the mirror writable through base mode bits.
    find "$target" -mindepth 1 -type d "''${changed[@]}" \
      -exec setfacl --physical --remove-all --modify "$dir_acl" -- {} + \
      -perm /022 -exec chmod go-w -- {} +
    find "$target" -type f "''${exclude_expr[@]}" "''${changed[@]}" \
      -exec setfacl --physical --remove-all --modify "$file_acl" -- {} + \
      -perm /022 -exec chmod go-w -- {} +

    for control in "''${control_paths[@]}"; do
      if [ -f "$control" ] && [ ! -L "$control" ]; then
        setfacl --physical --remove-all -- "$control" 2>/dev/null || true
        chmod 0600 -- "$control"
      fi
    done

    if [ -n "$extra_user" ]; then
      extra_scope="$target/github/repositories"
      if [ ! -d "$extra_scope" ] || [ -L "$extra_scope" ]; then
        extra_scope=$target
      fi
      if [ "$extra_scope" != "$target" ]; then
        ancestor=$(dirname "$extra_scope")
        while :; do
          if [ -d "$ancestor" ] && [ ! -L "$ancestor" ]; then
            setfacl --physical --modify "u:$extra_user:r-x" -- "$ancestor"
            chmod go-w -- "$ancestor"
          fi
          [ "$ancestor" = "$target" ] && break
          ancestor=$(dirname "$ancestor")
        done
      fi
      find "$extra_scope" -type d "''${changed[@]}" \
        -exec setfacl --physical --modify "u:$extra_user:r-x,d:u:$extra_user:r-x" -- {} + \
        -perm /022 -exec chmod go-w -- {} +
      find "$extra_scope" -type f "''${changed[@]}" \
        -exec setfacl --physical --modify "u:$extra_user:r--" -- {} + \
        -perm /022 -exec chmod go-w -- {} +
    fi

    printf '%s\n' "$scan_started" > "$tmp_marker"
    mv -f "$tmp_marker" "$marker"
    rm -f "$pending_marker"
  '';

  meta = {
    description = "Repair the read-only assistant/coding ACLs on the GitHub mirror tree";
    license = lib.licenses.mit;
    mainProgram = "github-mirror-acl-repair";
    platforms = lib.platforms.linux;
  };
}
