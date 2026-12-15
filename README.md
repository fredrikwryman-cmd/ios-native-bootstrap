# Leverans 01 — tekniskt försök
Inte ett produktnamn. Ingen äldre appkod. Ingen extern appdependency eller projektgenerator. iOS 18 är ett preliminärt försökskrav. Byggning/signering är inte verifierad på macOS.

## Före körning
1. Kontrollera https://github.com/settings/billing och aktuell Actions-kapacitet, budget samt eventuell överförbrukning. Godkänn inga nya kostnader. Kontrollera Apple-medlemskap https://developer.apple.com/account/ och App Store Connect https://appstoreconnect.apple.com/. Registrera endast godkänt separat försöks-ID och app-post. Kontrollera att befintligt certifikat med privat nyckel är giltigt; ny App Store-profil måste matcha försöks-ID. Ingen återkallelse av äldre certifikat.
2. Skapa privat repo efter namnval. Ladda upp mappen inklusive `.github`, commit till main. Inga automatiska byggstarter.
3. Repository Settings > Secrets and variables > Actions. Variables: BOOTSTRAP_BUNDLE_ID, APPLE_TEAM_ID. Secrets: IOS_DISTRIBUTION_P12_BASE64, IOS_DISTRIBUTION_P12_PASSWORD, IOS_APPSTORE_PROFILE_BASE64, ASC_KEY_ID, ASC_ISSUER_ID, ASC_PRIVATE_KEY_BASE64. Använd team-API-nyckel med erforderlig uppladdningsbehörighet. Base64 är inte kryptering. Hantera endast i avsedd hemlighetslagring. Använd inte gamla Ad Hoc-profiler.
4. Actions > Bootstrap TestFlight > Run workflow, main, APPROVED (endast efter budget- och kontoavstämning). macos-26, Xcode 26.2, 20 min timeout. Kontrollera att vald runner är standard och att exakt Xcode finns. Avbryt om det inte gör det; ändra inte automatiskt. Loggen visar commit, Xcode, SDK, version, IPA-hash. Apple behandlar bygget efter uppladdning.
5. App Store Connect > TestFlight > intern testgrupp. Hantera eventuella exportfrågor enligt faktiskt innehåll. Installera build 1, testa knapp, ta skärmbild av versionsmetadata.
6. Först efter lyckat telefonprov: ändra `version.env` till 0.1.1 och 2; i SwiftUI lägg till texten Uppdatering verifierad och en tydlig färgändring (t.ex. `.tint(.orange)` på VStack). Commit, kör samma manuella workflow, uppdatera samma app från TestFlight, öppna och verifiera. Spara commit, bygglogg och skärmbild.

Stopp: ingen ny distribution om konto, budget eller signering inte godkänts. Leverans 01 förblir ej godkänd tills båda versionerna fungerar på telefonen. Lokal förberedelse får fortsätta.
