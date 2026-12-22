# AutoFlow på en egen server-dator

En Windows-dator i verkstaden kör programmet och databasen. De andra datorerna, surfplattorna och mobilerna öppnar
AutoFlow i webbläsaren via verkstadens nätverk. All data sparas på server-datorn.

Alternativet är [drift i molnet](molndrift.md), som passar bättre om programmet ska nås utanför verkstaden.

## Installera
Kräver Windows 10 eller 11 (64-bitars) och internet under installationen.

1. Ladda ner koden till server-datorn.
2. Öppna PowerShell med **Kör som administratör** i mappen med koden och kör:
   ```powershell
   powershell -ExecutionPolicy Bypass -File windows\installera-server.ps1 -BackupCopyDir E:\AutoFlow-backup
   ```
   `-BackupCopyDir` är valfri men rekommenderas: en mapp på en extern disk. Upptagna portar kan bytas med `-Port` och `-DbPort`.
3. Skriptet skriver ut adressen för de andra datorerna, till exempel `http://autodena:3000`, och en installationskod.
   Öppna adressen och skapa administratören med koden.

Skriptet installerar Node.js 22 och PostgreSQL 17 om de saknas, startar AutoFlow automatiskt med datorn, öppnar
brandväggen för det lokala nätverket, stänger av viloläge på nätström och schemalägger daglig backup.

Kör inte `npm run seed` på servern: det skapar demokonton med kända lösenord.

## Bra att veta
- Server-datorn måste vara påslagen när någon använder programmet. Ingen behöver vara inloggad på den.
- Nätverket på server-datorn ska vara inställt som **Privat** i Windows. Annars släpps de andra datorerna inte in.
- Be routern alltid ge server-datorn samma IP-adress (DHCP-reservation), om datornamnet inte fungerar som adress.
- Trafiken i nätverket är okrypterad (http). Använd ett lösenordsskyddat nätverk och ha kunder på ett separat gästnät.
- Öppna **inte** porten i routern mot internet.

## Filer i `C:\AutoFlow`
| Plats | Innehåll |
|---|---|
| `app` | Programmet |
| `databas` | Databasen. Kopiera inte mappen medan den körs, använd backup |
| `backup` | Dagliga backuper kl. 18.30, sparas i 30 dagar |
| `logg` | `autoflow.log` och `backup.log` |
| `autoflow.env` | Inställningar och lösenord, till exempel för SMS. Dela inte filen |

Efter en ändring i `autoflow.env`: starta om datorn.

## Uppdatera
Ladda ner den nya koden och kör samma skript igen. Det tar en backup först och behåller databasen och inställningarna.

## Återställa en backup
Skriver över det som finns i databasen. Kör som administratör, med lösenordet från `DATABASE_URL` i `autoflow.env`:
```powershell
& "C:\Program Files\PostgreSQL\17\bin\pg_restore.exe" --clean --if-exists --no-owner --no-acl -h 127.0.0.1 -p 5433 -U autoflow -d autoflow C:\AutoFlow\backup\autoflow-ÅÅÅÅMMDD-TTMMSS.dump
```
Prova en återställning någon gång per halvår. Finns backupen bara på server-datorn försvinner den om disken går sönder.
