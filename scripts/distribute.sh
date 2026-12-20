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
# Monotonic across workflow runs and unique across re-runs of the same run.
# Reserve 3 decimal digits for attempt; fail closed if that range is exhausted.
[[ "${GITHUB_RUN_NUMBER:-}" =~ ^[1-9][0-9]*$ ]] || { echo 'Missing valid GITHUB_RUN_NUMBER'; exit 1; }
[[ "${GITHUB_RUN_ATTEMPT:-}" =~ ^[1-9][0-9]*$ ]] || { echo 'Missing valid GITHUB_RUN_ATTEMPT'; exit 1; }
(( 10#$GITHUB_RUN_ATTEMPT <= 999 )) || { echo 'Run attempt exceeds reserved range'; exit 1; }
CURRENT_PROJECT_VERSION="$((10#$GITHUB_RUN_NUMBER * 1000 + 10#$GITHUB_RUN_ATTEMPT))"
(( CURRENT_PROJECT_VERSION > 8 )) || { echo 'Build number must exceed 8'; exit 1; }
echo "Selected TestFlight CFBundleVersion: $CURRENT_PROJECT_VERSION (run $GITHUB_RUN_NUMBER, attempt $GITHUB_RUN_ATTEMPT)"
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
# Inventory signing certificates; clean expired and explicitly scoped API-created development duplicates.
# Active distribution certificates and certificates without the API marker are never revoked.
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
        nonlocal offset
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
# Inventory every certificate. Revoke expired entries and strictly scoped
# active API-created development duplicates; never revoke active distribution.
cutoff = datetime.datetime.now(datetime.timezone.utc)
url = base+'/v1/certificates?limit=200'
expired = []
candidates = {'DEVELOPMENT': [], 'IOS_DEVELOPMENT': []}
seen = set()
while url:
    page = request(url)
    for cert in page.get('data', []):
        cert_id = cert.get('id')
        if not cert_id or cert_id in seen:
            raise RuntimeError('Missing or repeated certificate ID; refusing cleanup')
        seen.add(cert_id)
        attrs = cert.get('attributes', {})
        cert_type = attrs.get('certificateType', '')
        name = attrs.get('displayName') or attrs.get('name') or ''
        expiry = attrs.get('expirationDate')
        # Never print certificateContent, private keys, JWT or Authorization.
        print('Certificate: ID=%s type=%s name=%s expirationDate=%s' %
              (cert_id, cert_type, name, expiry), flush=True)
        if not expiry:
            continue
        try:
            date = datetime.datetime.fromisoformat(expiry.replace('Z','+00:00'))
            if date.tzinfo is None:
                continue
        except (ValueError, AttributeError):
            continue
        if date <= cutoff:
            expired.append(cert_id)
        elif cert_type in candidates and 'Created via API' in name:
            candidates[cert_type].append((date, cert_id))
    next_url = page.get('links', {}).get('next')
    if next_url and not next_url.startswith(base+'/v1/certificates?'):
        raise RuntimeError('Unexpected certificate pagination URL')
    url = next_url

# Apple does not provide creation time in this response. For certificates of
# the same type, later expiration is used as the age proxy. If the newest
# expiration is tied, do not delete any active entries in that group.
duplicates = []
for cert_type, entries in candidates.items():
    if len(entries) < 2:
        continue
    newest_expiry = max(date for date, _ in entries)
    if sum(date == newest_expiry for date, _ in entries) != 1:
        print('Skipping ambiguous newest certificate for type:', cert_type)
        continue
    keep_id = next(cert_id for date, cert_id in entries if date == newest_expiry)
    print('Keeping newest API-created %s certificate: %s' % (cert_type, keep_id))
    duplicates.extend(cert_id for date, cert_id in entries if cert_id != keep_id)

print('Expired certificates eligible for removal:', len(expired))
print('Active API-created development duplicates eligible for removal:', len(duplicates))
for cert_id in expired + duplicates:
    request(base+'/v1/certificates/'+urllib.parse.quote(cert_id, safe=''), 'DELETE')
    print('Revoked certificate:', cert_id)
print('Active distribution and non-API-created certificates preserved.')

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
# altool can print ERROR while returning exit code 0; inspect both status and output.
upload_log="$work/altool-upload.log"
if ! xcrun altool --upload-app -f "$ipa" --type ios --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID" >"$upload_log" 2>&1; then
  cat "$upload_log"
  echo 'TestFlight upload failed (altool nonzero exit)' >&2
  exit 1
fi
cat "$upload_log"
if grep -Eiq '(^|[[:space:]])ERROR:|Failed to upload package|ENTITY_ERROR\\.|HTTP[[:space:]]+409' "$upload_log"; then
  echo 'TestFlight upload failed (altool reported an error despite exit 0)' >&2
  exit 1
fi
echo 'altool completed without detected errors.'
# Exportfragan. Uppladdningen gar igenom utan ITS-nycklarna i Info.plist, men bygget hamnar da pa
# Missing Compliance i App Store Connect och gar inte att installera. Steget nedan svarar pa fragan
# via API:t, for det bygge som just gick upp och for varje annat bygge som annu inte har ett svar.
# Vad svaret ar bestams av EXPORT_COMPLIANCE_EXEMPT, pa ett stalle, i workflow-filen.
python3 scripts/clear-export-compliance.py "$keyfile" "$ASC_KEY_ID" "$ASC_ISSUER_ID" "$BUNDLE_ID" "$CURRENT_PROJECT_VERSION"
