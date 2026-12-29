#!/bin/sh
# caffeine-toggle: toggle Noctalia's caffeine idle inhibitor, then ask zjstatus
# to rerun its status command now so the bar cup flips without waiting for the
# next poll.
set -eu

noctalia=${NOCTALIA_BIN:-noctalia}
"$noctalia" msg caffeine-toggle

# Let the toggle land before zjstatus re-reads the new state.
sleep 0.05

zellij=${ZELLIJ_BIN:-$(command -v zellij || true)}
if [ -n "$zellij" ] && [ -x "$zellij" ]; then
    "$zellij" --session main pipe -- 'zjstatus::rerun::command_caffeine' </dev/null >/dev/null 2>&1 || :
fi
