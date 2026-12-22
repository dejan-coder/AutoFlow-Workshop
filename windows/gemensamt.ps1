# Funktioner som delas av skripten i den här mappen. Körs inte för sig.
Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

$envFile = Join-Path $PSScriptRoot 'autoflow.env'
$backupDir = Join-Path $PSScriptRoot 'backup'
$tempDir = Join-Path $PSScriptRoot 'temp'
$logFile = Join-Path (Join-Path $PSScriptRoot 'logg') 'kopia.log'
# Finns när backup-datorn har tagit över som server. Så länge den finns hämtas inget från den vanliga servern.
$takeoverFile = Join-Path $PSScriptRoot 'overtagen.txt'
$settings = Get-Content (Join-Path $PSScriptRoot 'installning.json') -Raw -Encoding UTF8 | ConvertFrom-Json

$pgDump = Join-Path $settings.PgBin 'pg_dump'
$pgRestore = Join-Path $settings.PgBin 'pg_restore'
$psql = Join-Path $settings.PgBin 'psql'
$psqlOptions = @('-X', '-q', '-v', 'ON_ERROR_STOP=1')
$env:PGCONNECT_TIMEOUT = '20'
# Döljer meddelanden om att tillfälliga databaser inte finns
$env:PGOPTIONS = '-c client_min_messages=warning'

function Log([string]$text) {
  $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $text"
  Add-Content $logFile -Value $line -Encoding UTF8
  Write-Host $line
}

function Run([string]$exe, [string[]]$arguments) {
  & $exe @arguments
  if ($LASTEXITCODE -ne 0) { throw "$(Split-Path -Leaf $exe) misslyckades (felkod $LASTEXITCODE)." }
}

# Sätter anslutningen som miljövariabler, så att lösenordet inte syns i processlistan. Returnerar databasens namn.
function Set-Connection([string]$address) {
  $uri = [Uri]$address
  $login = $uri.UserInfo.Split([char[]]':', 2)
  $env:PGHOST = $uri.Host
  $env:PGPORT = $(if ($uri.Port -gt 0) { $uri.Port } else { 5432 })
  $env:PGUSER = [Uri]::UnescapeDataString($login[0])
  $env:PGPASSWORD = [Uri]::UnescapeDataString($login[1])
  # Kräv kryptering om adressen inte säger något annat, utom mot databasen på den här datorn
  $env:PGSSLMODE = $(if ($uri.Query -match '[?&]sslmode=([a-z-]+)') { $Matches[1] } elseif ($uri.IsLoopback) { 'prefer' } else { 'require' })
  return [Uri]::UnescapeDataString($uri.AbsolutePath.Trim('/'))
}

function Get-LocalUrl {
  $line = Get-Content $envFile | Where-Object { $_ -like 'DATABASE_URL=*' } | Select-Object -First 1
  if (-not $line) { throw 'DATABASE_URL saknas i autoflow.env.' }
  return $line.Substring('DATABASE_URL='.Length)
}

function Set-Standby([bool]$on) {
  $value = "STANDBY=$($on.ToString().ToLowerInvariant())"
  $lines = @(Get-Content $envFile | Where-Object { $_ -notlike 'STANDBY=*' }) + $value
  [IO.File]::WriteAllLines($envFile, [string[]]$lines, [Text.Encoding]::ASCII)
}

function Start-AutoFlow { Start-ScheduledTask -TaskName 'AutoFlow' }

# Stoppar bara AutoFlows egen process, aldrig andra Node-program på datorn
function Stop-AutoFlow {
  Stop-ScheduledTask -TaskName 'AutoFlow'
  $needle = $envFile.ToLowerInvariant()
  Get-CimInstance Win32_Process -Filter "Name = 'node.exe'" |
    Where-Object { $_.CommandLine -and $_.CommandLine.ToLowerInvariant().Contains($needle) } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
}

function Reset-Temp {
  if (Test-Path $tempDir) { Remove-Item $tempDir -Recurse -Force }
  New-Item -ItemType Directory $tempDir | Out-Null
}

function Clear-Session {
  Remove-Item Env:\PGPASSWORD -ErrorAction SilentlyContinue
  if (Test-Path $tempDir) { Remove-Item $tempDir -Recurse -Force }
}

function New-Dump([string]$address, [string]$file) {
  $database = Set-Connection $address
  # Skriv till en tillfällig fil först, så att en avbruten backup aldrig ser färdig ut
  try {
    Run $pgDump @('--format=custom', '--schema=public', '--no-owner', '--no-privileges', '--no-comments', "--file=$file.tmp", '-d', $database)
    Move-Item "$file.tmp" $file -Force
  } finally {
    if (Test-Path "$file.tmp") { Remove-Item "$file.tmp" }
  }
}

# Läser in en backup i en ny databas och byter först när allt gått bra. $copiedAt visas i reservläge.
function Import-Dump([string]$file, [string]$copiedAt) {
  Set-Connection (Get-LocalUrl) | Out-Null
  $query = $psqlOptions + @('-o', (Join-Path $tempDir 'svar.txt'))
  Run $psql ($query + @('-d', 'postgres', '-c', 'DROP DATABASE IF EXISTS autoflow_ny WITH (FORCE)', '-c', 'CREATE DATABASE autoflow_ny'))
  Run $pgRestore @('--schema=public', '--no-owner', '--no-privileges', '--exit-on-error', '-d', 'autoflow_ny', $file)
  # Division med noll stoppar bytet om backupen är tom
  Run $psql ($query + @('-d', 'autoflow_ny', '-c', 'SELECT 1 / count(*) FROM schema_migrations'))
  Run $psql ($query + @('-d', 'postgres', '-c', "COMMENT ON DATABASE autoflow_ny IS '$copiedAt'"))

  Stop-AutoFlow
  try {
    Run $psql ($query + @('-d', 'postgres', '-c', 'DROP DATABASE IF EXISTS autoflow_forra WITH (FORCE)',
      '-c', "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = 'autoflow' AND usename = current_user"))
    # Båda namnbytena i samma transaktion, så att det alltid finns en databas som heter autoflow
    Run $psql ($query + @('-1', '-d', 'postgres', '-c', 'ALTER DATABASE autoflow RENAME TO autoflow_forra', '-c', 'ALTER DATABASE autoflow_ny RENAME TO autoflow'))
  } finally {
    Start-AutoFlow
  }
  Run $psql ($query + @('-d', 'postgres', '-c', 'DROP DATABASE autoflow_forra WITH (FORCE)'))
}
