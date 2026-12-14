<#
.SYNOPSIS
    READ-ONLY OCI CLI queries used by setup.ps1 and the provisioning loop.
    Nothing here creates, modifies or deletes any cloud resource.
    Requires common.ps1 and error-classification.ps1 to be dot-sourced.
#>

$script:OciExe = "oci"
$script:OciProfile = "DEFAULT"

function Set-OciContext {
    param([string]$OciPath = "oci", [string]$ProfileName = "DEFAULT")
    $script:OciExe = $OciPath
    $script:OciProfile = $ProfileName
}

function Invoke-OciQuery {
    <#
    .SYNOPSIS
        Runs one read-only `oci` command. Returns
        @{ Ok; Data; Class; Error } where Error is already sanitized.
    #>
    param([Parameter(Mandatory)][string[]]$Arguments)
    $argList = @($Arguments) + @("--profile", $script:OciProfile)
    $r = Invoke-Native -FilePath $script:OciExe -Arguments $argList
    if ($r.ExitCode -ne 0) {
        $class = Get-ProvisionErrorClassification -Text $r.All
        $detail = (Protect-Text $r.All).Trim()
        if ($detail.Length -gt 800) { $detail = $detail.Substring(0, 800) + "..." }
        return @{ Ok = $false; Data = $null; Class = $class; Error = $detail }
    }
    $parsed = ConvertFrom-JsonSafe $r.StdOut
    $data = $null
    if ($parsed) { $data = $parsed.data }
    return @{ Ok = $true; Data = $data; Class = $null; Error = $null }
}

function Get-OciHomeRegion {
    param([Parameter(Mandatory)][string]$TenancyOcid)
    $q = Invoke-OciQuery -Arguments @("iam", "region-subscription", "list", "--tenancy-id", $TenancyOcid)
    if (-not $q.Ok) { return $q }
    $homeSub = @($q.Data) | Where-Object { $_.'is-home-region' -eq $true } | Select-Object -First 1
    $subscribed = @($q.Data | ForEach-Object { $_.'region-name' })
    if (-not $homeSub) {
        return @{ Ok = $false; Data = $null; Class = $null; Error = "Home Region not found in region subscriptions." }
    }
    return @{ Ok = $true; Data = @{ HomeRegion = $homeSub.'region-name'; Subscribed = $subscribed }; Class = $null; Error = $null }
}

function Get-OciAvailabilityDomains {
    param([Parameter(Mandatory)][string]$TenancyOcid, [Parameter(Mandatory)][string]$Region)
    $q = Invoke-OciQuery -Arguments @("iam", "availability-domain", "list", "--compartment-id", $TenancyOcid, "--region", $Region)
    if (-not $q.Ok) { return $q }
    $names = @($q.Data | ForEach-Object { $_.name } | Where-Object { $_ })
    return @{ Ok = ($names.Count -gt 0); Data = $names; Class = $null; Error = $(if ($names.Count -gt 0) { $null } else { "No Availability Domains returned." }) }
}

function Test-OciShapeAvailable {
    param([Parameter(Mandatory)][string]$CompartmentOcid, [Parameter(Mandatory)][string]$Region)
    $q = Invoke-OciQuery -Arguments @("compute", "shape", "list", "--compartment-id", $CompartmentOcid, "--region", $Region, "--all")
    if (-not $q.Ok) { return $q }
    $has = [bool](@($q.Data) | Where-Object { $_.shape -eq $script:AllowedShape })
    return @{ Ok = $has; Data = $has; Class = $null; Error = $(if ($has) { $null } else { "$($script:AllowedShape) is not offered to this compartment/region." }) }
}

function Get-OciUbuntuArmImage {
    <#
    .SYNOPSIS
        Newest Oracle-published Canonical Ubuntu 24.04 aarch64 image
        (not the Minimal variant) compatible with VM.Standard.A1.Flex in
        the given region.
    #>
    param([Parameter(Mandatory)][string]$CompartmentOcid, [Parameter(Mandatory)][string]$Region, [string]$Version = "24.04")
    $q = Invoke-OciQuery -Arguments @("compute", "image", "list", "--compartment-id", $CompartmentOcid, "--region", $Region,
        "--operating-system", "Canonical Ubuntu", "--operating-system-version", $Version,
        "--shape", $script:AllowedShape, "--sort-by", "TIMECREATED", "--sort-order", "DESC", "--all")
    if (-not $q.Ok) { return $q }
    $img = @($q.Data) | Where-Object { $_.'display-name' -match '(?i)aarch64' -and $_.'display-name' -notmatch '(?i)minimal' } | Select-Object -First 1
    if (-not $img) {
        return @{ Ok = $false; Data = $null; Class = $null; Error = "No Ubuntu $Version aarch64 image found for $($script:AllowedShape) in $Region." }
    }
    return @{ Ok = $true; Data = @{ Id = $img.id; Name = $img.'display-name' }; Class = $null; Error = $null }
}

function Get-OciA1Usage {
    <#
    .SYNOPSIS
        Tenancy-wide A1 usage from the Limits service (covers every
        compartment) plus the per-AD amount the service limit still allows.
        Returns @{ UsedOcpus; UsedMemoryGbs; AvailableOcpus{AD}; AvailableMemoryGbs{AD} }.
    #>
    param([Parameter(Mandatory)][string]$TenancyOcid, [Parameter(Mandatory)][string]$Region, [Parameter(Mandatory)][string[]]$AvailabilityDomains)
    $usedOcpus = 0.0; $usedMem = 0.0
    $availOcpus = @{}; $availMem = @{}
    foreach ($ad in $AvailabilityDomains) {
        foreach ($limit in @("standard-a1-core-count", "standard-a1-memory-count")) {
            $q = Invoke-OciQuery -Arguments @("limits", "resource-availability", "get", "--compartment-id", $TenancyOcid,
                "--service-name", "compute", "--limit-name", $limit, "--availability-domain", $ad, "--region", $Region)
            if (-not $q.Ok) { return $q }
            $used = 0.0; $avail = 0.0
            if ($q.Data) {
                if ($null -ne $q.Data.used) { $used = [double]$q.Data.used }
                if ($null -ne $q.Data.available) { $avail = [double]$q.Data.available }
            }
            if ($limit -eq "standard-a1-core-count") { $usedOcpus += $used; $availOcpus[$ad] = $avail }
            else { $usedMem += $used; $availMem[$ad] = $avail }
        }
    }
    return @{ Ok = $true; Data = @{ UsedOcpus = $usedOcpus; UsedMemoryGbs = $usedMem; AvailableOcpus = $availOcpus; AvailableMemoryGbs = $availMem }; Class = $null; Error = $null }
}

function Get-OciVcnAvailability {
    param([Parameter(Mandatory)][string]$TenancyOcid, [Parameter(Mandatory)][string]$Region)
    $q = Invoke-OciQuery -Arguments @("limits", "resource-availability", "get", "--compartment-id", $TenancyOcid,
        "--service-name", "vcn", "--limit-name", "vcn-count", "--region", $Region)
    if (-not $q.Ok) { return $q }
    $avail = $null
    if ($q.Data -and $null -ne $q.Data.available) { $avail = [double]$q.Data.available }
    return @{ Ok = $true; Data = $avail; Class = $null; Error = $null }
}

function Find-OciInstanceByName {
    <#
    .SYNOPSIS
        Non-terminated instances with the given display name. Returns
        @{ Ok; Data = array of instance summaries }.
    #>
    param([Parameter(Mandatory)][string]$CompartmentOcid, [Parameter(Mandatory)][string]$Region, [Parameter(Mandatory)][string]$DisplayName)
    $q = Invoke-OciQuery -Arguments @("compute", "instance", "list", "--compartment-id", $CompartmentOcid, "--region", $Region, "--display-name", $DisplayName, "--all")
    if (-not $q.Ok) { return $q }
    $alive = @(@($q.Data) | Where-Object { $_ -and $_.'lifecycle-state' -ne "TERMINATED" -and $_.'lifecycle-state' -ne "TERMINATING" })
    return @{ Ok = $true; Data = $alive; Class = $null; Error = $null }
}

function Get-OciInstancePublicIp {
    param([Parameter(Mandatory)][string]$CompartmentOcid, [Parameter(Mandatory)][string]$Region, [Parameter(Mandatory)][string]$InstanceId)
    $q = Invoke-OciQuery -Arguments @("compute", "instance", "list-vnics", "--compartment-id", $CompartmentOcid, "--region", $Region, "--instance-id", $InstanceId)
    if (-not $q.Ok) { return $q }
    $ip = @($q.Data | ForEach-Object { $_.'public-ip' } | Where-Object { $_ }) | Select-Object -First 1
    return @{ Ok = $true; Data = $ip; Class = $null; Error = $null }
}
