# AutoFlow på egna datorer

En Windows-dator i verkstaden är **server** och en annan är **backup**. I verkstaden är Autodena server och Dejan backup.
Datorer och mobiler når programmet varifrån som helst via Tailscale, ett privat krypterat nätverk för verkstadens egna
enheter. Ingen port öppnas mot internet. Alternativet är [drift i molnet](molndrift.md).

## Förbered
- Två datorer med Windows 10 eller 11 (64-bitars). Servern måste alltid vara på och ha internet för att nås utifrån.
- Ett konto på [tailscale.com](https://tailscale.com). Gratisplanen är för privat bruk, så ett företag behöver en betald
  plan. Se [aktuella priser](https://tailscale.com/pricing).
- Slå på **MagicDNS** och **HTTPS Certificates** under *DNS* på [login.tailscale.com](https://login.tailscale.com/admin/dns).
  Datorernas namn syns då i ett offentligt certifikatregister, men programmet går inte att nå utan Tailscale.

## Installera
Ladda ner koden till datorn, öppna PowerShell med **Kör som administratör** i mappen och kör ett av kommandona.
Node.js, PostgreSQL och Tailscale installeras om de saknas.
Det går också att dubbelklicka på `windows\installera-server.cmd` eller `windows\installera-backup.cmd`.

**1. Servern (Autodena)**
```powershell
powershell -ExecutionPolicy Bypass -File windows\installera.ps1 -Roll Server
```
Öppna adressen som visas och skapa administratören med installationskoden.

**2. Backup-datorn (Dejan)**
```powershell
powershell -ExecutionPolicy Bypass -File windows\installera.ps1 -Roll Backup
```
Skriptet frågar efter adressen i `C:\AutoFlow\adress-till-backup.txt` på servern. Den innehåller ett lösenord som kan läsa
hela databasen. Flytta den med ett USB-minne eller en lösenordshanterare, inte med mejl eller chatt.

**3. Övriga datorer och mobiler:** installera Tailscale, logga in med verkstadens konto och öppna
`https://autodena.<ert nät>.ts.net`.

**4. Stäng av nyckelns utgångsdatum** för Autodena och Dejan: *Machines → datorn → Disable key expiry* på
[login.tailscale.com](https://login.tailscale.com/admin/machines). Annars kopplas datorerna ner efter en tid.

Lägg till `-BackupCopyDir E:\AutoFlow-backup` för att även spara backuperna på en extern disk.
Kör inte `npm run seed` på datorerna: det skapar demokonton med kända lösenord.

## Backup
- Servern sparar en backup varje timme. Backup-datorn hämtar en egen kopia varje timme och läser in den.
- Allt från de två senaste dygnen sparas, därefter en backup per dag i 30 dagar.
- På backup-datorn går det att läsa allt men inte ändra. En rad överst visar hur gammal kopian är.
- Resultatet står i `C:\AutoFlow\logg\kopia.log`. Titta där ibland: inget larm skickas om kopieringen slutar fungera.

## Om servern slutar fungera
**Det som gjorts på servern efter senaste kopian följer inte med**, normalt högst en timmes arbete. Har Dejan varit avstängd
är kopian äldre. Kontrollera tiden överst i programmet, och jämför särskilt senaste fakturanumret innan ni fakturerar.

1. Stäng av servern eller dra ur nätverkskabeln. Två servrar igång samtidigt ger dubbla fakturanummer.
2. Kör på Dejan, som administratör:
   ```powershell
   powershell -ExecutionPolicy Bypass -File C:\AutoFlow\byt-lage.ps1 -Lage Server
   ```
3. Arbeta på `https://dejan.<ert nät>.ts.net` tills servern är lagad. SMS och fordonsuppslag fungerar bara om de är inställda
   i `autoflow.env` även på Dejan.

## Tillbaka till servern
1. På Dejan: `C:\AutoFlow\byt-lage.ps1 -Lage Lamna`. Då går det inte längre att ändra där, och allt sparas i
   `C:\AutoFlow\backup\till-servern-….dump`.
2. Starta servern och kopiera filen dit. Kör på servern:
   ```powershell
   powershell -ExecutionPolicy Bypass -File C:\AutoFlow\aterstall.ps1 -Fil C:\sökväg\till-servern-….dump
   ```
   Det ersätter allt på servern. Det som fanns där sparas först som `fore-aterstallning-….dump`, även det som aldrig hann kopieras.
3. Kontrollera att senaste arbetet finns på servern.
4. På Dejan: `C:\AutoFlow\byt-lage.ps1 -Lage Backup`.

Prova hela bytet en gång innan ni behöver det. `aterstall.ps1` används också för att gå tillbaka till en äldre backup.

## Bra att veta
- I verkstadens nätverk går servern även att nå utan internet på `http://autodena:3000`. Den trafiken är okrypterad, så ha
  kunder på ett separat gästnät. Nätverket ska vara inställt som **Privat** i Windows.
- Inställningar och lösenord finns i `C:\AutoFlow\autoflow.env`. Starta om datorn efter en ändring. Dela inte filen.
- **Uppdatera:** ladda ner den nya koden och kör samma kommando igen, först på servern och sedan på backup-datorn.
