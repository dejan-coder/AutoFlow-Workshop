<#
.SYNOPSIS
  Installerar AutoFlow på en Windows-dator i verkstaden: som server eller som backup till servern.

.DESCRIPTION
  -Roll Server   Datorn som alla arbetar mot. Sparar en backup av databasen varje timme.
  -Roll Backup   Hämtar en kopia från servern varje timme. Allt går att läsa, och datorn kan ta över (byt-lage.ps1).

  Båda nås varifrån som helst via Tailscale, ett privat nätverk för verkstadens egna datorer och mobiler. Inget
  öppnas mot internet. Kör skriptet igen från en nyare version av koden för att uppdatera; databasen behålls.

  Kör i PowerShell som administratör, från mappen med koden:
    powershell -ExecutionPolicy Bypass -File windows\installera.ps1 -Roll Server

.PARAMETER BackupCopyDir
  Extra mapp för backupkopior, helst på en extern disk, t.ex. E:\AutoFlow-backup.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][ValidateSet('Server', 'Backup')][string]$Roll,
  [string]$InstallDir = 'C:\AutoFlow',
  [ValidateRange(1, 65535)][int]$Port = 3000,
  [ValidateRange(1, 65535)][int]$DbPort = 5433,
  [string]$BackupCopyDir = ''
)

Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

$source = Split-Path -Parent $PSScriptRoot
$appDir = Join-Path $InstallDir 'app'
$dataDir = Join-Path $InstallDir 'databas'
$backupDir = Join-Path $InstallDir 'backup'
$logDir = Join-Path $InstallDir 'logg'
$envFile = Join-Path $InstallDir 'autoflow.env'
$dbService = 'AutoFlowDatabas'
$appTask = 'AutoFlow'
$copyTask = 'AutoFlow kopia'

function Step([string]$text) { Write-Host "`n== $text" -ForegroundColor Cyan }

# Kör ett program och avbryt om det misslyckas
function Run([string]$exe, [string[]]$arguments) {
  & $exe @arguments
  if ($LASTEXITCODE -ne 0) { throw "$(Split-Path -Leaf $exe) misslyckades (felkod $LASTEXITCODE)." }
}

function New-Secret([int]$bytes) {
  $buffer = New-Object byte[] $bytes
  $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
  $rng.GetBytes($buffer)
  $rng.Dispose()
  return -join ($buffer | ForEach-Object { $_.ToString('x2') })
}

function Write-Ascii([string]$path, [string[]]$lines) {
  [IO.File]::WriteAllLines($path, $lines, [Text.Encoding]::ASCII)
}

# SID i stället för namn, eftersom kontonamnen är översatta i svenska Windows
function Set-Access([string]$path, [string[]]$grants) {
  Run 'icacls.exe' (@($path, '/inheritance:r', '/grant:r') + $grants + '/q')
}

function Update-Path {
  $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
}

function Install-Package([string]$id, [string]$override) {
  if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
    throw "winget saknas. Installera 'App Installer' från Microsoft Store, eller installera $id för hand, och kör skriptet igen."
  }
  $arguments = @('install', '--id', $id, '--exact', '--source', 'winget', '--accept-package-agreements', '--accept-source-agreements')
  if ($override) { $arguments += @('--override', $override) } else { $arguments += '--silent' }
  Run 'winget' $arguments
  Update-Path
}

function Find-Node {
  $candidates = @("$env:ProgramFiles\nodejs\node.exe")
  $command = Get-Command node.exe -ErrorAction SilentlyContinue
  if ($command) { $candidates += $command.Source }
  foreach ($candidate in $candidates) {
    # Måste ligga under Program Files: tjänstkontot når inte en Node som är installerad för en enskild användare
    if ((Test-Path $candidate) -and $candidate.StartsWith($env:ProgramFiles, [StringComparison]::OrdinalIgnoreCase)) {
      $major = [int]((& $candidate --version).TrimStart('v').Split('.')[0])
      if ($major -ge 22) { return $candidate }
    }
  }
  return $null
}

# pg_dump kan inte ta backup av en server som är nyare än sig själv, så använd en aktuell huvudversion
function Find-PostgresBin {
  $root = Join-Path $env:ProgramFiles 'PostgreSQL'
  if (-not (Test-Path $root)) { return $null }
  $versions = Get-ChildItem $root -Directory |
    Where-Object { $_.Name -match '^\d+$' -and [int]$_.Name -ge 18 -and (Test-Path (Join-Path $_.FullName 'bin\initdb.exe')) } |
    Sort-Object { [int]$_.Name } -Descending
  foreach ($version in $versions) { return (Join-Path $version.FullName 'bin') }
  return $null
}

function Get-TailscaleStatus {
  $json = & $tailscale status --json
  return ($json -join "`n") | ConvertFrom-Json
}

# Provar anslutningen innan något ställs in. Lösenordet skickas som miljövariabel, inte på kommandoraden.
function Test-Server([string]$address) {
  $uri = $address -as [Uri]
  if (-not $uri -or -not $uri.IsAbsoluteUri -or @('postgres', 'postgresql') -notcontains $uri.Scheme -or $uri.UserInfo -notmatch ':' -or $uri.AbsolutePath.Length -lt 2) {
    Write-Warning 'Adressen ska se ut så här: postgresql://användare:lösenord@server:5432/databas'
    return $false
  }
  $login = $uri.UserInfo.Split([char[]]':', 2)
  $env:PGPASSWORD = [Uri]::UnescapeDataString($login[1])
  $env:PGCONNECT_TIMEOUT = '20'
  $env:PGSSLMODE = $(if ($uri.Query -match '[?&]sslmode=([a-z-]+)') { $Matches[1] } else { 'require' })
  $port = $(if ($uri.Port -gt 0) { $uri.Port } else { 5432 })
  try {
    & (Join-Path $pgBin 'psql.exe') -X -q -o NUL -h $uri.Host -p $port -U ([Uri]::UnescapeDataString($login[0])) -d ([Uri]::UnescapeDataString($uri.AbsolutePath.Trim('/'))) -c 'SELECT count(*) FROM schema_migrations'
    return $LASTEXITCODE -eq 0
  } finally {
    Remove-Item Env:\PGPASSWORD, Env:\PGSSLMODE
  }
}

# Stoppar bara AutoFlows egen process, aldrig andra Node-program på datorn
function Stop-AutoFlow {
  if (Get-ScheduledTask -TaskName $appTask -ErrorAction SilentlyContinue) { Stop-ScheduledTask -TaskName $appTask }
  $needle = $envFile.ToLowerInvariant()
  Get-CimInstance Win32_Process -Filter "Name = 'node.exe'" |
    Where-Object { $_.CommandLine -and $_.CommandLine.ToLowerInvariant().Contains($needle) } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
}

# ---- Kontroller innan något ändras ----
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
if (-not ([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  throw 'Öppna PowerShell med "Kör som administratör" och kör skriptet igen.'
}
if ($InstallDir -match '\s') { throw 'InstallDir får inte innehålla mellanslag.' }
if (-not (Test-Path (Join-Path $source 'server\src\index.ts'))) { throw "Hittar inte programmets kod i $source." }
if ($source.TrimEnd('\') -eq $appDir) { throw 'Kör skriptet från den nedladdade koden, inte från installationsmappen.' }

$upgrade = Test-Path $envFile
if ((Test-Path (Join-Path $dataDir 'PG_VERSION')) -and -not $upgrade) {
  throw "Det finns en databas i $dataDir men $envFile saknas. Avbryter så att inga data skrivs över. Är det rester av en avbruten installation, ta bort mappen och tjänsten ($dbService) och kör igen."
}
if ($upgrade) {
  # En uppdatering behåller portarna från installationen
  foreach ($line in Get-Content $envFile) {
    if ($line -match '^PORT=(\d+)$') { $Port = [int]$Matches[1] }
    if ($line -match '^DATABASE_URL=.*:(\d+)/autoflow$') { $DbPort = [int]$Matches[1] }
  }
} else {
  foreach ($p in @($Port, $DbPort)) {
    if (Get-NetTCPConnection -LocalPort $p -State Listen -ErrorAction SilentlyContinue) {
      throw "Port $p används redan av ett annat program. Välj en annan med -Port eller -DbPort."
    }
  }
}

Step 'Kontrollerar Node.js och PostgreSQL'
$node = Find-Node
if (-not $node) {
  Install-Package 'OpenJS.NodeJS.22' ''
  $node = Find-Node
  if (-not $node) { throw 'Node.js 22 eller nyare hittades inte efter installationen.' }
}
$npm = Join-Path (Split-Path -Parent $node) 'npm.cmd'

if ($upgrade) {
  # Databasfilerna kan bara läsas av samma huvudversion som skapade dem
  $major = (Get-Content (Join-Path $dataDir 'PG_VERSION') -TotalCount 1).Trim()
  $pgBin = Join-Path $env:ProgramFiles "PostgreSQL\$major\bin"
  if (-not (Test-Path (Join-Path $pgBin 'pg_restore.exe'))) { throw "PostgreSQL $major saknas i $pgBin." }
} else {
  $pgBin = Find-PostgresBin
  if (-not $pgBin) {
    $servicesBefore = @(Get-Service 'postgresql-x64-*' -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
    Install-Package 'PostgreSQL.PostgreSQL.18' "--mode unattended --unattendedmodeui none --superpassword $(New-Secret 16) --disable-components pgAdmin,stackbuilder"
    $pgBin = Find-PostgresBin
    if (-not $pgBin) { throw 'PostgreSQL hittades inte efter installationen.' }
    # AutoFlow kör en egen databas. Standarddatabasen som installationsprogrammet nyss skapade behövs inte.
    Get-Service 'postgresql-x64-*' -ErrorAction SilentlyContinue | Where-Object { $servicesBefore -notcontains $_.Name } | ForEach-Object {
      Stop-Service $_.Name
      Set-Service $_.Name -StartupType Manual
    }
  }
}
Write-Host "Node: $node"
Write-Host "PostgreSQL: $pgBin"

$settingsFile = Join-Path $InstallDir 'installning.json'
$serverUrl = ''
if ((Test-Path $settingsFile) -and (Get-Item $settingsFile).Length -gt 0) {
  $saved = Get-Content $settingsFile -Raw -Encoding UTF8 | ConvertFrom-Json
  if ($saved.Roll -ne $Roll) { throw "Datorn är redan installerad som $($saved.Roll). Använd byt-lage.ps1 om backup-datorn ska ta över." }
  $serverUrl = $saved.ServerUrl
  if (-not $BackupCopyDir) { $BackupCopyDir = $saved.CopyDir }
}

Step 'Ansluter till Tailscale'
$tailscale = Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'
if (-not (Test-Path $tailscale)) {
  Install-Package 'Tailscale.Tailscale' ''
  if (-not (Test-Path $tailscale)) { throw 'Tailscale hittades inte efter installationen.' }
}
if ((Get-TailscaleStatus).BackendState -ne 'Running') {
  Write-Host 'Logga in i webbläsaren med verkstadens Tailscale-konto. Använd samma konto på alla datorer och mobiler.'
  Run $tailscale @('up', '--unattended')
}
# Fortsätt vara ansluten även när ingen är inloggad i Windows
Run $tailscale @('set', '--unattended=true')
$tailnetName = (Get-TailscaleStatus).Self.DNSName.TrimEnd('.')
if (-not $tailnetName) { throw 'Datorn fick inget namn i Tailscale. Slå på MagicDNS under DNS på login.tailscale.com och kör skriptet igen.' }

if ($Roll -eq 'Backup') {
  Step 'Kontrollerar anslutningen till servern'
  while (-not ($serverUrl -and (Test-Server $serverUrl))) {
    Write-Host 'Klistra in adressen från filen adress-till-backup.txt på servern. Den visas inte. Avbryt med Ctrl+C.'
    $secure = Read-Host 'Adress' -AsSecureString
    $serverUrl = (New-Object Net.NetworkCredential('', $secure)).Password.Trim()
  }
}

Step 'Skapar mappar'
$admins = '*S-1-5-32-544:(OI)(CI)F'
$system = '*S-1-5-18:(OI)(CI)F'
foreach ($dir in @($InstallDir, $appDir, $dataDir, $backupDir, $logDir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
Set-Access $InstallDir @($admins, $system, '*S-1-5-19:(OI)(CI)RX')
# Bara administratörer och hämtningen kommer åt backuperna
Set-Access $backupDir @($admins, $system)
Set-Access $logDir @($admins, $system, '*S-1-5-19:(OI)(CI)M')
# initdb släpper administratörsrättigheterna, så den som installerar behöver egen åtkomst till databasmappen
Set-Access $dataDir @($admins, $system, '*S-1-5-20:(OI)(CI)F', "*$($identity.User.Value):(OI)(CI)F")

if ($upgrade) {
  if ((Get-Service $dbService).Status -ne 'Running') { Start-Service $dbService }
  if ($Roll -eq 'Server' -and (Test-Path (Join-Path $InstallDir 'kopia.ps1'))) {
    Step 'Sparar en backup före uppdateringen'
    Run 'powershell.exe' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $InstallDir 'kopia.ps1'))
  }
  Stop-AutoFlow
} else {
  Step 'Skapar databasen'
  $superPassword = New-Secret 24
  $setupToken = New-Secret 8
  $appPassword = New-Secret 24
  $pwFile = [IO.Path]::GetTempFileName()
  try {
    Write-Ascii $pwFile @($superPassword)
    Run (Join-Path $pgBin 'initdb.exe') @('-D', $dataDir, '-U', 'postgres', "--pwfile=$pwFile", '--auth=scram-sha-256',
      '--encoding=UTF8', '--locale=C', '--locale-provider=icu', '--icu-locale=sv-SE')
  } finally {
    Remove-Item $pwFile -Force
  }
  # Databasen nås bara från den här datorn. De andra datorerna går via programmet.
  Add-Content (Join-Path $dataDir 'postgresql.conf') -Encoding Ascii -Value @('', "listen_addresses = '127.0.0.1'", "port = $DbPort")
  Run (Join-Path $pgBin 'pg_ctl.exe') @('register', '-N', $dbService, '-D', $dataDir, '-S', 'auto', '-U', 'NT AUTHORITY\NetworkService')
  Start-Service $dbService

  $env:PGPASSWORD = $superPassword
  try {
    $psql = Join-Path $pgBin 'psql.exe'
    $common = @('-h', '127.0.0.1', '-p', "$DbPort", '-U', 'postgres', '-d', 'postgres', '-v', 'ON_ERROR_STOP=1', '-q', '-c')
    $ready = $false
    for ($i = 0; $i -lt 30 -and -not $ready; $i++) {
      & (Join-Path $pgBin 'pg_isready.exe') -q -h 127.0.0.1 -p $DbPort
      $ready = $LASTEXITCODE -eq 0
      if (-not $ready) { Start-Sleep -Seconds 1 }
    }
    if (-not $ready) { throw 'Databasen startade inte.' }
    Run $psql ($common + "CREATE ROLE autoflow LOGIN CREATEDB PASSWORD '$appPassword'")
    Run $psql ($common + 'CREATE DATABASE autoflow OWNER autoflow')
    if ($Roll -eq 'Server') {
      # Backup-datorn får bara läsa
      $copyPassword = New-Secret 24
      Run $psql ($common + "CREATE ROLE kopia LOGIN PASSWORD '$copyPassword'")
      Run $psql ($common + 'GRANT pg_read_all_data TO kopia')
      # Trafiken krypteras av Tailscale, därför sslmode=disable
      Write-Ascii (Join-Path $InstallDir 'adress-till-backup.txt') @("postgresql://kopia:$copyPassword@${tailnetName}:$DbPort/autoflow?sslmode=disable")
      Set-Access (Join-Path $InstallDir 'adress-till-backup.txt') @('*S-1-5-32-544:F', '*S-1-5-18:F')
    }
  } finally {
    Remove-Item Env:\PGPASSWORD
  }

  Write-Ascii $envFile @(
    'NODE_ENV=production',
    "DATABASE_URL=postgres://autoflow:$appPassword@127.0.0.1:$DbPort/autoflow",
    'DATABASE_SSL=off',
    "PORT=$Port",
    '# Nas aven via http i verkstadens eget nat, om internet ligger nere',
    'COOKIE_SECURE=false',
    'FORCE_HTTPS=false',
    "SETUP_TOKEN=$setupToken",
    '# true = gar bara att lasa. Andras av byt-lage.ps1',
    "STANDBY=$(($Roll -eq 'Backup').ToString().ToLowerInvariant())",
    'SMS_PROVIDER=log',
    'SMS_46ELKS_USERNAME=',
    'SMS_46ELKS_PASSWORD=',
    'VEHICLE_LOOKUP_URL=',
    'VEHICLE_LOOKUP_TOKEN='
  )
}

Step 'Installerar programmet'
# robocopy: felkod under 8 betyder att kopieringen lyckades
& robocopy.exe $source $appDir /MIR /XD node_modules .git dist backups /XF .env /NFL /NDL /NJH /NJS /NP
if ($LASTEXITCODE -ge 8) { throw "Kopieringen misslyckades (robocopy $LASTEXITCODE)." }
Push-Location $appDir
try {
  Run $npm @('ci', '--no-audit', '--no-fund')
  Run $npm @('run', 'build')
} finally {
  Pop-Location
}

# Startar om programmet om det avslutas, t.ex. om databasen inte hunnit starta. Loggen byts vid varje start av datorn.
$log = Join-Path $logDir 'autoflow.log'
Write-Ascii (Join-Path $InstallDir 'starta.cmd') @(
  '@echo off',
  "cd /d $appDir",
  "if exist $log move /y $log $logDir\autoflow-forra.log >nul",
  ':start',
  """$node"" --env-file=$envFile --import tsx server/src/index.ts >> $log 2>&1",
  'ping -n 6 127.0.0.1 >nul',
  'goto start'
)

foreach ($script in 'gemensamt', 'kopia', 'aterstall', 'byt-lage') {
  Copy-Item (Join-Path $PSScriptRoot "$script.ps1") $InstallDir -Force
}
# Filen kan innehålla lösenordet till serverns databas: skapa den tom och lås den innan innehållet skrivs
if (-not (Test-Path $settingsFile)) { New-Item -ItemType File $settingsFile | Out-Null }
Set-Access $settingsFile @('*S-1-5-32-544:F', '*S-1-5-18:F')
@{ Roll = $Roll; ServerUrl = $serverUrl; PgBin = $pgBin; CopyDir = $BackupCopyDir } | ConvertTo-Json | Set-Content $settingsFile -Encoding UTF8

Step 'Ställer in autostart och kopia varje timme'
$principal = New-ScheduledTaskPrincipal -UserId 'S-1-5-19' -LogonType ServiceAccount
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable
Register-ScheduledTask -TaskName $appTask -Force -Principal $principal -Settings $settings `
  -Trigger (New-ScheduledTaskTrigger -AtStartup) `
  -Action (New-ScheduledTaskAction -Execute 'cmd.exe' -Argument "/c $InstallDir\starta.cmd") | Out-Null
# Körs som SYSTEM för att kunna byta databas, starta om programmet och skriva till en extern disk
$hourly = New-ScheduledTaskTrigger -Once -At (Get-Date).AddHours(1) -RepetitionInterval (New-TimeSpan -Hours 1)
Register-ScheduledTask -TaskName $copyTask -Force -Settings $settings -Trigger $hourly `
  -Principal (New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount) `
  -Action (New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File $InstallDir\kopia.ps1") | Out-Null

Step 'Öppnar brandväggen för verkstadens nätverk'
Get-NetFirewallRule -Name 'AutoFlow' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
New-NetFirewallRule -Name 'AutoFlow' -DisplayName 'AutoFlow verkstad' -Direction Inbound -Action Allow `
  -Protocol TCP -LocalPort $Port -Profile Private, Domain -RemoteAddress LocalSubnet | Out-Null

if ($Roll -eq 'Server') {
  # En server får inte somna när den är ansluten till elnätet
  Run 'powercfg.exe' @('/change', 'standby-timeout-ac', '0')
  Run 'powercfg.exe' @('/change', 'hibernate-timeout-ac', '0')
}

Step 'Startar AutoFlow'
Start-ScheduledTask -TaskName $appTask
$healthy = $false
for ($i = 0; $i -lt 60 -and -not $healthy; $i++) {
  Start-Sleep -Seconds 1
  try {
    $healthy = (Invoke-RestMethod "http://127.0.0.1:$Port/health" -TimeoutSec 3).status -eq 'ok'
  } catch {
    $healthy = $false
  }
}
if (-not $healthy) { throw "AutoFlow svarar inte. Se loggen: $log" }

Step 'Sparar första kopian'
Run 'powershell.exe' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $InstallDir 'kopia.ps1'))

Step 'Öppnar för verkstadens enheter i Tailscale'
Write-Host 'Visas en länk: öppna den, godkänn HTTPS och vänta.'
Run $tailscale @('serve', '--bg', "$Port")
if ($Roll -eq 'Server') { Run $tailscale @('serve', '--bg', '--tcp', "$DbPort", "tcp://127.0.0.1:$DbPort") }

Write-Host "`nKlart! Datorn är AutoFlows $($Roll.ToLowerInvariant())." -ForegroundColor Green
Write-Host "Adress varifrån som helst, med Tailscale:   https://$tailnetName"
Write-Host "Adress i verkstadens nätverk:               http://$($env:COMPUTERNAME.ToLowerInvariant()):$Port"
$routes = @(Get-NetIPConfiguration | Where-Object { $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up' })
foreach ($route in $routes) {
  foreach ($address in $route.IPv4Address) { Write-Host "Om namnet inte fungerar i nätverket:        http://$($address.IPAddress):$Port" }
}
if ($Roll -eq 'Server') {
  if (-not $upgrade) { Write-Host "Installationskod för den första administratören: $setupToken (finns också i $envFile)" }
  Write-Host "Backup-datorn behöver adressen i $InstallDir\adress-till-backup.txt. Behandla den som ett lösenord."
} else {
  Write-Host 'Logga in med samma konto som på servern. Allt går att läsa men inte ändra, tills datorn tar över med byt-lage.ps1.'
}
Write-Host 'Stäng av "Key expiry" för datorn på login.tailscale.com, annars kopplas den ner efter en tid.'
foreach ($network in @(Get-NetConnectionProfile | Where-Object { $_.NetworkCategory -eq 'Public' })) {
  Write-Warning "Nätverket '$($network.Name)' är inställt som offentligt, så de andra datorerna släpps inte in. Är det verkstadens eget nätverk, ändra till Privat nätverk under Inställningar > Nätverk och Internet."
}
