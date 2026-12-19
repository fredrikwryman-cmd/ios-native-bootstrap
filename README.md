# Leverans 01 — tekniskt försök
Inte ett produktnamn. Ingen äldre appkod. Ingen extern appdependency eller projektgenerator. iOS 18 är ett preliminärt försökskrav. Build 1 (0.1.0, commit 49f5d1f) byggd, signerad och uppladdad med Xcode 26.2 (17C52), GitHub Actions run 49457722642. Installerad och öppnad på fysisk iPhone 15 december 2026; versionsmetadata och knappinteraktion verifierade. Build 2 (0.1.1, commit 198a4a97b6241b48a1ab75c83b6e05e2d1047b6f) byggd, signerad och uppladdad med Xcode 26.2 (17C52), GitHub Actions run 49459662661. Uppdaterad och öppnad på fysisk iPhone 15 december 2026; orange knapp, texten Uppdatering verifierad, versionsmetadata och knappinteraktion verifierade genom användarens skärmbild. Leverans 01: PASS.

## Före körning
1. Kontrollera https://github.com/settings/billing och aktuell Actions-kapacitet, budget samt eventuell överförbrukning. Godkänn inga nya kostnader. Kontrollera Apple-medlemskap https://developer.apple.com/account/ och App Store Connect https://appstoreconnect.apple.com/. Registrera endast godkänt separat försöks-ID och app-post. Automatisk signering via App Store Connect API; om certifikatgränsen nås, stoppa. Ingen återkallelse av äldre certifikat.
2. Skapa privat repo efter namnval. Ladda upp mappen inklusive `.github`, commit till main. Inga automatiska byggstarter.
3. Repository Settings > Secrets and variables > Actions. Variables: BOOTSTRAP_BUNDLE_ID, APPLE_TEAM_ID. Secrets: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_P8 (PEM i råtext). Använd team-API-nyckel med erforderlig uppladdningsbehörighet. Hantera endast i avsedd hemlighetslagring. Använd inte gamla Ad Hoc-profiler.
4. Actions > Bootstrap TestFlight > Run workflow, main, APPROVED (endast efter budget- och kontoavstämning). macos-26, Xcode 26.2, 20 min timeout. Kontrollera att vald runner är standard och att exakt Xcode finns. Avbryt om det inte gör det; ändra inte automatiskt. Loggen visar commit, Xcode, SDK, version, IPA-hash. Apple behandlar bygget efter uppladdning.
5. App Store Connect > TestFlight > intern testgrupp. Hantera eventuella exportfrågor enligt faktiskt innehåll. Installera build 1, testa knapp, ta skärmbild av versionsmetadata.
6. Först efter lyckat telefonprov: ändra `version.env` till 0.1.1 och 2; i SwiftUI lägg till texten Uppdatering verifierad och en tydlig färgändring (t.ex. `.tint(.orange)` på VStack). Commit, kör samma manuella workflow, uppdatera samma app från TestFlight, öppna och verifiera. Spara commit, bygglogg och skärmbild. Build 2 har ITSAppUsesNonExemptEncryption=false för den minimala testappen utan egna krypteringsalgoritmer; ompröva för den framtida produkten.

Stopp: ingen ny distribution om konto, budget eller signering inte godkänts. Leverans 01 godkänd efter båda telefonproven. Ingen ytterligare byggstart krävs för denna leverans. Testprojektet är inte en produktionsapp. Apple varnade vid båda uppladdningarna om krav på iOS 27 SDK/Xcode 27 från april 2027; inga uppladdningsfel.

## Export compliance

`ITSAppUsesNonExemptEncryption` står på `true` sedan Etapp 18. Appen använder
kryptering som ligger utanför Apples undantag för enbart standardiserad
HTTPS/TLS: Curve25519 för nyckelöverenskommelse och signaturer,
ChaCha20-Poly1305 för innehållet, en egen dubbelratchet per meddelande, en
sträckt konstant-tids-hashning av mönsterlåset, och Tor som transport.

`ITSEncryptionExportComplianceCode` är med flit **inte** satt. Den koden
existerar först efter ett CCATS- eller ERN-beslut från amerikanska BIS, och ett
påhittat värde får uppladdningen att falla eller granskningen att backa.

Så länge nyckeln saknas görs deklarationen i App Store Connect, under
App Information → Export Compliance. Frågorna att svara på där:

- Använder appen kryptering? **Ja.**
- Är det enbart kryptering som Apple undantar (standard-HTTPS/TLS, kryptering
  som ingår i iOS)? **Nej** — appen har egen E2EE ovanpå.
- Är appen tillgänglig i Frankrike? Franska myndigheter har en egen
  deklaration som behöver göras separat.

När ett beslut finns: skriv in koden som
`ITSEncryptionExportComplianceCode` i `App/Info.plist`, så slipper varje
uppladdning frågan.
