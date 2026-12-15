# Leverans 02A — isolerad chatt- och Rabbit/Notes-prototyp

Build 3 / 0.2.0 installerad på iPhone. Skapande och kopiering i WKWebView samt långa lokala textmeddelanden verifierade via skärmbilder. Build 4 / 0.2.1 förberedd för att rätta den observerade länkformatsavvikelsen. Inte en produktionsapp. Ingen kod från tidigare TechRabbit Chat och inga nya beroenden.

## Omfattning
- SwiftUI, 80 lokala syntetiska testmeddelanden, skrivfält, lokal sändning, tangentbord och scroll.
- Öppna Rabbit/Notes skaparsida i separat WKWebView. Skaparlänken är https://rabbitnotes.se/; den faktiska aktuella rutten behöver verifieras på telefonen. Kopiera länken med webbplatsens egen funktion och lägg till den uttryckligen via anteckningsmenyn. Ingen automatisk hämtning av urklipp.
- Kort i chatten för engångslänk. Ingen nätverksförfrågan eller förhandsvisning när kortet skapas. Användaren måste bekräfta öppning. Efter försöket tas länken bort ur kortets modell; kortet visar inte att servern säkert förbrukat den.
- HTTPS, exakta värdar rabbitnotes.se och rabbitnotes.onrender.com, läsrutt /n, /n.html, /sv/n eller /en/n, obligatoriskt fragment och endast den valfria publika bildparametern b=1–5. Formatet bekräftat i Rabbit Notes web/src/create.ts. En giltig fristående länk som skickas i skrivfältet blir också ett anteckningskort. Inga externa navigeringar, ingen automatisk återöppning, ingen JS-brygga, separat icke-persistent WebKit-datalager. Detta är inte en fullständig säkerhetsgranskning; webbplatsens JavaScript och nätverksbeteende förblir en förtroendegräns. Ingen slutdesign, ingen verklig chattöverföring, ingen chattkryptering eller autentisering. Appdata finns i minnet, inte en persistent meddelandedatabas.

## Acceptans på iPhone
1. Uppdatera installerad Build 3 till Build 4. Kontrollera 0.2.1 / Build 4 i prototypens banner.
2. Skriv och skicka flera testmeddelanden; tomt fält får inte kunna skickas. Testa flera rader, öppna/stäng tangentbordet, scrolla upp och ner. Kontrollera att skrivfältet följer tangentbordet och senaste meddelandet är nåbart.
3. Öppna anteckningsmenyn, skapa enbart syntetisk testanteckning i webbplatsen, kopiera hela länken. Stäng vyn och lägg till länken med den uttryckliga inklistringsfunktionen. Inget får förbrukas av att kortet visas.
4. Lägg till fler testmeddelanden och scrolla tillbaka till kortet. Öppna bekräftelsen och avbryt. Öppna på nytt och bekräfta. Kontrollera faktisk läsning. Stäng läsvyn och kontrollera att samma ungefärliga scrollposition och eventuellt utkast finns kvar. Inget automatiskt läsförsök får upprepas.
5. Kontrollera i en separat webbläsare med samma testlänk att den inte kan läsas en andra gång. Testa även felaktig syntetisk länk och avbruten laddning. Ingen riktig känslig information.
6. Dokumentera avvikelser. Leverans 02A är inte godkänd förrän telefonprovet är klart.

## Byggkedja
Befintlig manuella TestFlight-distribution och signering oförändrad. Ett nytt preflight-steg kör syntetiska URL-policytester innan arkivering. Byggstart först efter budgetkontroll. Build 3: 20/20 URL-policykontroller på macOS, kompilering och distribution godkända. Build 4 utökar till 40 kontroller; ännu inte verifierade i CI. Fullständig läsning och engångsförbrukning återstår att verifiera på iPhone. Inga ändringar på Rabbit/Notes-webbplatsen.

## Grafiska länkkort (Build 4)
Använder Rabbit/Notes original-OG-bilder från `web/landing/rabbitnotes-og-note-*.jpg` (sv/en, standardbild och fem varianter per språk), inbundlade i appen. Parametern b väljer bild; språk väljer titel och bild. Inga nätverksanrop för förhandsvisningen och ingen nyckel i kortets synliga innehåll. Efter öppningsförsök behålls enbart offentlig förhandsvisningsmetadata. Utseendet följer användarens iMessage-referens, inte en låst slutdesign för hela appen. 12 nya assetkontroller inför arkivering; kompilering, bildvisning och öppning behöver verifieras på telefonen. Inga ändringar på Rabbit/Notes-webbplatsen.
