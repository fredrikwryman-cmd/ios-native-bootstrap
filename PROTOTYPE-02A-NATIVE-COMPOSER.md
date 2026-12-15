# 02A.3 — Native composer (Build 5 / 0.3.0)

## Evidence before integration
Offline cryptography job 152289330945, run 49470495021, source 40995f9cc2a15aa6a5a4754400938d926e5c9b1a, Xcode 26.2: 89 checks passed plus completion marker. Eight reference vectors were checked in both directions. No network or iPhone was involved. App/RabbitV1.swift is byte-for-byte identical to the validated source (blob 9de2379f1976480adb1babc33bd76cb5a1f9939b); preflight enforces this.

## Implementation
- PB-02 and PB-03: ordinary composer can switch to note mode, TTL 1h/24h/7d/30d, optional NFC password. Explicit Encrypt calls existing Rabbit Notes HTTPS API. Explicit Send inserts card into local conversation only. No ordinary plaintext chat bubble is created from the encrypted draft. No creator browser or separate link-entry sheet is accessible. External pasted valid-route links still become cards.
- After server 201 and validated ID/expiry, plaintext/password UI state is cleared; only read URL and separate revoke secret retained in ready state. Cancel before creation explicitly clears draft. Created unsent draft can be revoked; sent cards have sender-only revoke action. Keys are in memory for this prototype and lost on restart. A 202 revoke is conditional acknowledgment. Revoke secret is not part of the read URL or card payload.
- Native API uses ephemeral URLSession, fixed origin, redirect rejection, no persistent cookies/cache and no app-level automatic retry. On uncertain create outcome user is warned and must explicitly enable new attempt. A lost response may leave encrypted content until expiry; no recovery capability is claimed.
- Existing isolated WebKit reader and confirmation remain unchanged, including attempted-not-consumed status; native reader follows as 02A.4. Existing reader removes link on attempted opening, so cancel/failure inside the reader is not fully recoverable yet.
- Provisional SwiftUI only. No changes to Rabbitnotes.se or server. This is a local chat simulation with actual encrypted note API requests; no recipient messaging transport, production E2EE chat, persistent secure storage, or audited memory wiping. Keyboard/snapshot/lifecycle protections remain production work.
- Added offline API contract tests, run before signing/upload. They validate actual request structure, decryption, secret separation, TTL, errors and no app-level retry via injected synthetic transport. They have not yet run on macOS. iOS compilation and live API behavior also unverified.
- Removed previous ITSAppUsesNonExemptEncryption=false assertion from Info.plist because native cryptographic functionality is now included. No determination of export classification has been made; complete any Apple export-compliance questions accurately before testing/distribution, as applicable. No certificate changes.

## Device acceptance after successful build
1. Confirm version 0.3.0 / Build 5. Ordinary local text still sends normally.
2. Activate note mode. Write only synthetic text. Choose TTL (default 24h). Tap Kryptera; ensure card-ready draft appears without browser/clipboard and no message is sent yet. Tap Send; confirm distinct card.
3. Open card via explicit confirmation; verify actual plaintext in separate existing reader. Return to chat; check scroll and draft. Use separate synthetic notes for subsequent tests.
4. Test protected note, correct password; wrong-password and retry behavior within current reader. Test unsent and sent revocation, TTL, network loss and uncertain-create warning. Verify live behavior separately; native reader later adds explicit recovery semantics.
5. Native-created link opening in a separate external browser and server-side revocation verification remain acceptance work; use controlled synthetic fixtures, do not expose live read fragments or revoke secrets in screenshots/logs.

No new build has been dispatched. Start only after free Actions budget review. 
