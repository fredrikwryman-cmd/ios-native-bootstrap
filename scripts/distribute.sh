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
# Remove only expired Apple signing certificates. Do not revoke active certificates:
# they can sign other apps and cannot be attributed safely to this workflow.
python3 - "$keyfile" "$ASC_KEY_ID" "$ASC_ISSUER_ID" <<'PY'
import base64, datetime, json, subprocess, sys, time, urllib.error, urllib.parse, urllib.request

key_path, key_id, issuer_id = sys.argv[1:]
def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b'=').decode('ascii')
def der_to_raw(der):
    if not der or der[0] != 0x30:
        raise ValueError('Invalid ECDSA signature')
    offset = 1
    def length():
        global offset
        size = der[offset]; offset += 1
        if size & 0x80:
            count = size & 0x7f
            size = int.from_bytes(der[offset:offset+count], 'big')
            offset += count
        return size
    length()
    values = []
    for _ in range(2):
        if der[offset] != 0x02:
            raise ValueError('Invalid ECDSA integer')
        offset += 1
        n = length()
        values.append(int.from_bytes(der[offset:offset+n], 'big').to_bytes(32, 'big'))
        offset += n
    return b''.join(values)
now = int(time.time())
header = b64(json.dumps({'alg':'ES256','kid':key_id,'typ':'JWT'}, separators=(',',':')).encode())
payload = b64(json.dumps({'iss':issuer_id,'iat':now,'exp':now+300,'aud':'appstoreconnect-v1'}, separators=(',',':')).encode())
signing_input = (header+'.'+payload).encode()
signature = subprocess.run(['openssl','dgst','-sha256','-sign',key_path], input=signing_input, capture_output=True, check=True).stdout
token = header+'.'+payload+'.'+b64(der_to_raw(signature))
base = 'https://api.appstoreconnect.apple.com'
headers = {'Authorization':'Bearer '+token, 'Accept':'application/json'}
def request(url, method='GET'):
    req = urllib.request.Request(url, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=20) as response:
            return json.load(response) if method == 'GET' else None
    except urllib.error.HTTPError as error:
        print('Certificate preflight failed: HTTP', error.code, file=sys.stderr)
        raise
# Only expired certificates are safe to remove automatically.
# Active certificates may be shared across applications and machines.
cutoff = datetime.datetime.now(datetime.timezone.utc)
url = base+'/v1/certificates?limit=200'
expired = []
while url:
    page = request(url)
    for cert in page.get('data', []):
        attrs = cert.get('attributes', {})
        expiry = attrs.get('expirationDate')
        if not expiry:
            continue
        try:
            date = datetime.datetime.fromisoformat(expiry.replace('Z','+00:00'))
        except ValueError:
            continue
        if date < cutoff:
            expired.append(cert['id'])
    url = page.get('links', {}).get('next')
    if url and not url.startswith(base+'/v1/certificates'):
        raise RuntimeError('Unexpected certificate pagination URL')
print('Expired certificates eligible for removal:', len(expired))
for cert_id in expired:
    request(base+'/v1/certificates/'+urllib.parse.quote(cert_id, safe=''), 'DELETE')
    print('Removed expired certificate:', cert_id)
print('Active certificates preserved (may be shared by other apps).')
PY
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
