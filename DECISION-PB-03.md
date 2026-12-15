# PB-03 — Separat Rabbit/Notes-läsare (LÅST 2026-12-15)

Godkänt av Fredrik i chatten. Kompletterar PB-02. Funktion och presentationstyp är låsta; visuell slutdesign är uttryckligen inte låst.

## Bindande funktionella krav

1. Vanlig chatttext och Rabbit/Notes-anteckningar är skilda meddelandetyper i appens modell och presentation. En anteckning får aldrig presenteras som vanlig chatttext, inte heller efter öppning.
2. En skickad engångsanteckning visas i konversationen som ett särskilt klickbart Rabbit/Notes-kort, tydligt identifierat som engångsanteckning. Förhandsvisningen får inte hämta, dekryptera eller förbruka anteckningen.
3. Öppning sker inuti appen, i en separat läsvy ovanpå konversationen. Ingen automatisk övergång till Safari eller annan extern webbläsare. Mottagaren ska tydligt kunna identifiera Rabbit/Notes och engångskaraktären även i läsvyn.
4. Användaren gör ett uttryckligt val innan anteckningen förbrukas. Lösenordsskydd och felhantering följer befintligt Rabbit/Notes-protokoll. Inga automatiska omförsök vid oklar förbrukningsstatus.
5. Dekrypterad text visas endast i den särskilda läsytan, aldrig som en vanlig chattbubbla, förhandsvisning, notis eller historikpost. Klartext får inte sparas i beständig lagring eller loggas av läsaren. När läsvyn avslutas ska den inte kunna återställas via navigation.
6. Stängning eller avbrytande återför användaren till samma konversation och bevarar scrollposition och eventuellt chattutkast. Kortet finns kvar med en saklig status; ett öppningsförsök får inte felaktigt anges som bekräftad förbrukning.
7. Native SwiftUI-läsare är implementationens mål, efter godkända kompatibilitetstester. Befintlig isolerad WKWebView kan användas som övergång under prototypfasen; den är inte den slutliga funktionens beroende.

## Visuell design — ej låst

Ingen slutlig färgpalett, typografi, proportion, materialkänsla, biljettlayout, animation eller detaljplacering beslutas nu. Provisoriska SwiftUI-komponenter får användas för att testa funktionerna. Den särskilda läsvyn ska vara strukturellt separerad från chatten och kunna designas om utan ändringar i protokoll eller meddelandemodell. Slutlig visuell harmonisering görs först när Fredrik har godkänt designen. Rabbitnotes.se ändras inte inom detta uppdrag.

## Acceptans

- Vanlig text och anteckningskort kan särskiljas både visuellt och funktionellt.
- Ett kort skapar ingen förbrukning innan uttrycklig öppning.
- En native skapad syntetisk anteckning kan öppnas i appens separata läsvy; en annan native skapad anteckning kan öppnas i webbläsare med samma protokoll.
- Rätt lösenord fungerar, fel lösenord förbrukar inte anteckningen; återkallelse och giltighet verifieras.
- Stängning återgår till samma konversation, utkast och scrollposition; innehållet återkommer inte som chatthistorik eller via bakåtnavigation.
- Nytt försök efter lyckad engångsöppning ger inget läsbart innehåll; nätverksavbrott och oklar status hanteras utan falska löften.
- Funktionerna verifieras på fysisk iPhone innan leveransen godkänns. Ingen verklig känslig information används i prototypen.

## Status

Krav låst. Build 4 har redan separat WKWebView-läsning; användaren har bekräftat läsning och visat att samma länk inte kan läsas igen i Safari. Fullständig scroll-/utkastsverifiering återstår. Native kryptokompatibilitet, native skapande och native läsare är ännu inte verifierade eller färdigimplementerade. Ingen ny byggning startas genom detta dokument.
