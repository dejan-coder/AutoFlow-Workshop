<#
.SYNOPSIS
  Låter backup-datorn ta över när servern slutat fungera, och lämnar tillbaka när servern är igång igen.
.DESCRIPTION
  Körs på backup-datorn:
    byt-lage.ps1 -Lage Server    Ta över. Det går att arbeta som vanligt på den här datorn.
    byt-lage.ps1 -Lage Lamna     Sluta ta emot ändringar och spara allt i en fil som läses in på servern med aterstall.ps1.
    byt-lage.ps1 -Lage Backup    Börja hämta kopior från servern igen. Först när filen är inläst på servern.
#>
#Requires -RunAsAdministrator
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][ValidateSet('Server', 'Lamna', 'Backup')][string]$Lage,
  # Hoppa över kontrollerna som skyddar mot att arbete försvinner
  [switch]$Tvinga
)

. (Join-Path $PSScriptRoot 'gemensamt.ps1')

if ($settings.Roll -ne 'Backup') { throw 'Skriptet körs på backup-datorn, inte på servern.' }
$state = $(if (Test-Path $takeoverFile) { (Get-Content $takeoverFile -TotalCount 1) } else { '' })

if ($Lage -eq 'Server') {
  if (-not $Tvinga) {
    # Två servrar samtidigt ger dubbla fakturanummer och ändringar som inte går att slå ihop
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $running = $false
    try {
      $running = (Invoke-RestMethod "https://$(([Uri]$settings.ServerUrl).Host)/health" -TimeoutSec 10).status -eq 'ok'
    } catch {
      $running = $false
    }
    if ($running) { throw 'Servern svarar fortfarande. Stäng av den först, annars arbetar ni i två olika databaser.' }
    Write-Host 'Servern svarar inte. Se till att den är avstängd, så att den inte startar igen medan ni arbetar här.'
  }
  [IO.File]::WriteAllText($takeoverFile, 'server')
  Set-Standby $false
  Stop-AutoFlow
  Start-AutoFlow
  Log 'Den här datorn har tagit över som server.'
} elseif ($Lage -eq 'Lamna') {
  if (-not $state) { throw 'Den här datorn har inte tagit över, så det finns inget att lämna tillbaka.' }
  # Skrivskydda först, så att inget hinner ändras efter att filen sparats
  Set-Standby $true
  Stop-AutoFlow
  $file = Join-Path $backupDir "till-servern-$([DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss')).dump"
  try {
    Reset-Temp
    New-Dump (Get-LocalUrl) $file
  } finally {
    Clear-Session
    Start-AutoFlow
  }
  [IO.File]::WriteAllText($takeoverFile, 'lamnad')
  Log "Sparat för servern: $file"
  Write-Host 'Kopiera filen till servern och läs in den där med aterstall.ps1. Kör sedan byt-lage.ps1 -Lage Backup här.'
} else {
  if ($state -eq 'server' -and -not $Tvinga) { throw 'Kör först -Lage Lamna, annars försvinner det som gjorts på den här datorn.' }
  if ($state -and -not $Tvinga -and (Read-Host 'Är filen inläst på servern med aterstall.ps1? Skriv JA') -cne 'JA') { throw 'Avbrutet. Inget är ändrat.' }
  if (Test-Path $takeoverFile) { Remove-Item $takeoverFile }
  Set-Standby $true
  & (Join-Path $PSScriptRoot 'kopia.ps1')
}
