# -*- coding: utf-8 -*-
"""ETAPP 18d: provar scripts/clear-export-compliance.py mot ett pahittat API.

Steget svarar pa App Store Connects exportfraga efter varje uppladdning, och utan ett svar gar bygget
inte att installera. Det ar alltsa en del av leveransvagen, och det ar for sent att upptacka ett fel i
det nar ett bygge redan ligger pa Missing Compliance. Ingen natverkstrafik och ingen nyckel kravs:
API-klienten ar utbytt, och det som provas ar besluten - vilka byggen som tas, at vilket hall vandningen
gar, vad som raknas som klart och vad som ska falla korningen.
"""
import importlib.util, io, json, os, sys, types, urllib.error

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
spec = importlib.util.spec_from_file_location(
    "cec", os.path.join(root, "scripts", "clear-export-compliance.py"))
cec = importlib.util.module_from_spec(spec); spec.loader.exec_module(cec)

calls = []
class FakeClient:
    def __init__(self, builds): self.builds = builds
    def get(self, url):
        if "/v1/apps" in url:
            return {"data": [{"id": "APP1"}]}
        return {"data": self.builds}
    def patch(self, url, body):
        calls.append((url.rsplit("/", 1)[-1],
                      body["data"]["attributes"]["usesNonExemptEncryption"]))
        bid = url.rsplit("/", 1)[-1]
        if bid == "ALREADY":
            return False, '{"code":"ENTITY_ERROR.ATTRIBUTE.INVALID","detail":"You cannot update when the value is already set."}'
        if bid == "BROKEN":
            return False, '{"code":"SOMETHING_ELSE"}'
        return True, ""

def run(builds, exempt="true", version=""):
    calls.clear()
    cec.Client = lambda *a: FakeClient(builds)
    os.environ["EXPORT_COMPLIANCE_EXEMPT"] = exempt
    argv = ["x", "key", "KID", "ISS", "se.test.app"] + ([version] if version else [])
    old, sys.argv = sys.argv, argv
    buf = io.StringIO(); so, se = sys.stdout, sys.stderr
    sys.stdout = sys.stderr = buf
    try: code = cec.main()
    finally: sys.argv, sys.stdout, sys.stderr = old, so, se
    return code, buf.getvalue()

def b(bid, version, uses=None):
    return {"id": bid, "attributes": {"version": version, "usesNonExemptEncryption": uses}}

# 1. Tva obesvarade byggen besvaras bada; ett redan besvarat ror vi inte.
code, out = run([b("B1", "43001"), b("B2", "41001"), b("B3", "40001", False)])
assert code == 0, out
assert calls == [("B1", False), ("B2", False)], calls
assert "Utan svar pa exportfragan: 2" in out, out
print("1 ok: varje obesvarat bygge besvaras, redan besvarade lamnas")

# 2. EXPORT_COMPLIANCE_EXEMPT=false skickar true, alltsa motsatsen. Vandningen ar latt att vanda fel.
code, out = run([b("B1", "43001")], exempt="false")
assert code == 0 and calls == [("B1", True)], (calls, out)
print("2 ok: false i workflowen ger usesNonExemptEncryption=true")

# 3. Ett skevt varde stoppar steget i stallet for att tolkas.
for bad in ("", "yes", "1", "True"):
    code, out = run([b("B1", "43001")], exempt=bad)
    assert code == 1 and not calls, (bad, code, calls)
print("3 ok: tomt eller skevt varde stoppar steget")

# 4. "Redan satt" raknas som klart, inte som fel.
code, out = run([b("ALREADY", "43001")])
assert code == 0 and "redan besvarad" in out, out
print("4 ok: ett redan besvarat bygge faller inte korningen")

# 5. Ett riktigt API-fel faller korningen.
code, out = run([b("BROKEN", "43001")])
assert code == 1 and "kunde inte besvaras" in out, out
print("5 ok: ett okant API-fel faller korningen")

# 6. Inget att gora ar inte ett fel.
code, out = run([b("B3", "40001", False)])
assert code == 0 and not calls and "Inget att svara pa" in out, out
print("6 ok: inget obesvarat bygge ar inte ett fel")

# 7. Ett bygge som annu bearbetas: vantan, och sedan exit 0, for uppladdningen gick igenom.
cec.time.sleep = lambda _: None
real = cec.time.time
state = {"t": real()}
# Klockan gar framat for varje avlasning, sa deadline faktiskt nas.
cec.time.time = lambda: state.__setitem__("t", state["t"] + 120) or state["t"]
code, out = run([b("B3", "40001", False)], version="99999")
cec.time.time = real
assert code == 0 and "har inte dykt upp" in out, out
print("7 ok: ett bygge som annu bearbetas faller inte korningen")

print("PASS: exportfragans logik")
