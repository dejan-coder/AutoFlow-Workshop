# Tar backup av AutoFlows databas. Körs varje dygn av den schemalagda aktiviteten "AutoFlow backup".
# Kopior äldre än 30 dagar tas bort, men aldrig om dagens backup misslyckades.
Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

$settings = Get-Content (Join-Path $PSScriptRoot 'backup.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$backupDir = Join-Path $PSScriptRoot 'backup'
$logFile = Join-Path (Join-Path $PSScriptRoot 'logg') 'backup.log'

function Log([string]$text) {
  $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $text"
  Add-Content $logFile -Value $line -Encoding UTF8
  Write-Output $line
}

try {
  $match = Get-Content (Join-Path $PSScriptRoot 'autoflow.env') |
    Select-String '^DATABASE_URL=postgres://([^:]+):([^@]+)@([^:]+):(\d+)/(.+)$' | Select-Object -First 1
  if (-not $match) { throw 'DATABASE_URL saknas i autoflow.env.' }
  $url = $match.Matches[0].Groups

  $name = "autoflow-$(Get-Date -Format 'yyyyMMdd-HHmmss').dump"
  $file = Join-Path $backupDir $name
  # Lösenordet skickas som miljövariabel så att det inte syns i processlistan
  $env:PGPASSWORD = $url[2].Value
  & $settings.PgDump --format=custom --no-owner --no-acl "--file=$file.tmp" -h $url[3].Value -p $url[4].Value -U $url[1].Value $url[5].Value
  if ($LASTEXITCODE -ne 0) { throw "pg_dump misslyckades (felkod $LASTEXITCODE)." }
  Move-Item "$file.tmp" $file
  Log "Backup sparad: $file"

  $dirs = @($backupDir)
  if ($settings.CopyDir) {
    New-Item -ItemType Directory -Force $settings.CopyDir | Out-Null
    Copy-Item $file (Join-Path $settings.CopyDir $name)
    Log "Kopia sparad i $($settings.CopyDir)"
    $dirs += $settings.CopyDir
  }
  Get-ChildItem $dirs -Filter 'autoflow-*.dump' -File |
    Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-30) } | Remove-Item
} catch {
  Log "FEL: $_"
  exit 1
} finally {
  Remove-Item Env:\PGPASSWORD -ErrorAction SilentlyContinue
}
