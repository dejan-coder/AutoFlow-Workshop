# Säkerhetskopierar AutoFlow. Körs varje timme av den schemalagda aktiviteten "AutoFlow kopia".
#  - På servern: sparar en backup av databasen.
#  - På backup-datorn: hämtar serverns databas, sparar den och läser in den i den lokala kopian.
# Misslyckas något ligger den förra kopian kvar.
. (Join-Path $PSScriptRoot 'gemensamt.ps1')

$failed = $false
try {
  Reset-Temp
  $created = [DateTime]::UtcNow
  $follows = $settings.Roll -eq 'Backup' -and -not (Test-Path $takeoverFile)
  $name = "autoflow-$($created.ToString('yyyyMMdd-HHmmss')).dump"
  $file = Join-Path $backupDir $name
  New-Dump $(if ($follows) { $settings.ServerUrl } else { Get-LocalUrl }) $file
  Log "Backup sparad: $name"

  $dirs = @($backupDir)
  if ($settings.CopyDir) {
    # En urkopplad extern disk ska inte stoppa resten
    try {
      New-Item -ItemType Directory -Force $settings.CopyDir | Out-Null
      Copy-Item $file (Join-Path $settings.CopyDir $name)
      $dirs += $settings.CopyDir
    } catch {
      Log "FEL: kunde inte kopiera till $($settings.CopyDir): $_"
      $failed = $true
    }
  }

  if ($follows) {
    Import-Dump $file $created.ToString('yyyy-MM-ddTHH:mm:ssZ')
    Log 'Kopian är inläst.'
  }

  # Spara allt från de två senaste dygnen, sedan en backup per dag i 30 dagar
  foreach ($dir in $dirs) {
    $old = Get-ChildItem $dir -Filter 'autoflow-*.dump' -File |
      Where-Object { $_.Name -match '^autoflow-\d{8}-\d{6}\.dump$' } |
      Group-Object { $_.Name.Substring(9, 8) }
    foreach ($day in $old) {
      $date = [DateTime]::ParseExact($day.Name, 'yyyyMMdd', [Globalization.CultureInfo]::InvariantCulture)
      $age = ($created.Date - $date).TotalDays
      $files = @($day.Group | Sort-Object Name)
      if ($age -gt 30) { $files | Remove-Item }
      elseif ($age -gt 2 -and $files.Count -gt 1) { $files[0..($files.Count - 2)] | Remove-Item }
    }
  }
} catch {
  Log "FEL: $_"
  $failed = $true
} finally {
  Clear-Session
}
if ($failed) { exit 1 }
