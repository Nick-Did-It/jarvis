#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

changes=$(git status --porcelain)
if [[ -n $changes ]]; then
  echo "Commit or stash local changes first." >&2
  exit 1
fi

check_running() {
  local dir=$1 pattern
  if [[ -d $dir ]]; then dir=$(cd "$dir" && pwd -P); fi
  pattern=$(printf '%s' "$dir/Jarvis.app/Contents/MacOS/Jarvis" | /usr/bin/perl -pe '$_ = quotemeta')
  if pgrep -f "^$pattern([[:space:]]|$)" >/dev/null; then
    echo "Quit Jarvis first" >&2
    exit 1
  elif [[ $? != 1 ]]; then
    echo "Could not check whether Jarvis is running." >&2
    exit 1
  fi
}
check_running "${JARVIS_INSTALL_DIR:-/Applications}"
check_running "$PWD/build"

if [[ ${JARVIS_SKIP_PULL:-0} != 1 ]]; then
  git pull --ff-only
fi
./scripts/build-app.sh
./scripts/install-app.sh
