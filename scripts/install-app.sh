#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ ! -d build/Jarvis.app ]]; then
  echo "Build Jarvis.app first with make app" >&2
  exit 1
fi

dir=${JARVIS_INSTALL_DIR:-/Applications}
mkdir -p "$dir"
dest="$(cd "$dir" && pwd -P)/Jarvis.app"
if [[ -L $dest || ( -e $dest && ! -d $dest ) ]]; then
  echo "Refusing to replace $dest" >&2
  exit 1
fi

# Escape the installation path for pgrep's regular expression.
pattern=$(printf '%s' "$dest/Contents/MacOS/Jarvis" | /usr/bin/perl -pe '$_ = quotemeta')
check_running() {
  if pgrep -f "^$pattern([[:space:]]|$)" >/dev/null; then
    echo "Quit Jarvis first" >&2
    exit 1
  fi
}
check_running

# A same-volume exchange leaves the previous bundle at the staged path.
rename_bundle() {
  /usr/bin/swift - "$1" "$2" "$3" <<'SWIFT'
import Darwin
let args = CommandLine.arguments
let flags = args[3] == "swap" ? RENAME_SWAP : RENAME_EXCL
if renamex_np(args[1], args[2], UInt32(flags)) != 0 {
  perror("Cannot move Jarvis bundle")
  exit(1)
}
SWIFT
}

stage=$(mktemp -d "$dir/.Jarvis.XXXXXX")
tmp=$stage/Jarvis.app
old=
cleanup() {
  if [[ -n $old ]]; then
    # Only roll back if the exchange actually completed.
    local inode
    inode=$(stat -f %i "$old") || return 1
    if [[ $inode == "$previous" ]]; then
      rename_bundle "$old" "$dest" swap || { echo "Recover the previous app from $old" >&2; return 1; }
    fi
  fi
  rm -rf "$stage"
}
trap cleanup EXIT
ditto build/Jarvis.app "$tmp"
codesign --verify --strict --verbose=2 "$tmp"
check_running
if [[ -d $dest ]]; then
  previous=$(stat -f %i "$dest")
  old=$tmp
  rename_bundle "$tmp" "$dest" swap
else
  rename_bundle "$tmp" "$dest" install
fi
if ! codesign --verify --strict --verbose=2 "$dest"; then
  if [[ -z $old ]]; then mv "$dest" "$tmp"; fi
  exit 1
fi
old=
printf 'open "%s"\n' "$dest"
