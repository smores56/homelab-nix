#!/usr/bin/env bash
# Capture the GitHub account into the `github` directory.
#
# github-backup does the capture; this driver owns what the tool does not: the
# directory must be on a real mount, the PAT must stay out of git's configuration and
# out of every argv, and a green exit is not a capture -- the tool exits 0 when
# a clone fails and only logs the repository it skipped.
#
# The tool's tree under -o is repositories/<name>/ with the bare mirror in
# repository/ and the API surface (issues/, pulls/, releases/, wiki/) beside it.
set -euo pipefail
umask 077

root=${GITHUB_CAPTURE_ROOT:-/var/srv/github}
# The raw root is the raw btrfs subvolume mount; the archive is a directory inside it.
raw_root=${GITHUB_CAPTURE_RAW_ROOT:-/var/srv}
out=$root/github
manifest=$out/manifest.json
mountinfo=${GITHUB_CAPTURE_MOUNTINFO:-/proc/self/mountinfo}
owner=${GITHUB_OWNER:-smores56}
acl_repair=${GITHUB_CAPTURE_ACL_REPAIR:-}
acl_target=${GITHUB_CAPTURE_ACL_TARGET:-$root}
acl_marker=${GITHUB_CAPTURE_ACL_MARKER:-$acl_target/.github-acl-repair.marker}
acl_extra_user=${GITHUB_CAPTURE_ACL_EXTRA_USER:-}

tool=${GITHUB_CAPTURE_PATH:-}
version_file=${GITHUB_CAPTURE_VERSION_FILE:-}
stat_bin=${GITHUB_CAPTURE_STAT:-stat}
token_file=${GITHUB_CAPTURE_TOKEN_FILE:-${CREDENTIALS_DIRECTORY:-/run/secrets}/github-token}
log=
tmp_manifest=
repair_on_failure=0

fail() {
  echo "github-capture: $*" >&2
  exit 1
}

repair_acl() {
  [[ -n $acl_repair ]] || return 0
  [[ -d $acl_target ]] || return 0
  if [[ -n $acl_extra_user ]]; then
    "$acl_repair" "$acl_target" "$acl_marker" "$acl_extra_user"
  else
    "$acl_repair" "$acl_target" "$acl_marker"
  fi
}

cleanup() {
  local status=$?
  trap - EXIT
  [[ -n $log ]] && rm -f -- "$log"
  [[ -n $tmp_manifest ]] && rm -f -- "$tmp_manifest"
  if ((status != 0 && repair_on_failure)); then
    repair_acl || echo "github-capture: ACL repair failed after capture failure" >&2
  fi
  exit "$status"
}
trap cleanup EXIT

# Exact field-5 match, like the old zfs-ready guard: a directory that merely
# exists at the mountpoint is how the archive would be written into the root
# filesystem while the subvolume is unmounted, and Restic would back up the
# wrong tree.
is_mountpoint() {
  [[ -r $mountinfo ]] || return 1
  awk -v p="$1" '$5 == p { found = 1 } END { exit !found }' "$mountinfo"
}

[[ -n $tool ]] || fail "GITHUB_CAPTURE_PATH is unset; the wrapper must point at the packaged tool"
[[ -x $tool ]] || fail "$tool is not executable"

# The archive may be its own mount or a directory inside the raw root; that
# mount point keeps the write off the root filesystem.
if ! is_mountpoint "$root" &&
  ! { [[ $root == "$raw_root"/* ]] && is_mountpoint "$raw_root"; }; then
  fail "$root is not a mountpoint and $raw_root is not a mountpoint; refusing to capture into the root filesystem"
fi
if ! read -r root_uid root_gid root_mode < <("$stat_bin" -c '%u %g %a' -- "$root") ||
  [[ -z ${root_mode:-} ]]; then
  fail "cannot read the ownership of $root"
fi
# A mount entry says the kernel has the filesystem mounted, not that the capture
# may use it. Root is refused because a root-owned archive directory means
# something upstream went wrong, and the service must not write root-owned files.
if ((root_uid == 0)); then
  fail "$root is owned by root; the capture runs as the directory's owner and nothing under it may be root's"
fi
if ! ((8#$root_mode & 0200)); then
  fail "$root is not writable by its owner uid $root_uid, the account the capture runs as"
fi

# The secret value is read only for redaction and choosing the token flag; it
# is never passed in argv or written to the archive.
if [[ ! -r $token_file ]]; then
  fail "token file $token_file is missing or unreadable; the unit's LoadCredential did not run"
fi
token=
IFS= read -r token <"$token_file" || true
if [[ -z $token ]]; then
  fail "token file $token_file is empty"
fi

repair_on_failure=1
install -d -m 0700 "$out/repositories"

# The tool's version is content of the package; a manifest that cannot name the
# tool is still a capture, so a missing version is recorded as unknown.
tool_version=unknown
if [[ -n $version_file && -r $version_file ]]; then
  pinned=
  IFS= read -r pinned <"$version_file" || true
  [[ -n $pinned ]] && tool_version=$pinned
fi

# The tool logs tokenised clone URLs when a git call fails, and the journal is
# not where a PAT belongs. Masked by value rather than trusted not to appear.
redact() {
  local secret=$1 line
  while IFS= read -r line; do
    printf '%s\n' "${line//"$secret"/<redacted>}"
  done
}

log=$(mktemp)

# A fine-grained token has its own flag: the tool sends `-t` as classic basic
# auth and `-f` as a bearer token, and a github_pat_ value sent the wrong way is
# a credential the API reads as somebody else's.
token_flag=--token
[[ $token == github_pat_* ]] && token_flag=--token-fine

# Both flags take a file URI, so the token reaches the tool from the credential
# copy and never from this argv. --bare makes each clone a mirror, which is what
# a restore wants. --incremental narrows only the issue and PR fetch, keeping a
# weekly run inside the API budget. The tool excludes forks unless asked, and
# this asks. -P is what makes the token's identity matter: see the guard below.
if ! "$tool" "$owner" \
  -o "$out" "$token_flag" "file://$token_file" -P -F \
  --repositories --bare --lfs \
  --issues --issue-comments --pulls --pull-comments \
  --releases --wikis --gists --discussions \
  --incremental 2>&1 | redact "$token" | tee "$log"; then
  fail "$tool failed; the archive may be incomplete"
fi

# The tool reads /users/<owner>/repos -- public only -- unless the token's own
# login is the owner, because only /user/repos carries private ones. It says so
# once, in a warning, and then captures a public-only archive that looks
# complete: the repositories with no other copy are exactly the ones it leaves
# out.
if grep -qF 'Authenticated user is different from user being backed up' "$log"; then
  fail "the token is not $owner's, so private repositories were not captured; use a token owned by $owner"
fi

# One skip is normal: a wiki enabled with no content. Any other means something
# is missing from an archive that reports success: a repository it cannot
# reach, a resource set it abandons. Two skips are normal -- a wiki with no
# content, and an item --incremental already fetched -- and every other one
# means the archive is missing something the run reports as captured.
skipped=$(grep -E '^Skipping ' "$log" | grep -vE 'wiki|wasn.t modified' || true)
if [[ -n $skipped ]]; then
  echo "github-capture: the tool skipped a resource; the archive is missing it:" >&2
  printf '%s\n' "$skipped" >&2
  exit 1
fi

# A failed git command is the one failure the tool leaves no other trace of: it
# prints the command and its exit code and keeps going. A fetch that hit a
# quota or lost the connection leaves a valid repository whose head simply
# stopped moving, so every such line fails the run.
if grep -qE '^git returned [1-9]' "$log"; then
  echo "github-capture: a git command failed during the capture:" >&2
  grep -E '^git returned [1-9]' "$log" >&2
  exit 1
fi

# A failed clone also leaves a directory, and the tool reports that as success
# too, so every mirror is asked whether git agrees it is one. The check runs as
# the directory owner with no global/system git config and emits name, head and
# ref count as tab-separated rows; an invalid mirror exits non-zero and its
# message is shown to the operator.
verify_script='
set -eu
root=$1
for dir in "$root"/*/repository; do
  [ -d "$dir" ] || continue
  if ! git -C "$dir" rev-parse --git-dir >/dev/null 2>&1; then
    echo "$dir is not a git repository; a clone did not finish" >&2
    exit 1
  fi
  name=${dir%/repository}
  name=${name##*/}
  if head=$(git -C "$dir" rev-parse --verify -q HEAD 2>/dev/null); then
    :
  else
    head=null
  fi
  refs=$(git -C "$dir" for-each-ref 2>/dev/null | wc -l)
  printf "%s\t%s\t%s\n" "$name" "$head" "$refs"
done
'
verify_log=$(mktemp)
if ! verified=$(GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null bash -c "$verify_script" bash "$out/repositories" 2>"$verify_log"); then
  echo "github-capture: the git mirror verification failed:" >&2
  cat "$verify_log" >&2
  rm -f "$verify_log"
  exit 1
fi
rm -f "$verify_log"

# An empty repository has no head and is not a failure. The ref count is what
# separates it from a fetch that broke, for the drill and for the comparison
# below.
count=0
entries=''
while IFS=$'\t' read -r name head refs; do
  [[ -n $name ]] || continue
  if [[ $head == null ]]; then
    value=null
  else
    value="\"$head\""
  fi
  count=$((count + 1))
  [[ -n $entries ]] && entries+=','
  entries+=$'\n'"    \"$name\": {\"head\": $value, \"refs\": $refs}"
done <<<"$verified"

# A capture that found nothing did not capture: the account always has
# repositories, so a zero count means the token lost its scope or every clone
# failed, and a manifest saying so would be a green record of an empty archive.
if ((count == 0)); then
  fail "the capture found no repositories; refusing to record it"
fi

tmp_manifest=$(mktemp "$manifest.XXXXXX")
{
  printf '{\n'
  printf '  "schema_version": 1,\n'
  printf '  "captured_at": "%s",\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  printf '  "tool": "%s",\n' "$tool_version"
  printf '  "repo_count": %d,\n' "$count"
  if [[ -n $entries ]]; then
    printf '  "repos": {%s\n  }\n}\n' "$entries"
  else
    printf '  "repos": {}\n}\n'
  fi
} >"$tmp_manifest"

# The tool cannot tell a broken fetch from an empty repository, and a repository
# deleted upstream simply stops appearing. Both look like a healthy run, so the
# new manifest is compared against the last one before it replaces it: a
# repository that had a head and now has none, or a count that fell, is a
# failure that keeps the last good manifest as the record of the capture.
if ! python3 - "$manifest" "$tmp_manifest" <<'PY'
import json, sys

previous, current = sys.argv[1], sys.argv[2]
try:
    with open(previous, encoding="utf-8") as handle:
        old = json.load(handle)
except FileNotFoundError:
    sys.exit(0)
except (OSError, ValueError) as error:
    print(f"the previous manifest is unreadable: {error}")
    sys.exit(1)
with open(current, encoding="utf-8") as handle:
    new = json.load(handle)

old_repos, new_repos = old.get("repos", {}), new.get("repos", {})
if len(new_repos) < len(old_repos):
    print(f"the repository count fell from {len(old_repos)} to {len(new_repos)}")
    sys.exit(1)
for name, entry in sorted(old_repos.items()):
    if entry.get("head") and not new_repos.get(name, {}).get("head"):
        print(f"{name} had a head and now has none")
        sys.exit(1)
PY
then
  echo "github-capture: refusing to replace the previous manifest; it records the last good capture" >&2
  exit 1
fi

mv -f "$tmp_manifest" "$manifest"
tmp_manifest=
repair_acl || fail "ACL repair failed after capturing the mirrors"
rm -f -- "$log"
log=
echo "github-capture: captured $count repositories into $out"
