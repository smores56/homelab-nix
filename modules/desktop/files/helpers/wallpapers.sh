#!/bin/sh
# Mirror the public wallpaper tree into ~/Pictures/Wallpapers, where Noctalia
# reads it for native rotation. The source is fixed and unauthenticated;
# no Tailscale discovery or post-sync compositor poke is involved. The mirror is
# exact: add images on smortress, not in the local folder.
# WALLPAPERS_SOURCE, WALLPAPERS_RCLONE and WALLPAPERS_DEST override the defaults.
set -eu

source=${WALLPAPERS_SOURCE:-https://wallpapers.sammohr.dev/}
dest=${WALLPAPERS_DEST:-$HOME/Pictures/Wallpapers}
state=${XDG_STATE_HOME:-$HOME/.local/state}/wallpapers

log() { printf 'wallpapers: %s\n' "$*" >&2; }
usage() {
    log "usage: wallpapers [sync]"
    exit 2
}

find_rclone() {
    [ -n "${WALLPAPERS_RCLONE:-}" ] && { printf '%s\n' "$WALLPAPERS_RCLONE"; return 0; }
    rclone_path=$(command -v rclone 2>/dev/null || true)
    [ -n "$rclone_path" ] || return 1
    printf '%s\n' "$rclone_path"
}

remote_url() {
    url=$1
    case $url in
        http://* | https://*) ;;
        *)
            log "WALLPAPERS_SOURCE must be an http(s) URL, not $url"
            return 1
            ;;
    esac
    printf ":http,url='%s':" "$url"
}

# The timer and a manual run must not sync into each other. A directory lock
# avoids needing flock. A dead holder's directory is cleared, so a crashed run
# does not block the next timer.
lock() {
    mkdir -p "$state"
    lockdir=$state/lock.d
    if ! mkdir "$lockdir" 2>/dev/null; then
        holder=$(cat "$lockdir/pid" 2>/dev/null || true)
        if [ -n "$holder" ] && kill -0 "$holder" 2>/dev/null; then
            log "another run holds $lockdir; skipping"
            exit 0
        fi
        rm -rf "$lockdir"
        if ! mkdir "$lockdir" 2>/dev/null; then
            log "another run holds $lockdir; skipping"
            exit 0
        fi
    fi
    printf '%s\n' "$$" >"$lockdir/pid"
    trap 'rm -rf "$lockdir"' EXIT HUP INT TERM
}

sync_mirror() {
    rclone_bin=$(find_rclone) \
        || { log 'rclone is required'; return 1; }
    remote=$(remote_url "$source") || return 1
    mkdir -p "$dest"
    # Probe before syncing, so an unreachable host never empties the mirror.
    # Top-level entries may be directories (the canonical tree groups images by
    # aspect), so a --files-only probe reports an exposed tree as empty.
    if ! listing=$("$rclone_bin" lsf "$remote" --max-depth 1 \
            --contimeout 20s --timeout 240s --retries 2 2>/dev/null); then
        log "cannot list $source; keeping the mirrored set"
        return 1
    fi
    if [ -z "$listing" ]; then
        log "source listing is empty; keeping the mirrored set"
        return 1
    fi
    # Noctalia points one monitor at each aspect folder. A renamed or missing
    # folder would make rclone delete the local copy and leave that monitor
    # with nothing, so refuse the sync instead.
    for aspect in Standard Ultrawide; do
        if ! printf '%s\n' "$listing" | grep -qx "$aspect/"; then
            log "source is missing $aspect/; keeping the mirrored set"
            return 1
        fi
    done
    "$rclone_bin" sync "$remote" "$dest" \
        --contimeout 20s --timeout 780s --retries 2 --stats 0 || return 1
}

case ${1:-sync} in
    sync)
        lock
        sync_mirror
        ;;
    *)
        usage
        ;;
esac
