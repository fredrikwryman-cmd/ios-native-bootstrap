# Leverans 02A — isolerad chatt- och Rabbit/Notes-prototyp

Build 3 / 0.2.0 i testprojektet. Inte en produktionsapp. Ingen kod från tidigare TechRabbit Chat och inga nya beroenden.

## Omfattning
- SwiftUI, 80 lokala syntetiska testmeddelanden, skrivfält, lokal sändning, tangentbord och scroll.
- Öppna Rabbit/Notes skaparsida i separat WKWebView. Skaparlänken är https://rabbitnotes.se/; den faktiska aktuella rutten behöver verifieras på telefonen. Kopiera länken med webbplatsens egen funktion och lägg till den uttryckligen via anteckningsmenyn. Ingen automatisk hämtning av urklipp.
- Kort i chatten för engångslänk. Ingen nätverksförfrågan eller förhandsvisning när kortet skapas. Användaren måste bekräfta öppning. Efter försöket tas länken bort ur kortets modell; kortet visar inte att servern säkert förbrukat den.
- HTTPS, exakta värdar rabbitnotes.se och rabbitnotes.onrender.com, läsrutt /n eller /n.html, obligatoriskt fragment och ingen query. Inga externa navigeringar, ingen automatisk återöppning, ingen JS-brygga, separat icke-persistent WebKit-datalager. Detta är inte en fullständig säkerhetsgranskning; webbplatsens JavaScript och nätverksbeteende förblir en förtroendegräns. Ingen slutdesign, ingen verklig chattöverföring, ingen chattkryptering eller autentisering. Appdata finns i minnet, inte en persistent meddelandedatabas.

## Acceptans på iPhone
1. Uppdatera installerad Build 2 till Build 3. Kontrollera 0.2.0 / Build 3 i prototypens banner.
2. Skriv och skicka flera testmeddelanden; tomt fält får inte kunna skickas. Testa flera rader, öppna/stäng tangentbordet, scrolla upp och ner. Kontrollera att skrivfältet följer tangentbordet och senaste meddelandet är nåbart.
3. Öppna anteckningsmenyn, skapa enbart syntetisk testanteckning i webbplatsen, kopiera hela länken. Stäng vyn och lägg till länken med den uttryckliga inklistringsfunktionen. Inget får förbrukas av att kortet visas.
4. Lägg till fler testmeddelanden och scrolla tillbaka till kortet. Öppna bekräftelsen och avbryt. Öppna på nytt och bekräfta. Kontrollera faktisk läsning. Stäng läsvyn och kontrollera att samma ungefärliga scrollposition och eventuellt utkast finns kvar. Inget automatiskt läsförsök får upprepas.
5. Kontrollera i en separat webbläsare med samma testlänk att den inte kan läsas en andra gång. Testa även felaktig syntetisk länk och avbruten laddning. Ingen riktig känslig information.
6. Dokumentera avvikelser. Leverans 02A är inte godkänd förrän telefonprovet är klart.

## Byggkedja
Befintlig manuella TestFlight-distribution och signering oförändrad. Ett nytt preflight-steg kör syntetiska URL-policytester innan arkivering. Byggstart först efter budgetkontroll. Lokalt Linux-smoketest av kopierad URL-policy: 20/20 kontroller. Den faktiska iOS-koden och WebKit-beteendet är ännu inte verifierade. Inga ändringar på Rabbit/Notes-webbplatsen.
