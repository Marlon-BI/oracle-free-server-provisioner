<#
.SYNOPSIS
    Safely stops the provisioning attempts. Never deletes any resource.

.DESCRIPTION
    Creates the state/STOP flag. The loop checks it between attempts and
    every few seconds while waiting, then exits cleanly. If an apply is in
    progress, it finishes first (usually a few minutes at most).

    -Force additionally terminates the loop process if it has not stopped
    within the wait time. Avoid it during an apply: an interrupted apply
    can leave the Terraform state locked or partially updated.

.EXAMPLE
    .\stop.ps1
.EXAMPLE
    .\stop.ps1 -WaitSeconds 300 -Force
#>

[CmdletBinding()]
param(
    [int]$WaitSeconds = 60,
    [switch]$Force
)

$ErrorActionPreference = "Continue"
. (Join-Path $PSScriptRoot "lib/common.ps1")
$P = Get-OfspPaths

$info = Get-LoopProcessInfo -Paths $P
if (-not $info.Running) {
    if (Test-Path $P.StopFile) { Remove-Item $P.StopFile -Force -ErrorAction SilentlyContinue }
    Write-Host "No provisioning loop is running. Nothing to stop." -ForegroundColor Green
    exit 0
}

Initialize-OfspStateDir -Paths $P
Set-Content -Path $P.StopFile -Value ("stop requested {0}" -f (Get-Date).ToString("o"))
Write-Host "Stop requested (PID $($info.Pid)). Waiting up to $WaitSeconds s for a safe exit..." -ForegroundColor Cyan

$deadline = (Get-Date).AddSeconds($WaitSeconds)
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 3
    if (-not (Get-LoopProcessInfo -Paths $P).Running) {
        Remove-Item $P.StopFile -Force -ErrorAction SilentlyContinue
        Write-Host "Stopped safely. No resource was deleted." -ForegroundColor Green
        exit 0
    }
}

$status = Read-JsonFile $P.StatusFile
if (-not $Force) {
    Write-Host "The loop has not exited yet (current phase: $($status.state)). It will stop after the current step." -ForegroundColor Yellow
    Write-Host "Check again with .\status.ps1. Use -Force only if it is stuck (see README)."
    exit 1
}

if ($status.state -eq "attempting") {
    Write-Host "WARNING: an attempt (terraform plan/apply) may be in progress. Forcing now can leave the Terraform state locked." -ForegroundColor Yellow
}
$proc = Get-Process -Id $info.Pid -ErrorAction SilentlyContinue
if ($proc -and $proc.ProcessName -match '^(powershell|pwsh)$') {
    Stop-Process -Id $info.Pid -Force
    # Terraform may keep running as a child; leave it to finish on its own.
    Write-Host "Loop process terminated. No cloud resource was deleted." -ForegroundColor Yellow
    Write-Host "Run .\status.ps1 -Cloud and 'terraform -chdir=terraform plan' before starting again."
} else {
    Write-Host "PID $($info.Pid) is not a PowerShell process; not terminating anything." -ForegroundColor Red
    exit 1
}
Remove-Item $P.StopFile -Force -ErrorAction SilentlyContinue
exit 0
