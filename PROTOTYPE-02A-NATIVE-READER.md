# 02A.4 — Native Rabbit/Notes reader (Build 7 / 0.4.0)

## Implementation
- PB-03: tapping a note card opens a separate SwiftUI sheet. No WebKit, Safari, browser window, web navigation or JavaScript bridge. No API request before the user explicitly presses Open once inside the sheet.
- Native API validates the allowed HTTPS host, read route, image selector and canonical V1 fragment. Open requests contain only v,id,t in canonical JSON order and use the exact corresponding allowed origin; no read key or password is sent. No automatic app-level retry. Existing create/revoke requests remain compatible.
- Uses existing verified RabbitV1 derivation and Apple AES-GCM; authenticates the response before presenting literal UTF-8 plaintext. Strict response version, fields, nonce and ciphertext length checks, including the 40016-byte maximum ciphertext.
- Protected 404 remains indistinguishable from unavailable or wrong password; user can explicitly retry. Short password does not trigger a request. 429 permits explicit retry after Retry-After (server remains authoritative); closing/reopening does not preserve the local countdown. Other unexpected responses, timeouts, malformed 200 and authentication failure are treated as unconfirmed, not blindly retried.
- Chat receives only opened, unavailable or uncertain outcome metadata. Before explicit opening or after a protected 404, card keeps the original read link. After confirmed read, unavailable or unconfirmed attempt, card retains public preview metadata only. Successful read removes corresponding local revoke key. Plaintext never enters chat model.
- Reader clears displayed text/password, invalidates pending result generation and cancels task on dismissal/inactive scene. If closing during a request, card records unconfirmed status; no promise that server did not consume it. Plaintext only rendered while active. No persistent reader storage or application logging of plaintext. Swift strings and iOS snapshots are not guaranteed securely erased; screenshot prevention and audited lifecycle/memory protection are not claimed.
- Existing card artwork and composer retained. Provisional SwiftUI reader only; final design remains unlocked. Scroll anchor adjusted to avoid anchoring on layout-size changes; exact scroll restoration needs physical verification. No change to website, backend, dependencies, signing or export declaration.
- Native crypto lab file remains byte-identical to Build 6. API contract tests now cover open authorization fields, synthetic wrong-password retry and atomic consumption model, replay, rate limiting, malformed/tampered responses, timeouts, invalid links and maximum Unicode payload. Real server validator receives actual native open wire bytes (plus existing create/revoke fixtures). CI and iPhone tests for these changes have not yet run.

## Physical device acceptance
1. Confirm 0.4.0 (7). Create and send synthetic note. Open its card, verify separate sealed reader. Close before pressing Open once; reopen card, verify still accessible.
2. Open once, verify correct plaintext appears only in reader. Close, verify card status Opened, no plaintext in chat, no second opening. Check prior scroll position and unsent ordinary draft remain.
3. Create password-protected note. Submit wrong valid-length password, then correct password. Confirm wrong password does not consume, correct one opens. Repeat with a separate note and close before opening.
4. Revoke a separate unopened note, test unavailable using independent synthetic link as appropriate. Verify external web interoperability, expiry and interrupted-open status separately.
5. Check background/lock dismissal and that opened text is not restored. Confirm ordinary text and native create/revoke regression tests. No real sensitive content.

No build dispatched. Start only after checking available free Actions budget. This is a local chat prototype, not a production messaging system.
