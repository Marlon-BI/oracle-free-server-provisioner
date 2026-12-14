<#
.SYNOPSIS
    Shows the progress of the provisioning attempts. Read-only.

.DESCRIPTION
    Without parameters it reads only local files (status, last log lines).
    -Cloud also queries OCI (read-only) for the server state, its public IP
    and the Always Free A1 usage of the tenancy.

.EXAMPLE
    .\status.ps1
.EXAMPLE
    .\status.ps1 -Cloud
#>

[CmdletBinding()]
param(
    [switch]$Cloud,
    [int]$Tail = 15,
    [string]$OciPath = "oci"
)

$ErrorActionPreference = "Continue"
. (Join-Path $PSScriptRoot "lib/common.ps1")
. (Join-Path $PSScriptRoot "lib/error-classification.ps1")
. (Join-Path $PSScriptRoot "lib/oci.ps1")
$P = Get-OfspPaths

Write-Host "=== oracle-free-server-provisioner status ===" -ForegroundColor Cyan

$info = Get-LoopProcessInfo -Paths $P
if ($info.Running) {
    Write-Host ("Loop:        RUNNING (PID {0}, mode {1}, since {2})" -f $info.Pid, $info.Mode, $info.StartedAt) -ForegroundColor Green
} else {
    Write-Host "Loop:        not running"
}

$cfgExists = Test-Path $P.TfvarsFile
Write-Host ("Setup:       {0}" -f $(if ($cfgExists) { "configured (terraform/terraform.tfvars.json)" } else { "NOT configured -- run .\setup.ps1" }))

$gate = Read-JsonFile $P.DryRunFile
if ($gate -and $cfgExists -and $gate.fingerprint -eq (Get-ConfigFingerprint -Paths $P)) {
    Write-Host "Dry run:     OK for the current configuration ($($gate.at))"
} elseif ($gate) {
    Write-Host "Dry run:     outdated (configuration changed) -- run .\start.ps1 -DryRun" -ForegroundColor Yellow
} else {
    Write-Host "Dry run:     not done yet -- run .\start.ps1 -DryRun" -ForegroundColor Yellow
}

$prov = Read-JsonFile $P.ProvisionedFile
if ($prov) {
    Write-Host ("Server:      PROVISIONED at {0} ({1} OCPU / {2} GB, {3})" -f $prov.provisionedAt, $prov.ocpus, $prov.memoryGbs, (Get-ShortAdName $prov.availabilityDomain)) -ForegroundColor Green
}

$st = Read-JsonFile $P.StatusFile
if ($st) {
    Write-Host ("Last phase:  {0}  (updated {1})" -f $st.state, $st.updatedAt)
    if ($st.round) { Write-Host ("Round:       {0} / {1}" -f $st.round, $st.maxRounds) }
    if ($st.lastAttempt) { Write-Host ("Attempt:     {0} -> {1}" -f $st.lastAttempt, $st.lastResult) }
    if ($st.nextRoundAt) { Write-Host ("Next round:  {0}" -f $st.nextRoundAt) }
    if ($null -ne $st.exitCode) { Write-Host ("Exit code:   {0}" -f $st.exitCode) }
    if ($st.message) { Write-Host ("Message:     {0}" -f $st.message) }
}

$lastLog = Get-ChildItem -Path $P.LogDir -Filter "*.log" -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike "console-*" } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($lastLog) {
    Write-Host ""
    Write-Host "--- last $Tail lines of state/logs/$($lastLog.Name) ---" -ForegroundColor Cyan
    Get-Content $lastLog.FullName -Tail $Tail | ForEach-Object { Write-Host $_ }
}

if ($Cloud) {
    Write-Host ""
    Write-Host "--- OCI (read-only) ---" -ForegroundColor Cyan
    $cfg = Read-JsonFile $P.TfvarsFile
    if (-not $cfg) { Write-Host "No configuration; run .\setup.ps1." -ForegroundColor Yellow; exit 0 }
    $profileName = "DEFAULT"
    if ($cfg.oci_config_profile) { $profileName = $cfg.oci_config_profile }
    Set-OciContext -OciPath $OciPath -ProfileName $profileName
    $comp = $cfg.tenancy_ocid
    if ($cfg.compartment_ocid) { $comp = $cfg.compartment_ocid }

    $q = Find-OciInstanceByName -CompartmentOcid $comp -Region $cfg.region -DisplayName $cfg.instance_display_name
    if (-not $q.Ok) {
        Write-Host "Query failed ($($q.Class)): $($q.Error)" -ForegroundColor Red
    } elseif (@($q.Data).Count -eq 0) {
        Write-Host "No live instance named '$($cfg.instance_display_name)' yet."
    } else {
        foreach ($i in @($q.Data)) {
            Write-Host ("Instance:    {0}  state={1}  {2}  {3} OCPU / {4} GB" -f $i.'display-name', $i.'lifecycle-state', (Get-ShortAdName $i.'availability-domain'), $i.'shape-config'.ocpus, $i.'shape-config'.'memory-in-gbs') -ForegroundColor Green
            $ip = Get-OciInstancePublicIp -CompartmentOcid $comp -Region $cfg.region -InstanceId $i.id
            if ($ip.Ok -and $ip.Data) {
                $priv = $cfg.ssh_public_key_path -replace '\.pub$', ''
                Write-Host "Public IP:   $($ip.Data)"
                Write-Host "SSH:         ssh -i `"$priv`" ubuntu@$($ip.Data)"
            }
        }
    }
    $ads = Get-OciAvailabilityDomains -TenancyOcid $cfg.tenancy_ocid -Region $cfg.region
    if ($ads.Ok) {
        $u = Get-OciA1Usage -TenancyOcid $cfg.tenancy_ocid -Region $cfg.region -AvailabilityDomains $ads.Data
        if ($u.Ok) {
            Write-Host ("A1 usage:    {0} / {1} OCPU, {2} / {3} GB (Always Free allotment)" -f $u.Data.UsedOcpus, $script:FreeA1MaxOcpus, $u.Data.UsedMemoryGbs, $script:FreeA1MaxMemoryGbs)
        }
    }
}
exit 0
