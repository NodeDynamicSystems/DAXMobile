# DAX Sentry agent for Windows (laptops, desktops).
# Watches for USB devices being plugged in and wired network ports getting a cable, and
# reports them to your DAX gateway. Runs as a scheduled task under SYSTEM (see install-windows.ps1).
# Config: C:\ProgramData\DAXSentry\config.json  { "gateway": "https://...", "key": "sentry_..." }

$ErrorActionPreference = 'Stop'
$ConfigPath = Join-Path $env:ProgramData 'DAXSentry\config.json'
$Config = Get-Content $ConfigPath -Raw | ConvertFrom-Json
$Uri = $Config.gateway.TrimEnd('/') + '/api/sentry/report'
$Platform = 'Windows ' + [Environment]::OSVersion.Version.ToString()

function Get-Snapshot {
    $snap = @{}
    # Plugged-in USB devices (skip per-interface entries of composite devices and built-in root hubs).
    Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue |
        Where-Object { $_.InstanceId -like 'USB\VID_*' -and $_.InstanceId -notmatch '&MI_' } |
        ForEach-Object {
            $snap['usb:' + $_.InstanceId] = @{ kind = 'usb'; description = "$($_.FriendlyName)" }
        }
    # Physical wired adapters with a cable connected (Wi-Fi is skipped).
    Get-NetAdapter -Physical -ErrorAction SilentlyContinue |
        Where-Object { $_.Status -eq 'Up' -and $_.PhysicalMediaType -notmatch '802\.11' } |
        ForEach-Object {
            $snap['net:' + $_.MacAddress] = @{ kind = 'net'; description = "Cable on $($_.Name) ($($_.InterfaceDescription), $($_.LinkSpeed))" }
        }
    return $snap
}

function Send-Report($body) {
    try {
        $reply = Invoke-RestMethod -Uri $Uri -Method Post -ContentType 'application/json' -TimeoutSec 15 `
            -Headers @{ 'X-Sentry-Key' = $Config.key } -Body ($body | ConvertTo-Json -Depth 5 -Compress)
        foreach ($id in @($reply.block)) {
            # Not approved (yet), or denied: keep it switched off.
            if ($id -like 'usb:*' -and -not $script:Blocked.Contains($id)) {
                try { Disable-PnpDevice -InstanceId $id.Substring(4) -Confirm:$false -ErrorAction Stop; [void]$script:Blocked.Add($id) }
                catch { Write-Warning "couldn't block ${id}: $($_.Exception.Message)" }
            }
        }
        foreach ($id in @($reply.allow)) {
            # Approved: switch it back on if we turned it off.
            if ($script:Blocked.Contains($id)) {
                try { Enable-PnpDevice -InstanceId $id.Substring(4) -Confirm:$false -ErrorAction Stop; [void]$script:Blocked.Remove($id) }
                catch { Write-Warning "couldn't allow ${id}: $($_.Exception.Message)" }
            }
        }
        return $true
    } catch {
        Write-Warning "report failed: $($_.Exception.Message)"
        return $false
    }
}

function To-Inventory($snap) {
    @($snap.GetEnumerator() | ForEach-Object { @{ kind = $_.Value.kind; id = $_.Key; description = $_.Value.description } })
}

$script:Blocked = New-Object 'System.Collections.Generic.HashSet[string]'
$previous = Get-Snapshot
Send-Report @{ platform = $Platform; inventory = (To-Inventory $previous); events = @() } | Out-Null
$lastBeat = Get-Date
$pending = New-Object System.Collections.ArrayList

while ($true) {
    Start-Sleep -Seconds 3
    $current = Get-Snapshot
    foreach ($id in $current.Keys) {
        if (-not $previous.ContainsKey($id)) {
            $c = $current[$id]
            [void]$pending.Add(@{ kind = $c.kind; id = $id; description = $c.description; action = $(if ($c.kind -eq 'usb') { 'added' } else { 'link_up' }) })
        }
    }
    foreach ($id in $previous.Keys) {
        if (-not $current.ContainsKey($id)) {
            $p = $previous[$id]
            [void]$pending.Add(@{ kind = $p.kind; id = $id; description = $p.description; action = $(if ($p.kind -eq 'usb') { 'removed' } else { 'link_down' }) })
        }
    }
    $previous = $current
    $beat = $(if ($script:Blocked.Count -gt 0) { 5 } else { 60 })   # check in often while waiting for a decision
    if ($pending.Count -gt 0 -or ((Get-Date) - $lastBeat).TotalSeconds -ge $beat) {
        $body = @{ platform = $Platform; events = @($pending) }
        if ($pending.Count -eq 0) { $body.inventory = To-Inventory $current }
        if (Send-Report $body) { $pending.Clear(); $lastBeat = Get-Date }
    }
}
