<#
.SYNOPSIS
  Återställer AutoFlow från en backup. Allt som finns i databasen ersätts.
.DESCRIPTION
  Det som fanns före sparas först i backup-mappen som "fore-aterstallning-...".
    powershell -ExecutionPolicy Bypass -File C:\AutoFlow\aterstall.ps1 -Fil C:\AutoFlow\backup\autoflow-20270115-120000.dump
#>
#Requires -RunAsAdministrator
[CmdletBinding()]
param([Parameter(Mandatory = $true)][string]$Fil)

. (Join-Path $PSScriptRoot 'gemensamt.ps1')

if (-not (Test-Path $Fil -PathType Leaf)) { throw "Filen finns inte: $Fil" }
if ($settings.Roll -eq 'Backup' -and -not (Test-Path $takeoverFile)) {
  throw 'Den här datorn är backup och hämtar sin kopia från servern. Kör återställningen på servern.'
}
if ((Read-Host 'Allt i AutoFlow på den här datorn ersätts med backupen. Skriv JA för att fortsätta') -cne 'JA') { throw 'Avbrutet. Inget är ändrat.' }

try {
  Reset-Temp
  $before = Join-Path $backupDir "fore-aterstallning-$([DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss')).dump"
  New-Dump (Get-LocalUrl) $before
  Log "Det som fanns före är sparat: $before"
  Import-Dump (Resolve-Path $Fil).Path ''
  Log "Återställt från $Fil"
} finally {
  Clear-Session
}
