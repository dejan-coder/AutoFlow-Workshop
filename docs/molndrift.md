# AutoFlow i molnet

Så här körs AutoFlow hos en molnleverantör i stället för på en egen server-dator, så att programmet nås
från alla datorer och mobiler via en vanlig webbadress med https.

## Rekommendation: Scalingo

| | Scalingo (rekommenderas) | Clever Cloud | Scaleway | Render / DigitalOcean | Hetzner (egen server) |
|---|---|---|---|---|---|
| Bolag | Franskt, EU-ägt | Franskt, EU-ägt | Franskt, EU-ägt | Amerikanska (EU-datacenter) | Tyskt |
| Datacenter | Paris | Paris m.fl. | Paris, Amsterdam, Warszawa | Frankfurt / Amsterdam | Tyskland, Finland |
| Driftsätt | Koppla GitHub, ny version vid varje ändring | Koppla GitHub, stöd för Docker | Bygg och ladda upp container själv | Koppla GitHub | Allt själv |
| Databas | Hanterad PostgreSQL | Hanterad PostgreSQL | Hanterad PostgreSQL | Hanterad PostgreSQL | Du installerar och sköter själv |
| Backup | Daglig + återställning till valfri tidpunkt senaste 7 dagarna | Daglig | Daglig (betalas per GB) | Ingår på betalplaner | Du ordnar själv |
| https och egen domän | Automatiskt (Let's Encrypt) | Automatiskt | Mer att sätta upp | Automatiskt | Du sätter upp själv |
| Ungefärlig kostnad | ca 22 €/mån exkl. moms | liknande | något lägre | ca 13–20 $/mån | ca 5–10 €/mån |

**Varför Scalingo:** bolaget och datan stannar inom EU (enklast för GDPR, ingen amerikansk CLOUD Act),
det fungerar som en "färdig server" där leverantören sköter drift, säkerhetsuppdateringar, https och backup,
och nya versioner av AutoFlow går ut automatiskt när koden på GitHub uppdateras. Hetzner är billigast men
då är man tillbaka i att själv sköta en server, vilket var det vi ville bort från.

**Kostnad (priser hösten 2026, exkl. moms):**
- Container M (512 MB minne): 14,40 €/mån
- PostgreSQL Starter 512 MB (10 GB lagring, daglig backup): 7,20 €/mån
- Summa ca **21,60 €/mån ≈ 240 kr/mån** exkl. moms. Faktureras per minut. 30 dagars gratis provperiod.

Container S (256 MB, 7,20 €) räcker troligen också och sänker kostnaden till ca 160 kr/mån, men M ger marginal.
Kontrollera aktuella priser på scalingo.com/pricing innan du beställer.

**Nackdel:** programmet kräver internet. Om verkstadens uppkoppling går ner kan man fortsätta från mobilen via 4G/5G.

## Vad koden redan gör

- **Konfiguration via miljövariabler** (`server/src/config.ts`). I drift (`NODE_ENV=production`) krävs databasadress,
  inloggningskakan skickas bara över https och http-besök skickas vidare till https.
- **Databasmigreringar** körs automatiskt efter varje ny version (`postdeploy` i `Procfile`) och vid start. Ett lås i databasen
  hindrar att två körningar krockar.
- **Hälsokontroll** på `/health` som även kontrollerar databasen (svarar 503 om den inte nås).
- **Skydd vid första start:** i drift krävs en installationskod (`SETUP_TOKEN`) för att skapa den första administratören,
  så att ingen annan som hittar adressen hinner före.
- **Snygg nedstängning** vid omstart och nya versioner, och säkerhetsrubriker på alla svar.
- **Egen backup** med `server/scripts/backup.sh` (utöver leverantörens automatiska).

## Miljövariabler

| Variabel | Värde på Scalingo | Hemlig? |
|---|---|---|
| `NODE_ENV` | `production` | nej |
| `DATABASE_SSL` | `no-verify` (krypterad anslutning till Scalingos databas) | nej |
| `SETUP_TOKEN` | lång slumpmässig kod, minst 12 tecken | **ja** |
| `SMS_PROVIDER` | `log` tills SMS ska skickas på riktigt, sedan `46elks` | nej |
| `SMS_46ELKS_USERNAME`, `SMS_46ELKS_PASSWORD` | från 46elks | **ja** |
| `VEHICLE_LOOKUP_URL`, `VEHICLE_LOOKUP_TOKEN` | från fordonsdataleverantören | **ja** (token) |

`SCALINGO_POSTGRESQL_URL` och `PORT` sätter Scalingo själv. Hemliga värden skrivs bara in hos Scalingo, aldrig i git, chatt eller anteckningar.

## Steg för steg: det här gör du själv

### 1. Se till att koden ligger på main
Pull requesten med verkstadssystemet och den här pull requesten för molndrift ska vara godkända och sammanslagna
(merge) på GitHub först. Scalingo hämtar koden från `main`.

### 2. Skapa konto
1. Gå till **scalingo.com** och välj *Sign up*. Registrera dig gärna med ditt GitHub-konto, då blir kopplingen enklare.
2. Provperioden är 30 dagar och kräver inget kort. Lägg in betalkort eller faktureringsuppgifter (företagets namn
   och momsnummer) under *Billing* innan provperioden tar slut.

### 3. Skapa appen
1. Klicka **Create an application**. Namn till exempel `autoflow-verkstad`. Välj region **osc-fr1 (Paris)**.
2. Under **Code** → **GitHub**: koppla repot `dejan-coder/AutoFlow-Workshop`, gren `main`, och slå på **Auto deploy**.

### 4. Lägg till databasen
1. I appen: **Resources** → **Add an addon** → **PostgreSQL**, plan **Starter 512M**.
2. Scalingo skapar variabeln `SCALINGO_POSTGRESQL_URL` automatiskt. AutoFlow använder den utan att du behöver göra något.

### 5. Sätt miljövariabler
I appen: **Environment** → lägg till:
- `NODE_ENV` = `production`
- `DATABASE_SSL` = `no-verify`
- `SETUP_TOKEN` = en lång slumpmässig kod (minst 12 tecken, gärna 30). Spara den i din lösenordshanterare, du behöver den i steg 7.
- `SMS_PROVIDER` = `log`

### 6. Starta första versionen
1. Under **Resources** → **Containers**: välj storlek **M** och 1 container för `web`.
2. Under **Deployments** klickar du **Trigger deployment** (eller gör en ändring på `main`). Bygget tar några minuter.
3. När det är klart: öppna adressen `https://autoflow-verkstad.osc-fr1.scalingo.io` (ditt appnamn). Lägg till `/health`
   i slutet: där ska det stå `"status":"ok"`.

### 7. Skapa administratören
Öppna programmet. Fyll i **installationskoden** (din `SETUP_TOKEN`), ditt namn, e-post och lösenord. Därefter loggar du
in som vanligt och lägger till övriga användare under Inställningar. Koden behövs bara den här enda gången.

Kör **inte** `npm run seed` i molnet: det skapar demokonton med kända lösenord.

### 8. Egen domän (valfritt, rekommenderas)
1. I appen: **Settings** → **Domains** → lägg till t.ex. `verkstad.dittforetag.se`.
2. Hos domänleverantören: skapa en **CNAME**-post `verkstad` som pekar på `autoflow-verkstad.osc-fr1.scalingo.io`.
3. Scalingo ordnar https-certifikatet automatiskt när DNS har slagit igenom (oftast inom en timme).

### 9. Backup
- **Automatiskt:** Starter-planen tar daglig backup och kan återställa databasen till valfri tidpunkt de senaste 7 dagarna
  (databasens sida → **Backups**).
- **Egen kopia en gång i månaden:** ladda ner senaste backupen från databasens sida och spara den utanför Scalingo
  (t.ex. krypterad molnlagring eller extern disk). Alternativt `server/scripts/backup.sh`.
- **Testa återställning** någon gång per halvår, så att du vet att det fungerar.

### 10. Flytta in data från den gamla servern (om det finns riktig data)
Ta en backup från den gamla databasen med `server/scripts/backup.sh` och läs in den med `pg_restore`
(kommandot står i skriptet). Gör det innan administratören skapas i steg 7, mot en tom databas.

### 11. SMS och fordonsuppslag (när det är dags)
Lägg till `SMS_46ELKS_USERNAME`, `SMS_46ELKS_PASSWORD` och ändra `SMS_PROVIDER` till `46elks` under **Environment**.
Appen startar om av sig själv med de nya värdena.

## Egen drift med Docker
`Dockerfile` och `docker-compose.yml` fungerar fortfarande för den som vill köra hos en annan leverantör
(t.ex. Clever Cloud) eller på egen server. Sätt samma miljövariabler som ovan; bakom egen https-proxy behöver proxyn
skicka `X-Forwarded-Proto`.
