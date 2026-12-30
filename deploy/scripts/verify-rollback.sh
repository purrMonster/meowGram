#!/bin/sh
set -eu
repo=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
temp_root=$(CDPATH= cd -- "${TMPDIR:-/tmp}" && pwd -P)
scratch=$(mktemp -d "$temp_root/meowgram-rollback-XXXXXXXX")
project="meowgram-rollback-$$"
cleanup() {
 status=$?
 trap - 0 HUP INT TERM
 docker compose -p "$project" -f "$repo/deploy/rollback.compose.yml" down --volumes --remove-orphans || status=1
 # Only this invocation's absolute temporary child may be recursively removed.
 if [ "$(dirname -- "$scratch")" != "$temp_root" ]; then
  echo 'Unsafe cleanup path.' >&2
  exit 1
 fi
 case "$(basename -- "$scratch")" in
  meowgram-rollback-????????) rm -rf -- "$scratch" || status=1 ;;
  *) echo 'Unsafe cleanup path.' >&2; exit 1 ;;
 esac
 exit "$status"
}
trap cleanup 0
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
# 0.1.1 and 0.2.0, first released as 1.1.0 and 2.0.0. By commit, so renaming the tags can't break it.
mkdir "$scratch/previous" "$scratch/r2"
git -C "$repo" archive --format=tar --output="$scratch/previous.tar" 6269dcdba49e07ee422218a3792ed625be9b2a64 server
tar -xf "$scratch/previous.tar" -C "$scratch/previous"
git -C "$repo" archive --format=tar --output="$scratch/r2.tar" be15cec6ceed2cb4a21b69cfe5e4548d2bfd818c server
tar -xf "$scratch/r2.tar" -C "$scratch/r2"
docker build --build-context "previous=$scratch/previous" --build-context "r2=$scratch/r2" -f "$repo/deploy/rollback/Dockerfile" -t meowgram-rollback:verification "$repo"
for zone in UTC Asia/Kolkata; do
 echo "Upgrade and return drill TZ=$zone"
 docker compose -p "$project" -f "$repo/deploy/rollback.compose.yml" run --rm -e "TZ=$zone" rollback
 # Fresh databases for each timezone.
 docker compose -p "$project" -f "$repo/deploy/rollback.compose.yml" down --volumes --remove-orphans
done
