#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${NETINFO_OFFLINE_RUNTIME:?Specify the source runtime directory}"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
mkdir -p dist "$stage/runtime-1"
for item in bin share python licenses base.img.gz netinfo-vpn-image.tar.gz; do
    ditto "$NETINFO_OFFLINE_RUNTIME/$item" "$stage/runtime-1/$item"
done
printf '1\n' > "$stage/runtime-1/version"
ditto -c -k --keepParent "$stage/runtime-1" "$stage/Netinfo-Dependencies-1-arm64.zip"
mv "$stage/Netinfo-Dependencies-1-arm64.zip" dist/
(cd dist && shasum -a 256 Netinfo-Dependencies-1-arm64.zip > Dependencies-SHA256.txt)
