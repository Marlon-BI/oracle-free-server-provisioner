<#
.SYNOPSIS
    Starts the provisioning attempts (or the mandatory dry run).

.DESCRIPTION
    1. Run '.\start.ps1 -DryRun' once: read-only checks + `terraform plan`
       for each Availability Domain. Nothing is created.
    2. Run '.\start.ps1' to start the real attempts. By default they run in
       a separate, minimized window so you can close this terminal; use
       -Foreground to keep them in the current window.

    Every 30 minutes (default) a new round tries each Availability Domain
    with 2 OCPU/12 GB, then 2/6, 1/6 and 1/4, for up to 48 rounds (~24 h).
    It stops as soon as the server exists or a non-temporary error occurs.

.EXAMPLE
    .\start.ps1 -DryRun
.EXAMPLE
    .\start.ps1
.EXAMPLE
    .\start.ps1 -Yes -IntervalMinutes 30 -MaxRounds 48
#>

[CmdletBinding()]
param(
    [switch]$DryRun,
    [switch]$Foreground,
    [switch]$Yes,
    [int]$IntervalMinutes = 30,
    [int]$MaxRounds = 48,
    [string]$TerraformPath = "terraform",
    [string]$OciPath = "oci"
)

$ErrorActionPreference = "Continue"
. (Join-Path $PSScriptRoot "lib/common.ps1")
$P = Get-OfspPaths
Initialize-OfspStateDir -Paths $P
$worker = Join-Path $P.Lib "provision-loop.ps1"

$running = Get-LoopProcessInfo -Paths $P
if ($running.Running) {
    Write-Host "A provisioning loop is already running (PID $($running.Pid), started $($running.StartedAt))." -ForegroundColor Yellow
    Write-Host "Use .\status.ps1 to follow it or .\stop.ps1 to stop it."
    exit 50
}

if (-not (Test-Path $P.TfvarsFile)) {
    Write-Host "Configuration not found. Run .\setup.ps1 first." -ForegroundColor Red
    exit 11
}

$workerArgs = @{
    IntervalMinutes = $IntervalMinutes
    MaxRounds       = $MaxRounds
    TerraformPath   = $TerraformPath
    OciPath         = $OciPath
}

if ($DryRun) {
    & $worker -DryRun @workerArgs
    exit $LASTEXITCODE
}

if (Test-Path $P.ProvisionedFile) {
    Write-Host "The server was already provisioned (state/provisioned.json). Nothing to do." -ForegroundColor Green
    Write-Host "Use .\status.ps1 -Cloud to see it."
    exit 0
}

$gate = Read-JsonFile $P.DryRunFile
if (-not $gate -or $gate.fingerprint -ne (Get-ConfigFingerprint -Paths $P)) {
    Write-Host "A successful dry run is required for the current configuration." -ForegroundColor Yellow
    Write-Host "Run:  .\start.ps1 -DryRun"
    exit 13
}

Write-Host ""
Write-Host "Real provisioning will try to create ONE Always Free server (VM.Standard.A1.Flex, ARM64)" -ForegroundColor Cyan
Write-Host "plus a free VCN/subnet/gateway, retrying every $IntervalMinutes minutes for up to $MaxRounds rounds."
Write-Host "It never creates paid resources on purpose and stops on any non-temporary error."
if (-not (Read-YesNo -Question "Start the real provisioning attempts now?" -AssumeYes:$Yes)) {
    Write-Host "Not started. Re-run with -Yes to confirm without a prompt." -ForegroundColor Yellow
    exit 0
}

if ($Foreground) {
    & $worker @workerArgs
    exit $LASTEXITCODE
}

# Background: a separate process that survives closing this terminal.
$hostExe = (Get-Process -Id $PID).Path
$argLine = '-NoProfile -ExecutionPolicy Bypass -File "{0}" -IntervalMinutes {1} -MaxRounds {2} -TerraformPath "{3}" -OciPath "{4}"' -f $worker, $IntervalMinutes, $MaxRounds, $TerraformPath, $OciPath
$consoleLog = Join-Path $P.LogDir ("console-{0}.log" -f (Get-Date -Format "yyyyMMdd-HHmmss"))
$isWin = ($PSVersionTable.PSVersion.Major -lt 6) -or $IsWindows
if ($isWin) {
    Start-Process -FilePath $hostExe -ArgumentList $argLine -WindowStyle Minimized | Out-Null
} else {
    $nohup = Get-Command nohup -ErrorAction SilentlyContinue
    if ($nohup) {
        Start-Process -FilePath $nohup.Source -ArgumentList ("`"$hostExe`" " + $argLine) -RedirectStandardOutput $consoleLog -RedirectStandardError "$consoleLog.err" | Out-Null
    } else {
        Start-Process -FilePath $hostExe -ArgumentList $argLine -RedirectStandardOutput $consoleLog -RedirectStandardError "$consoleLog.err" | Out-Null
    }
}

Start-Sleep -Seconds 5
$info = Get-LoopProcessInfo -Paths $P
if ($info.Running) {
    Write-Host "Provisioning loop started in the background (PID $($info.Pid))." -ForegroundColor Green
} else {
    Write-Host "The loop process ended quickly or is still starting. Check .\status.ps1." -ForegroundColor Yellow
}
Write-Host "Follow it with:  .\status.ps1      Stop it with:  .\stop.ps1"
Write-Host "Keep this computer on and awake; attempts pause while it sleeps."
exit 0
