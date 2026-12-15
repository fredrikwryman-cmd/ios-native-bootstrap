# PB-02 — Native Rabbit/Notes anteckningsläge (LÅST 2026-12-15)

Godkänt av Fredrik i chatten. Detta ersätter tidigare plan för skapande via inbäddad webbläsare. Funktionsbeslut, inte slutdesign.

## Låst användarflöde
1. Aktivera anteckningsläge i konversationens ordinarie skrivfält.
2. Skriv anteckning; standardgiltighet 24 h, alternativ 1 h, 7 d, 30 d; valfritt lösenordsskydd.
3. Tryck Kryptera. Skapa anteckningen med Rabbit/Notes befintliga protokoll och API. Efter bekräftat skapande ersätts klartextutkastet av en färdig engångslänk (visad som ett säkert grafiskt utkast, inte rå nyckel).
4. Tryck Skicka separat. Ingen automatisk sändning. Befintligt grafiskt Rabbit/Notes-kort används i konversationen.

Behåll återkallelse för avsändaren, med separat återkallelsenykel som aldrig följer med mottagarlänken. Behåll även vanlig inklistring av en externt skapad Rabbit/Notes-länk i skrivfältet. Ta bort separat menyval Lägg till anteckningslänk och inklistringsvy när det nya flödet ersätter prototypen. Ingen webbläsare eller urklipp behövs för native skapande. Befintlig WebKit-läsning kan kvarstå under prototypfasen; native läsare är inte beslutad. Slutlig visuell integration först efter godkänd och låst webbdesign. Rabbitnotes.se och dess server ändras inte utan separat beslut.

## Nästa tekniska etapp
- 02A.2a: isolerat kompatibilitetstest av native V1-kryptografi mot den faktiska webbimplementationen, syntetiska data, inga nätverksanrop.
- 02A.2b: först efter godkänt kryptotest, native API-klient, separat läs- och återkallelsehemlighet, hantering av fel/okänd skapandestatus (ingen blind automatisk retry), utkastets tillstånd och UX.
- 02A.2c: fysisk telefon: native skapad länk läsbar i webbläsare och app (olika engångsanteckningar), rätt/fel lösenord, återkallelse, TTL, ingen extra öppning vid förhandsvisning, avbrott, återgång till chatten. Ingen känslig data i prototyp.
- 02B (röst) förblir separat.

Native chattöverföring, chattens E2EE, autentisering och persistent säker lagring är ännu inte implementerade. Prototype Build 4 är bevis på huvudflödet, inte produktionsgodkännande.

## Protokollkälla och observerade krav
Rabbit Notes main, filblobbar: protocol.mjs f7b878bf8b96ff72205daef806a0f27970428ee5; client.mjs 5f87aafaff00a6197d853fd8e5f3987f680e808a; reader.mjs 72a7d0708fa80875e1788109f4993897ff468aae; server.mjs 76ea3d3d16fd0b82125a2b05113c6eae75c1d39f; storage.mjs 015ed37a3eed3b0affb537c1a2ac3ab4eee118d1.
- V1: slumpmässiga separata 32-byte läs- och återkallelsenycklar, 16-byte server-ID, 12-byte IV, AES-256-GCM (ciphertext följt av 16-byte tag), HKDF-SHA256, PBKDF2-HMAC-SHA256 600000 iterationer för lösenord, NFC, separata labels/AAD enligt källan. 1–10000 Unicode-kodpunkter, lösenord 12–256 efter NFC.
- Fragment: kanonisk base64url utan padding av 51 bytes: version, typ, flagga, ID, nyckel. Typ 1 läsning; typ 2 återkallelse med flagga 0.
- POST /api/v1/notes med exakt v, iv, ct, vh, rh, ttl; svar 201 med id, expires_at. Server kräver JSON och godkänt Origin. Native HTTP-beteende måste verifieras; ingen serverpolicy luckras upp. POST /api/v1/revoke med v,id,r; 202 innebär villkorad bekräftelse, inte bevis på om en anteckning redan var förbrukad.
- Protokollfilen beskriver sig själv som isolerad prototyp; PBKDF2-parametern är märkt kandidat. Full säkerhetsgranskning och produktionsgodkännande återstår.
