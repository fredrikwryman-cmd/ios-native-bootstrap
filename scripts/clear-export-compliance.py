#!/usr/bin/env python3
"""Svara pa App Store Connects exportfraga for varje bygge som annu inte har svarat.

BAKGRUND. Fram till Etapp 18 slapptes byggena igenom av en enda rad i App/Info.plist:
ITSAppUsesNonExemptEncryption satt till false (commit 7ff80ce, "for automatic TestFlight
distribution"). Nagot API-steg har aldrig funnits i repot. Etapp 18 satte nyckeln till true, och da
avvisade App Store Connect sjalva uppladdningen med 409 Invalid Export Compliance Code, eftersom en
true-deklaration maste peka pa en app encryption declaration som i sin tur kraver ett CCATS- eller
ERN-beslut. Etapp 18c tog bort nyckeln, vilket slapper igenom uppladdningen men lamnar bygget pa
Missing Compliance.

VAD DET HAR GOR. Efter uppladdningen satter det usesNonExemptEncryption pa bygget via
PATCH /v1/builds/{id}. Varje bygge som annu inte har ett svar far ett, sa ett bygge som redan ligger
och vantar blir ocksa klart. Apple tillater bara ETT svar per bygge: ett forsok att andra ett redan
satt varde svarar ENTITY_ERROR.ATTRIBUTE.INVALID, och det raknas har som klart, inte som fel.

VAD SVARET BETYDER. EXPORT_COMPLIANCE_EXEMPT styr vad som skickas. Det ar en deklaration till Apple
och i forlangningen till amerikanska BIS om att appens kryptering ligger inom ett undantag. Appen
anvander Curve25519, ChaCha20-Poly1305, en egen dubbelratchet och Tor, alltsa mer an undantaget for
enbart standardiserad HTTPS/TLS, och den bedomningen ar inte ett tekniskt val utan ett juridiskt.
Vardet star darfor pa ETT stalle och gar att andra utan att nagon kod ror sig. Se README, avsnittet
Export compliance.
"""
import base64
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

BASE = "https://api.appstoreconnect.apple.com"


def b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def der_to_raw(der: bytes) -> bytes:
    """ES256 vill ha r||s, openssl ger DER. Samma omvandling som certifikatsteget gor."""
    if not der or der[0] != 0x30:
        raise ValueError("Invalid ECDSA signature")
    offset = 1

    def length() -> int:
        nonlocal offset
        size = der[offset]
        offset += 1
        if size & 0x80:
            count = size & 0x7F
            size = int.from_bytes(der[offset:offset + count], "big")
            offset += count
        return size

    length()
    values = []
    for _ in range(2):
        if der[offset] != 0x02:
            raise ValueError("Invalid ECDSA integer")
        offset += 1
        n = length()
        values.append(int.from_bytes(der[offset:offset + n], "big").to_bytes(32, "big"))
        offset += n
    return b"".join(values)


def make_token(key_path: str, key_id: str, issuer_id: str) -> str:
    now = int(time.time())
    header = b64(json.dumps({"alg": "ES256", "kid": key_id, "typ": "JWT"},
                            separators=(",", ":")).encode())
    payload = b64(json.dumps({"iss": issuer_id, "iat": now, "exp": now + 900,
                              "aud": "appstoreconnect-v1"}, separators=(",", ":")).encode())
    signing_input = (header + "." + payload).encode()
    signature = subprocess.run(["openssl", "dgst", "-sha256", "-sign", key_path],
                               input=signing_input, capture_output=True, check=True).stdout
    return header + "." + payload + "." + b64(der_to_raw(signature))


class Client:
    """Token fornyas per anrop-omgang, for en vantan kan bli langre an tokens livslangd."""

    def __init__(self, key_path: str, key_id: str, issuer_id: str) -> None:
        self._args = (key_path, key_id, issuer_id)
        self._token = ""
        self._minted = 0.0

    def _headers(self) -> dict:
        if time.time() - self._minted > 600:
            self._token = make_token(*self._args)
            self._minted = time.time()
        return {"Authorization": "Bearer " + self._token, "Accept": "application/json"}

    def get(self, url: str) -> dict:
        req = urllib.request.Request(url, headers=self._headers(), method="GET")
        with urllib.request.urlopen(req, timeout=30) as response:
            return json.load(response)

    def patch(self, url: str, body: dict) -> tuple:
        headers = dict(self._headers())
        headers["Content-Type"] = "application/json"
        req = urllib.request.Request(url, data=json.dumps(body).encode(),
                                     headers=headers, method="PATCH")
        try:
            with urllib.request.urlopen(req, timeout=30):
                return True, ""
        except urllib.error.HTTPError as error:
            detail = ""
            try:
                detail = json.dumps(json.load(error)["errors"][0], separators=(",", ":"))
            except Exception:
                detail = "HTTP %s" % error.code
            return False, detail


def main() -> int:
    key_path, key_id, issuer_id, bundle_id = sys.argv[1:5]
    wanted_version = sys.argv[5] if len(sys.argv) > 5 else ""
    exempt = os.environ.get("EXPORT_COMPLIANCE_EXEMPT", "")
    if exempt not in ("true", "false"):
        print("EXPORT_COMPLIANCE_EXEMPT maste vara true eller false, var: %r" % exempt,
              file=sys.stderr)
        return 1
    # true = "undantagen kryptering", alltsa usesNonExemptEncryption = false.
    uses_non_exempt = exempt == "false"
    print("Exportdeklaration: usesNonExemptEncryption=%s" % json.dumps(uses_non_exempt))

    client = Client(key_path, key_id, issuer_id)
    apps = client.get(BASE + "/v1/apps?filter[bundleId]=" + urllib.parse.quote(bundle_id, safe=""))
    data = apps.get("data", [])
    if len(data) != 1:
        print("Hittade %d appar for %s; vagrar gissa." % (len(data), bundle_id), file=sys.stderr)
        return 1
    app_id = data[0]["id"]
    print("App: %s (%s)" % (bundle_id, app_id))

    # Byggbearbetningen tar tid, och ett nyss uppladdat bygge syns inte direkt.
    deadline = time.time() + 900
    builds: list = []
    while True:
        page = client.get(BASE + "/v1/builds?filter[app]=" + urllib.parse.quote(app_id, safe="")
                          + "&limit=200&sort=-version")
        builds = page.get("data", [])
        if not wanted_version or any(
                b.get("attributes", {}).get("version") == wanted_version for b in builds):
            break
        if time.time() >= deadline:
            print("Bygge %s har inte dykt upp inom 15 minuter. Uppladdningen gick igenom; "
                  "kor om TestFlight-workflowen sa svarar det har steget pa det." % wanted_version)
            return 0
        print("Vantar pa att bygge %s ska bli bearbetat..." % wanted_version, flush=True)
        time.sleep(30)

    pending = [b for b in builds
               if b.get("attributes", {}).get("usesNonExemptEncryption") is None]
    print("Byggen totalt: %d. Utan svar pa exportfragan: %d."
          % (len(builds), len(pending)), flush=True)
    if not pending:
        print("Inget att svara pa.")
        return 0

    failures = 0
    for build in pending:
        build_id = build["id"]
        version = build.get("attributes", {}).get("version", "?")
        ok, detail = client.patch(
            BASE + "/v1/builds/" + urllib.parse.quote(build_id, safe=""),
            {"data": {"type": "builds", "id": build_id,
                      "attributes": {"usesNonExemptEncryption": uses_non_exempt}}})
        if ok:
            print("Bygge %s (%s): exportfragan besvarad." % (version, build_id))
            continue
        # Apple tillater ett svar per bygge. Ar det redan satt ar bygget klart, inte trasigt.
        if "ATTRIBUTE.INVALID" in detail or "already set" in detail:
            print("Bygge %s (%s): redan besvarad, lamnas orord." % (version, build_id))
            continue
        print("Bygge %s (%s): kunde inte besvaras: %s" % (version, build_id, detail),
              file=sys.stderr)
        failures += 1

    if failures:
        print("%d bygge(n) kunde inte besvaras." % failures, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
