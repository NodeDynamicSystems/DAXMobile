# Run in an elevated PowerShell:  .\install-windows.ps1 -Gateway https://your-gateway -Key sentry_...
param([Parameter(Mandatory)][string]$Gateway, [Parameter(Mandatory)][string]$Key)
$ErrorActionPreference = 'Stop'
$dir = Join-Path $env:ProgramData 'DAXSentry'
New-Item -ItemType Directory -Force -Path $dir | Out-Null
Copy-Item (Join-Path $PSScriptRoot 'dax-sentry.ps1') $dir -Force
@{ gateway = $Gateway; key = $Key } | ConvertTo-Json | Set-Content (Join-Path $dir 'config.json') -Encoding UTF8
# Only SYSTEM and Administrators can read the key.
icacls $dir /inheritance:r /grant:r 'SYSTEM:(OI)(CI)F' 'Administrators:(OI)(CI)F' | Out-Null

$action = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$dir\dax-sentry.ps1`""
$trigger = New-ScheduledTaskTrigger -AtStartup
$settings = New-ScheduledTaskSettingsSet -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName 'DAX Sentry' -Action $action -Trigger $trigger -Settings $settings `
    -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
Start-ScheduledTask -TaskName 'DAX Sentry'
Write-Host 'DAX Sentry is running (Task Scheduler > DAX Sentry).'
