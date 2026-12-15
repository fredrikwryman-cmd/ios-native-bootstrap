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
let creator = URL(string: "https://rabbitnotes.se/")!
check(NoteLinkPolicy.allowsNavigation(creator, initial: creator, reading: false), "creator accepts initial URL")
check(!NoteLinkPolicy.allowsNavigation(valid, initial: creator, reading: false), "creator rejects opening note")
check(!NoteLinkPolicy.allowsNavigation(URL(string: "https://rabbitnotes.se/r")!, initial: creator, reading: false), "creator rejects revoke route")
SWIFT
swift "$temp/main.swift"
