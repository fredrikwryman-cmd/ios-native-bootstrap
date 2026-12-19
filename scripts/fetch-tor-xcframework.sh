#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# ETAPP 12b: hamtar Tor-binaren och vagrar fortsatta om checksumman inte stammer.
# Summan ar den som ligger last i iCepas eget Package.swift for tagg 409.18.1, och den ar dessutom
# samma varde som GitHub sjalvt redovisar som asset-digest for filen.
TOR_VERSION="409.18.1"
TOR_SHA256="30626596379e8873f7867c90d5c598398c92161eabff6c273f8dc62f7a5ea832"
TOR_URL="https://github.com/iCepa/Tor.framework/releases/download/${TOR_VERSION}/tor.xcframework.zip"

dest="Packages/TorBinary/tor.xcframework"
marker="Packages/TorBinary/.tor-xcframework-sha256"
stage="Vendor"

# Redan uppackad och med ratt summa: ror ingenting. Gor cachetraffen till en no-op.
if [ -d "$dest" ] && [ -f "$marker" ] && [ "$(cat "$marker")" = "$TOR_SHA256" ]; then
  echo "tor.xcframework ${TOR_VERSION} redan uppackad, checksumma ${TOR_SHA256}"
  exit 0
fi

mkdir -p "$stage"
echo "Hamtar tor.xcframework ${TOR_VERSION}"
curl -fsSL --retry 3 --retry-delay 5 -o "$stage/tor.xcframework.zip" "$TOR_URL"

# Verifiera fore uppackning. En felaktig summa ar ett avbrott, aldrig en varning.
echo "${TOR_SHA256}  ${stage}/tor.xcframework.zip" | shasum -a 256 -c -

rm -rf "$dest"
mkdir -p Packages/TorBinary
unzip -q "$stage/tor.xcframework.zip" -d Packages/TorBinary
test -d "$dest"
test -f "$dest/Info.plist"
# Simulatorslicen ar den CI bygger mot; saknas den ar arkivet fel.
test -d "$dest/ios-arm64_x86_64-simulator"
test -d "$dest/ios-arm64"
printf '%s' "$TOR_SHA256" > "$marker"
rm -f "$stage/tor.xcframework.zip"
echo "tor.xcframework ${TOR_VERSION} verifierad och uppackad"
