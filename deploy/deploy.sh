#!/usr/bin/env bash
#
# Deploy static files to Dreamhost shared hosting over SFTP.
#
# Each file is uploaded to a temporary name and only then renamed into place,
# so a visitor never sees a half-written page. The previous version is moved
# into .deploy-backups/ on the server before being replaced.
#
# Usage:
#   ./deploy.sh --src ../outputs                  # deploy everything in sites.conf
#   ./deploy.sh --src ../outputs --only jackpot.php
#   ./deploy.sh --src ../outputs --dry-run        # show the plan, connect to nothing
#
# Auth is key-based. Set SSH_KEY to a private key with access to the account,
# or rely on an agent / ~/.ssh/config. Passwords are deliberately unsupported:
# they cannot be supplied non-interactively without leaking into logs.

set -euo pipefail

HOST="${DREAMHOST_HOST:-iad1-shared-b7-01.dreamhost.com}"
USER_NAME="${DREAMHOST_USER:-osotek}"
PORT="${DREAMHOST_PORT:-22}"
KNOWN_HOSTS="${KNOWN_HOSTS:-}"
SSH_KEY="${SSH_KEY:-}"
MANIFEST="${MANIFEST:-$(dirname "$0")/sites.conf}"
SRC=""
ONLY=""
DRY_RUN=0
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
  case "$1" in
    --src)      SRC="${2:?--src needs a directory}"; shift 2 ;;
    --only)     ONLY="${2:?--only needs a filename}"; shift 2 ;;
    --manifest) MANIFEST="${2:?--manifest needs a path}"; shift 2 ;;
    --host)     HOST="${2:?--host needs a value}"; shift 2 ;;
    --user)     USER_NAME="${2:?--user needs a value}"; shift 2 ;;
    --port)     PORT="${2:?--port needs a value}"; shift 2 ;;
    --key)      SSH_KEY="${2:?--key needs a path}"; shift 2 ;;
    --known-hosts) KNOWN_HOSTS="${2:?--known-hosts needs a path}"; shift 2 ;;
    --dry-run)  DRY_RUN=1; shift ;;
    -h|--help)  sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)          die "unknown argument: $1" ;;
  esac
done

[ -n "$SRC" ] || die "--src is required (the directory holding the built files)"
[ -d "$SRC" ] || die "source directory not found: $SRC"
[ -f "$MANIFEST" ] || die "manifest not found: $MANIFEST"

# Parse the manifest, skipping comments and blanks, into three parallel arrays.
sources=(); dirs=(); names=()
while read -r src_name remote_dir remote_name _rest; do
  case "$src_name" in ''|\#*) continue ;; esac
  [ -n "$remote_dir" ] && [ -n "$remote_name" ] \
    || die "malformed manifest line: $src_name $remote_dir $remote_name"
  [ -z "$ONLY" ] || [ "$ONLY" = "$src_name" ] || continue
  sources+=("$src_name"); dirs+=("$remote_dir"); names+=("$remote_name")
done < "$MANIFEST"

[ "${#sources[@]}" -gt 0 ] || die "nothing to deploy${ONLY:+ matching --only $ONLY}"

# Fail before touching the server if any file is missing or empty. A truncated
# upload to a live index.html is far more expensive than a refused deploy.
missing=0
for i in "${!sources[@]}"; do
  f="$SRC/${sources[$i]}"
  if [ ! -f "$f" ]; then
    printf 'missing: %s\n' "$f" >&2; missing=1
  elif [ ! -s "$f" ]; then
    printf 'empty:   %s\n' "$f" >&2; missing=1
  fi
done
[ "$missing" -eq 0 ] || die "refusing to deploy: fix the files above first"

printf 'Deploying %d file(s) to %s@%s\n\n' "${#sources[@]}" "$USER_NAME" "$HOST"

batch="$(mktemp)"
trap 'rm -f "$batch"' EXIT

for i in "${!sources[@]}"; do
  local_file="$SRC/${sources[$i]}"
  remote_dir="${dirs[$i]}"
  remote_name="${names[$i]}"
  tmp="$remote_dir/.upload-tmp.$remote_name.$STAMP"
  size="$(wc -c < "$local_file" | tr -d ' ')"

  if [ "${sources[$i]}" = "$remote_name" ]; then
    printf '  %-26s -> %s/%s (%s bytes)\n' "${sources[$i]}" "$remote_dir" "$remote_name" "$size"
  else
    printf '  %-26s -> %s/%s (%s bytes, renamed)\n' "${sources[$i]}" "$remote_dir" "$remote_name" "$size"
  fi

  # A leading '-' tells sftp to continue if that one command fails, which is
  # what we want for the backup dir (may exist) and the backup itself (the
  # file may not exist yet on a first deploy).
  {
    printf -- '-mkdir %s/.deploy-backups\n' "$remote_dir"
    printf -- 'put %s %s\n' "$local_file" "$tmp"
    printf -- '-rename %s/%s %s/.deploy-backups/%s.%s\n' \
      "$remote_dir" "$remote_name" "$remote_dir" "$remote_name" "$STAMP"
    printf -- 'rename %s %s/%s\n' "$tmp" "$remote_dir" "$remote_name"
    printf -- 'chmod 644 %s/%s\n' "$remote_dir" "$remote_name"
  } >> "$batch"
done

if [ "$DRY_RUN" -eq 1 ]; then
  printf '\n--- dry run, sftp batch that would be sent ---\n'
  cat "$batch"
  exit 0
fi

ssh_opts=(-o BatchMode=yes -o ConnectTimeout=20 -P "$PORT")
[ -n "$SSH_KEY" ] && ssh_opts+=(-o IdentitiesOnly=yes -i "$SSH_KEY")

# Host keys are always verified. On a fresh machine (a CI runner in
# particular) there is no known_hosts yet, so pin the server key first:
#   ssh-keyscan -p 22 iad1-shared-b7-01.dreamhost.com > deploy/known_hosts
# and pass it with --known-hosts. Disabling the check would leave the
# account credentials exposed to whatever answers on port 22.
if [ -n "$KNOWN_HOSTS" ]; then
  [ -f "$KNOWN_HOSTS" ] || die "known_hosts file not found: $KNOWN_HOSTS"
  ssh_opts+=(-o UserKnownHostsFile="$KNOWN_HOSTS" -o StrictHostKeyChecking=yes)
fi

printf '\n'
if sftp "${ssh_opts[@]}" -b "$batch" "$USER_NAME@$HOST"; then
  printf '\nDeploy OK. Previous versions saved as .deploy-backups/<name>.%s\n' "$STAMP"
else
  status=$?
  printf '\nDeploy FAILED (sftp exit %d). Live files were not replaced unless the\n' "$status" >&2
  printf 'failure happened mid-batch; check .deploy-backups/ on the server.\n' >&2
  if [ "$status" -eq 255 ] && [ -z "$KNOWN_HOSTS" ]; then
    printf '\nExit 255 with no --known-hosts usually means the host key is not\n' >&2
    printf 'trusted yet. Pin it with:\n  ssh-keyscan -p %s %s > known_hosts\n' "$PORT" "$HOST" >&2
    printf 'then re-run with --known-hosts known_hosts\n' >&2
  fi
  exit "$status"
fi
