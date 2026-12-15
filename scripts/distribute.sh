#!/bin/bash
set -euo pipefail
umask 077
for k in BUNDLE_ID TEAM_ID ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_P8; do
  if [[ -z "${!k:-}" ]]; then echo "Missing configuration: $k"; exit 1; fi
done
[[ "$BUNDLE_ID" =~ ^[A-Za-z0-9.-]+$ && "$BUNDLE_ID" != invalid.* ]]
[[ "$TEAM_ID" =~ ^[A-Z0-9]{10}$ && "$ASC_KEY_ID" =~ ^[A-Za-z0-9]+$ ]]
export DEVELOPER_DIR=/Applications/Xcode_26.2.app/Contents/Developer
[[ -d "$DEVELOPER_DIR" ]] || { echo 'Pinned Xcode unavailable; stop.'; exit 1; }
source version.env
[[ "$MARKETING_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$CURRENT_PROJECT_VERSION" =~ ^[0-9]+$ ]]
commit=$(git rev-parse HEAD)
xcode=$(xcodebuild -version | tr '\n' ' ')
echo "Commit: $commit | Xcode: $xcode | version: $MARKETING_VERSION | build: $CURRENT_PROJECT_VERSION"
xcrun --sdk iphoneos --show-sdk-version
work=$(mktemp -d)
keyfile="$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8"
cleanup() { rm -f "$keyfile"; rm -rf "$work"; }
trap cleanup EXIT
mkdir -p "$(dirname "$keyfile")"
printf '%s\n' "$ASC_KEY_P8" > "$keyfile"
chmod 600 "$keyfile"
openssl pkey -in "$keyfile" -noout
unset ASC_KEY_P8
auth=(-allowProvisioningUpdates -authenticationKeyPath "$keyfile" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
xcodebuild -project Bootstrap.xcodeproj -scheme Bootstrap -configuration Release -destination 'generic/platform=iOS' -archivePath "$work/Bootstrap.xcarchive" \
  "${auth[@]}" PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" DEVELOPMENT_TEAM="$TEAM_ID" CODE_SIGN_STYLE=Automatic \
  MARKETING_VERSION="$MARKETING_VERSION" CURRENT_PROJECT_VERSION="$CURRENT_PROJECT_VERSION" SOURCE_COMMIT="$commit" BUILD_XCODE="$xcode" archive
python3 - "$work/ExportOptions.plist" "$TEAM_ID" <<'PY'
import plistlib,sys
path,team=sys.argv[1:]
with open(path,'wb') as f: plistlib.dump({'method':'app-store-connect','destination':'export','signingStyle':'automatic','teamID':team,'manageAppVersionAndBuildNumber':False},f)
PY
xcodebuild -exportArchive -archivePath "$work/Bootstrap.xcarchive" -exportPath "$work/export" -exportOptionsPlist "$work/ExportOptions.plist" "${auth[@]}"
app="$work/Bootstrap.xcarchive/Products/Applications/Bootstrap.app"
for field in CFBundleIdentifier CFBundleShortVersionString CFBundleVersion SourceCommit BuildXcode; do
  /usr/libexec/PlistBuddy -c "Print :$field" "$app/Info.plist"
done
ipa="$work/export/Bootstrap.ipa"
[[ -f "$ipa" ]]
shasum -a 256 "$ipa"
xcrun altool --upload-app -f "$ipa" --type ios --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID"
