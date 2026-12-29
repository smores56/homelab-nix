#!/bin/sh
# Load the resident YubiKey handles used by the server's pam_rssh sudo gate
# into the persistent laptop ssh-agent. The agent service runs this after the
# socket appears; handles not present yet are left for the next login.
set -eu

sock=${SSH_AUTH_SOCK:-${HOME:?}/.ssh/agent.sock}
wait=${SUDO_CREDENTIAL_WAIT:-100}
tries=0
while [ ! -S "$sock" ] && [ "$tries" -lt "$wait" ]; do
    tries=$((tries + 1))
    sleep 0.1
done
[ -S "$sock" ] || exit 0
SSH_AUTH_SOCK=$sock
export SSH_AUTH_SOCK

loaded=$(ssh-add -L 2>/dev/null || true)
found=0
for key in "$HOME"/.ssh/id_smortress_sudo*; do
    [ -f "$key" ] || continue
    case "$key" in
        *.pub) continue ;;
    esac
    name=${key##*/}
    case "$name" in
        id_smortress_sudo | id_smortress_sudo_[0-9]*) ;;
        *) continue ;;
    esac
    found=1
    if [ -f "$key.pub" ]; then
        read -r key_type key_data _ <"$key.pub" || true
        case "$loaded" in
            *"$key_type $key_data"*) continue ;;
        esac
    fi
    if ! ssh-add "$key" </dev/null; then
        printf 'add-sudo-credential: could not add %s; run: ssh-add %s\n' "$name" "$key" >&2
    fi
done
if [ "$found" -eq 0 ]; then
    printf 'add-sudo-credential: no ~/.ssh/id_smortress_sudo* handle; sudo falls back to the password\n' >&2
fi
