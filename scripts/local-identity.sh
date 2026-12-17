#!/bin/bash
# The local key is only for this Mac. Never install a root certificate or change trust.
set -euo pipefail
umask 077
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
dir="$HOME/Library/Keychains"
chain="$dir/jarvis-signing.keychain-db"
passfile="$dir/.jarvis-signing-password"
name='Jarvis Local Dev'

if [[ ${1:-} == --forget ]]; then
  if [[ -e "$chain" ]]; then
    [[ -f "$passfile" && ! -L "$chain" ]] || { echo "Unmanaged signing keychain. Inspect in Keychain Access." >&2; exit 1; }
    security delete-keychain "$chain"
  fi
  rm -f "$passfile"
  echo "Local Jarvis signing removed. A new identity may require fresh permissions."
  exit 0
fi
if [[ $# != 0 ]]; then echo "Usage: $0 [--forget]" >&2; exit 2; fi
mkdir -p "$dir"
if [[ ! -e "$chain" && ! -e "$passfile" ]]; then
  echo "Creating Jarvis Local Dev in a dedicated signing keychain." >&2
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  cat > "$tmp/cert.conf" <<EOF
[req]
prompt = no
distinguished_name = dn
x509_extensions = signing
[dn]
CN = $name
[signing]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF
  openssl req -new -x509 -nodes -newkey rsa:2048 -days 3650 -config "$tmp/cert.conf" \
    -keyout "$tmp/key" -out "$tmp/cert" >&2
  password=$(openssl rand -hex 32)
  openssl pkcs12 -export -inkey "$tmp/key" -in "$tmp/cert" -name "$name" \
    -out "$tmp/identity.p12" -passout stdin <<<"$password"
  (set -C; printf '%s\n' "$password" > "$passfile")
  security create-keychain -p "$password" "$chain" >&2
  security unlock-keychain -p "$password" "$chain"
  security import "$tmp/identity.p12" -k "$chain" -P "$password" -T /usr/bin/codesign >&2
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$chain" >/dev/null
else
  if [[ ! -f "$chain" || ! -f "$passfile" || -L "$chain" || -L "$passfile" ]]; then
    echo "Incomplete local signing setup. Inspect $chain and $passfile." >&2
    exit 1
  fi
  security unlock-keychain -p "$(cat "$passfile")" "$chain"
fi
# A self-signed leaf is intentionally absent from the trusted (-v) list.
id=$(security find-identity -p codesigning "$chain" | awk '/"Jarvis Local Dev"/ && !seen++ {print $2}')
[[ $id =~ ^[0-9A-Fa-f]{40}$ ]] || { echo "Missing local signing identity. Inspect $chain." >&2; exit 1; }
printf '%s\n' "$id"
