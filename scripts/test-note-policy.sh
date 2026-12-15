#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
{ printf 'import Foundation\n'; sed -n '/^\/\/ BEGIN NOTE LINK POLICY$/,/^\/\/ END NOTE LINK POLICY$/p' App/BootstrapApp.swift; } > "$temp/main.swift"
cat >> "$temp/main.swift" <<'SWIFT'
func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    guard condition() else { fatalError("FAIL: \(label)") }
    print("PASS: \(label)")
}
let link = "https://rabbitnotes.se/n#synthetic%2Ftest-123"
let valid = NoteLinkPolicy.readerURL(link)!
check(valid.absoluteString == link, "fragment preserved exactly")
check(NoteLinkPolicy.readerURL("https://rabbitnotes.onrender.com/n#synthetic") != nil, "demo host")
for raw in [
    "http://rabbitnotes.se/n#synthetic",
    "https://rabbitnotes.se.evil.example/n#synthetic",
    "https://rabbitnotes.se@evil.example/n#synthetic",
    "https://user@rabbitnotes.se/n#synthetic",
    "https://rabbitnotes.se:444/n#synthetic",
    "https://rabbitnotes.se/n?key=synthetic#test",
    "https://rabbitnotes.se/n",
    "https://rabbitnotes.se/n#",
    "https://rabbitnotes.se/r#synthetic",
    "https://rabbitnotes.se/n/../n#synthetic",
    "https://rabbitnotes.se/n#synthetic test",
    "javascript:alert(1)"
] {
    check(NoteLinkPolicy.readerURL(raw) == nil, "invalid link rejected")
}
check(NoteLinkPolicy.allowsNavigation(valid, initial: valid, reading: true), "reader accepts initial link")
check(!NoteLinkPolicy.allowsNavigation(URL(string: "https://rabbitnotes.se/n#different")!, initial: valid, reading: true), "reader rejects changed fragment")
check(!NoteLinkPolicy.allowsNavigation(URL(string: "https://rabbitnotes.onrender.com/n#synthetic%2Ftest-123")!, initial: valid, reading: true), "reader rejects other origin")
for lang in ["sv", "en"] {
    for b in 1...5 {
        let raw = "https://rabbitnotes.se/\(lang)/n?b=\(b)#synthetic%2Ftest-123"
        check(NoteLinkPolicy.readerURL(raw)?.absoluteString == raw, "localized note and image selector preserved")
    }
}
for raw in [
    "https://rabbitnotes.se/sv/n?b=0#synthetic",
    "https://rabbitnotes.se/en/n?b=6#synthetic",
    "https://rabbitnotes.se/sv/n?b=2&key=synthetic#test",
    "https://rabbitnotes.se/sv/n?b=2&b=3#synthetic",
    "https://rabbitnotes.se/sv/n?b=%32#synthetic",
    "https://rabbitnotes.se/sv/r?b=2#synthetic",
    "https://rabbitnotes.se/fr/n?b=2#synthetic"
] {
    check(NoteLinkPolicy.readerURL(raw) == nil, "invalid localized link rejected")
}
let localized = URL(string: "https://rabbitnotes.se/sv/n?b=2#synthetic")!
check(NoteLinkPolicy.allowsNavigation(localized, initial: localized, reading: true), "localized initial navigation")
check(!NoteLinkPolicy.allowsNavigation(URL(string: "https://rabbitnotes.se/sv/n?b=3#synthetic")!, initial: localized, reading: true), "changed image selector rejected")
check(!NoteLinkPolicy.allowsNavigation(URL(string: "https://rabbitnotes.se/en/n?b=2#synthetic")!, initial: localized, reading: true), "changed reader path rejected")
let creator = URL(string: "https://rabbitnotes.se/")!
check(NoteLinkPolicy.allowsNavigation(creator, initial: creator, reading: false), "creator accepts initial URL")
check(!NoteLinkPolicy.allowsNavigation(valid, initial: creator, reading: false), "creator rejects opening note")
check(!NoteLinkPolicy.allowsNavigation(URL(string: "https://rabbitnotes.se/r")!, initial: creator, reading: false), "creator rejects revoke route")
SWIFT
swift "$temp/main.swift"
python3 - <<'PY'
import base64, json, pathlib
for lang in ('SV', 'EN'):
    folder = pathlib.Path('App/Assets.xcassets') / ('RabbitNotesPreview' + lang + '.dataset')
    catalog = json.loads((folder / 'Contents.json').read_text())
    assert catalog['data'][0]['filename'] == 'previews.json'
    entries = json.loads((folder / 'previews.json').read_text())
    assert set(entries) == set(map(str, range(6)))
    for n, value in entries.items():
        data = base64.b64decode(value, validate=True)
        assert data.startswith(b'\xff\xd8\xff') and data.endswith(b'\xff\xd9'), (lang, n)
        print(f'PASS: offline artwork {lang} {n}')
PY
