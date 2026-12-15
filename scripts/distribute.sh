#!/bin/bash
set -euo pipefail
umask 077
for k in BUNDLE_ID TEAM_ID P12_BASE64 P12_PASSWORD PROFILE_BASE64 ASC_KEY_ID ASC_ISSUER_ID ASC_KEY_BASE64; do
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
keychain="$work/signing.keychain-db"
keyfile="$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8"
profile_path=''
cleanup() { security delete-keychain "$keychain" >/dev/null 2>&1 || true; [[ -z "$profile_path" ]] || rm -f "$profile_path"; rm -f "$keyfile"; rm -rf "$work"; }
trap cleanup EXIT
printf '%s' "$P12_BASE64" | base64 -D > "$work/cert.p12"
printf '%s' "$PROFILE_BASE64" | base64 -D > "$work/profile.mobileprovision"
security cms -D -i "$work/profile.mobileprovision" > "$work/profile.plist"
profile_name=$(/usr/libexec/PlistBuddy -c 'Print :Name' "$work/profile.plist")
profile_uuid=$(/usr/libexec/PlistBuddy -c 'Print :UUID' "$work/profile.plist")
python3 - "$work/profile.plist" "$TEAM_ID" "$BUNDLE_ID" <<'PY'
import sys, plistlib, datetime
p=plistlib.load(open(sys.argv[1],'rb')); team,bundle=sys.argv[2:]
assert p['ExpirationDate'] > datetime.datetime.utcnow(), 'Profile expired'
assert team in p['TeamIdentifier'], 'Wrong team'
assert p['Entitlements']['application-identifier'] == team+'.'+bundle, 'Wrong app identifier'
assert not p.get('ProvisionedDevices') and not p.get('ProvisionsAllDevices'), 'Not App Store profile'
assert p['Entitlements'].get('get-task-allow') is False, 'Not distribution profile'
PY
mkdir -p "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles" "$HOME/.appstoreconnect/private_keys"
profile_path="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles/$profile_uuid.mobileprovision"
cp "$work/profile.mobileprovision" "$profile_path"
password=$(openssl rand -hex 24)
security create-keychain -p "$password" "$keychain"
security set-keychain-settings -lut 3600 "$keychain"
security unlock-keychain -p "$password" "$keychain"
security import "$work/cert.p12" -k "$keychain" -P "$P12_PASSWORD" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
security list-keychains -d user -s "$keychain"
printf '%s' "$ASC_KEY_BASE64" | base64 -D > "$keyfile"
# Do not pass secret environment variables to build subprocesses.
unset P12_BASE64 P12_PASSWORD PROFILE_BASE64 ASC_KEY_BASE64
xcodebuild -project Bootstrap.xcodeproj -scheme Bootstrap -configuration Release -destination 'generic/platform=iOS' -archivePath "$work/Bootstrap.xcarchive" \
  PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" DEVELOPMENT_TEAM="$TEAM_ID" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY='Apple Distribution' PROVISIONING_PROFILE_SPECIFIER="$profile_name" \
  MARKETING_VERSION="$MARKETING_VERSION" CURRENT_PROJECT_VERSION="$CURRENT_PROJECT_VERSION" SOURCE_COMMIT="$commit" BUILD_XCODE="$xcode" archive
python3 - "$work/ExportOptions.plist" "$TEAM_ID" "$BUNDLE_ID" "$profile_name" <<'PY'
import plistlib,sys
path,team,bundle,profile=sys.argv[1:]
with open(path,'wb') as f: plistlib.dump({'method':'app-store-connect','destination':'export','signingStyle':'manual','teamID':team,'signingCertificate':'Apple Distribution','provisioningProfiles':{bundle:profile},'manageAppVersionAndBuildNumber':False},f)
PY
xcodebuild -exportArchive -archivePath "$work/Bootstrap.xcarchive" -exportPath "$work/export" -exportOptionsPlist "$work/ExportOptions.plist"
ipa="$work/export/Bootstrap.ipa"
[[ -f "$ipa" ]]
shasum -a 256 "$ipa"
xcrun altool --upload-app -f "$ipa" --type ios --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID"
