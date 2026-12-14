<#
.SYNOPSIS
    Provisioning worker: preflight checks, then periodic rounds of
    attempts across the Availability Domains and the approved OCPU/memory
    tiers until the Always Free server exists. Normally launched by
    start.ps1; can be run directly.

.DESCRIPTION
    Safety properties:
      - One loop per machine/checkout (exclusive lock file, released by the
        OS if the process dies).
      - Real runs require a successful -DryRun for the exact same
        configuration (fingerprint of tfvars + *.tf files).
      - Never creates a second server: stops if an instance with the same
        display name already exists, or if Terraform state already has one.
      - Only VM.Standard.A1.Flex, only the Home Region, only within what is
        left of the tenancy-wide Always Free allotment (2 OCPU / 12 GB).
      - Every apply runs from a saved plan that is inspected first
        (lib/plan-guard.ps1); any unexpected resource, update, delete or
        size stops the loop.
      - Retries only transient conditions (out of capacity, API rate limit,
        short network outages). Stops on authentication, quota/limit,
        billing, configuration or unknown errors.
      - Never runs `terraform destroy` and never deletes anything.
      - Logs are sanitized (OCIDs, IPs, fingerprints and key material masked).

    Exit codes:
       0  Success (server exists) or dry run completed
       1  Max rounds reached, still out of capacity (nothing created besides
          free network resources)
       2  Invalid parameters
       3  An instance with the same name exists outside this tool's state
       5  Stopped by stop.ps1
      10  Required tool missing          11  Config file missing/invalid
      12  OCI config/profile missing     13  Dry-run gate not satisfied
      20  Read-only preflight failed     21  Region is not the Home Region
      22  Shape/image not available      23  No Always Free A1 allowance left
      24  VCN limit reached              30  terraform init failed
      31  Partial state needs review     32  Terraform state locked
      35  Plan guard refused the plan (possible cost risk)
      40  Auth  41 Quota/limit  42 Billing  43 Config  44 Network (persistent)
      49  Unknown error                  50  Another loop is already running
      60  Unexpected exception
#>

[CmdletBinding()]
param(
    [switch]$DryRun,
    [int]$IntervalMinutes = 30,
    [int]$MaxRounds = 48,
    [int]$DelayBetweenAttemptsSeconds = 10,
    [string]$TerraformPath = "terraform",
    [string]$OciPath = "oci",
    [int]$TestIntervalSeconds = -1
)

# Not "Stop": native tools write normal output to stderr. Every native call
# is checked explicitly through its exit code instead.
$ErrorActionPreference = "Continue"

. (Join-Path $PSScriptRoot "common.ps1")
. (Join-Path $PSScriptRoot "error-classification.ps1")
. (Join-Path $PSScriptRoot "plan-guard.ps1")
. (Join-Path $PSScriptRoot "oci.ps1")

$P = Get-OfspPaths
$logName = "provision"
if ($DryRun) { $logName = "dryrun" }
$null = Start-OfspLog -Paths $P -Name $logName
$TestMode = ($env:OFSP_TEST_MODE -eq "1")

$script:Status = [ordered]@{
    state = "starting"; dryRun = [bool]$DryRun; round = 0; maxRounds = $MaxRounds
    intervalMinutes = $IntervalMinutes; lastAttempt = $null; lastResult = $null
    nextRoundAt = $null; exitCode = $null; message = $null
    startedAt = (Get-Date).ToString("o"); updatedAt = $null
    logFile = (Split-Path -Leaf $script:OfspLogFile)
}

function Set-Status {
    param([string]$State, [string]$Message)
    if ($State) { $script:Status.state = $State }
    if ($Message) { $script:Status.message = (Protect-Text $Message) }
    $script:Status.updatedAt = (Get-Date).ToString("o")
    try { Write-JsonFile -Path $P.StatusFile -Object $script:Status } catch { }
}

function Exit-Loop {
    param([int]$Code, [string]$State, [string]$Message, [string]$Level = "ERROR")
    $script:Status.exitCode = $Code
    $script:Status.nextRoundAt = $null
    Set-Status -State $State -Message $Message
    Write-Log "$Message (exit $Code)" $Level
    exit $Code
}

function Invoke-Terraform {
    param([string[]]$Arguments)
    $all = @("-chdir=$($P.TerraformDir)") + $Arguments
    return (Invoke-Native -FilePath $TerraformPath -Arguments $all)
}

function Write-ToolOutput {
    param([string]$Text, [int]$Last = 25, [string]$Level = "ERROR")
    $lines = (Protect-Text $Text) -split "`n" | Where-Object { $_.Trim() -ne "" } | Select-Object -Last $Last
    foreach ($l in $lines) { Write-Log "  | $l" $Level }
}

function Test-StopRequested {
    return (Test-Path $P.StopFile)
}

function Wait-WithStopCheck {
    param([int]$Seconds)
    $deadline = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $deadline) {
        if (Test-StopRequested) { return $false }
        $remaining = [int][Math]::Ceiling(($deadline - (Get-Date)).TotalSeconds)
        Start-Sleep -Seconds ([Math]::Max(1, [Math]::Min(5, $remaining)))
    }
    return $true
}

function Get-TerraformStateResources {
    $r = Invoke-Terraform -Arguments @("state", "list")
    if ($r.ExitCode -ne 0) {
        if ($r.All -match "(?i)no state file") { return @() }
        $class = Get-ProvisionErrorClassification -Text $r.All
        Write-ToolOutput $r.All
        Exit-Loop -Code (Get-ProvisionExitCode $class) -State "failed" -Message "terraform state list failed ($class)."
    }
    return @($r.StdOut -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}

function Save-Success {
    param([string]$Reason)
    $out = Invoke-Terraform -Arguments @("output", "-json")
    $o = $null
    if ($out.ExitCode -eq 0) { $o = ConvertFrom-JsonSafe $out.StdOut }
    $record = [ordered]@{ provisionedAt = (Get-Date).ToString("o"); reason = $Reason }
    if ($o -and $o.instance_display_name) {
        $record.displayName = $o.instance_display_name.value
        $record.availabilityDomain = $o.availability_domain.value
        $record.ocpus = $o.instance_ocpus.value
        $record.memoryGbs = $o.instance_memory_in_gbs.value
        $record.lifecycleState = $o.lifecycle_state.value
        $record.publicIp = $o.public_ip.value
        # Pin the values the instance was really created with, so any later
        # manual `terraform plan` matches it instead of proposing a replacement.
        Write-JsonFile -Path $P.ProvisionedVars -Object ([ordered]@{
            availability_domain    = $o.availability_domain.value
            instance_ocpus         = $o.instance_ocpus.value
            instance_memory_in_gbs = $o.instance_memory_in_gbs.value
        })
    }
    Write-JsonFile -Path $P.ProvisionedFile -Object $record
    Write-Log "=== SERVER PROVISIONED ($Reason) ===" "OK"
    if ($record.Contains("ocpus")) {
        Write-Log ("  AD={0} OCPU={1} RAM={2} GB state={3}" -f (Get-ShortAdName $record.availabilityDomain), $record.ocpus, $record.memoryGbs, $record.lifecycleState) "OK"
    }
    # The public IP is shown on the console only (never written to logs).
    if ($record.Contains("publicIp") -and $record.publicIp) {
        $priv = $script:Cfg.ssh_public_key_path -replace '\.pub$', ''
        Write-Host ""
        Write-Host "  Public IP: $($record.publicIp)" -ForegroundColor Green
        Write-Host "  Connect:   ssh -i `"$priv`" ubuntu@$($record.publicIp)" -ForegroundColor Green
        Write-Host ""
    } else {
        Write-Log "Run .\status.ps1 -Cloud to see the public IP." "WARN"
    }
}

function Resolve-ExistingServer {
    <#
    .SYNOPSIS
        "none"    -> no server anywhere, safe to attempt.
        "ours"    -> Terraform state has it and OCI shows it alive.
        "foreign" -> OCI has a live instance with this name that this
                     checkout's state does not know about (duplicate risk).
        "stale"   -> state has an instance but OCI does not show it alive.
    #>
    $inState = (Get-TerraformStateResources) -contains "oci_core_instance.server"
    $q = Find-OciInstanceByName -CompartmentOcid $script:CompartmentOcid -Region $script:Cfg.region -DisplayName $script:Cfg.instance_display_name
    if (-not $q.Ok) {
        Write-Log "Duplicate check failed: $($q.Error)" "ERROR"
        if ($q.Class -eq "Auth") { Exit-Loop -Code 40 -State "failed" -Message "Authentication failed during duplicate check." }
        Exit-Loop -Code 20 -State "failed" -Message "Could not confirm whether the server already exists. Not attempting (fail closed)."
    }
    $alive = @($q.Data)
    if ($inState -and $alive.Count -gt 0) { return "ours" }
    if ($alive.Count -gt 0) { return "foreign" }
    if ($inState) { return "stale" }
    return "none"
}

function Assert-NoExistingServer {
    $existing = Resolve-ExistingServer
    switch ($existing) {
        "ours" {
            Save-Success -Reason "server already exists in this configuration's state"
            Exit-Loop -Code 0 -State "succeeded" -Message "Server already provisioned. Nothing to do." -Level "OK"
        }
        "foreign" {
            Exit-Loop -Code 3 -State "blocked" -Message "An instance named '$($script:Cfg.instance_display_name)' already exists but is not in this tool's Terraform state. Refusing to create a duplicate. Use another instance_display_name only if you really want a second server and still have free allowance."
        }
        "stale" {
            Exit-Loop -Code 31 -State "needs-review" -Message "Terraform state lists an instance that OCI does not show as alive (terminated or failed launch). Review with '.\status.ps1 -Cloud' and 'terraform -chdir=terraform plan' before continuing. See TROUBLESHOOTING in README."
        }
    }
}

function Get-EligibleCombinations {
    <#
    .SYNOPSIS
        Tiers (preserved order 2/12, 2/6, 1/6, 1/4) filtered by what is left
        of the Always Free allotment and by the per-AD service limit, each
        tier tried across every eligible AD before moving to the next tier.
    #>
    $u = Get-OciA1Usage -TenancyOcid $script:Cfg.tenancy_ocid -Region $script:Cfg.region -AvailabilityDomains $script:Ads
    if (-not $u.Ok) {
        Write-Log "Could not read Always Free A1 usage/limits: $($u.Error)" "ERROR"
        if ($u.Class -eq "Auth") { Exit-Loop -Code 40 -State "failed" -Message "Authentication failed while reading service limits." }
        Exit-Loop -Code 20 -State "failed" -Message "Cannot verify the free allowance, so no attempt is made (fail closed)."
    }
    $remO = $script:FreeA1MaxOcpus - $u.Data.UsedOcpus
    $remM = $script:FreeA1MaxMemoryGbs - $u.Data.UsedMemoryGbs
    $script:RemainingOcpus = $remO
    $script:RemainingMemory = $remM
    Write-Log ("Always Free A1 in use by the tenancy: {0} OCPU / {1} GB. Remaining free: {2} OCPU / {3} GB." -f $u.Data.UsedOcpus, $u.Data.UsedMemoryGbs, $remO, $remM)

    $combos = @()
    foreach ($tier in $script:ShapeTiers) {
        if ($tier.OCPU -gt $remO -or $tier.MEM -gt $remM) { continue }
        foreach ($ad in $script:Ads) {
            $aO = $u.Data.AvailableOcpus[$ad]; $aM = $u.Data.AvailableMemoryGbs[$ad]
            if ($null -ne $aO -and $aO -lt $tier.OCPU) { continue }
            if ($null -ne $aM -and $aM -lt $tier.MEM) { continue }
            $combos += @{ AD = $ad; OCPU = $tier.OCPU; MEM = $tier.MEM }
        }
    }
    return ,$combos
}

function Invoke-PlanForCombination {
    <#
    .SYNOPSIS
        terraform plan -out for one combination, then plan-guard. Returns
        @{ Ok; Class; Text }. Exits the loop on a guard violation.
    #>
    param([hashtable]$Combo)
    if (Test-Path $P.PlanFile) { Remove-Item $P.PlanFile -Force -ErrorAction SilentlyContinue }
    $varArgs = @(
        "-var=availability_domain=$($Combo.AD)",
        "-var=instance_ocpus=$($Combo.OCPU)",
        "-var=instance_memory_in_gbs=$($Combo.MEM)"
    )
    $plan = Invoke-Terraform -Arguments (@("plan", "-input=false", "-no-color", "-lock-timeout=30s", "-out=$($P.PlanFile)") + $varArgs)
    if ($plan.ExitCode -ne 0) {
        return @{ Ok = $false; Class = (Get-ProvisionErrorClassification -Text $plan.All); Text = $plan.All }
    }
    $show = Invoke-Terraform -Arguments @("show", "-json", "-no-color", $P.PlanFile)
    $planObj = $null
    if ($show.ExitCode -eq 0) { $planObj = ConvertFrom-JsonSafe $show.StdOut }
    if (-not $planObj) {
        Exit-Loop -Code 35 -State "failed" -Message "Could not read the saved plan for inspection. Refusing to apply an uninspected plan."
    }
    $violations = @(Test-PlanIsFree -Plan $planObj -MaxOcpus $script:RemainingOcpus -MaxMemoryGbs $script:RemainingMemory -MaxBootVolumeGbs $script:FreeStorageGbs)
    if ($violations.Count -gt 0) {
        foreach ($v in $violations) { Write-Log "PLAN GUARD: $v" "ERROR" }
        Exit-Loop -Code 35 -State "failed" -Message "Plan guard refused the plan (possible cost or safety risk). Nothing was applied."
    }
    return @{ Ok = $true; Class = $null; Text = $plan.All }
}

# ---- Main -------------------------------------------------------------------

$lockStream = $null
try {
    if (-not $TestMode -and $IntervalMinutes -lt 30) {
        Write-Log "IntervalMinutes=$IntervalMinutes is below the minimum of 30. Refusing to start." "ERROR"
        exit 2
    }
    if ($MaxRounds -lt 1 -or $MaxRounds -gt 500) {
        Write-Log "MaxRounds must be between 1 and 500." "ERROR"
        exit 2
    }
    $waitSeconds = $IntervalMinutes * 60
    if ($TestMode -and $TestIntervalSeconds -ge 0) { $waitSeconds = $TestIntervalSeconds }

    # ---- Single-instance guard (exclusive lock file) ----------------------
    Initialize-OfspStateDir -Paths $P
    try {
        $lockStream = [System.IO.File]::Open($P.LockFile, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
    } catch {
        Write-Log "Another provisioning loop is already running (lock held: state/loop.lock). Refusing to start a parallel one." "ERROR"
        exit 50
    }
    Write-JsonFile -Path $P.PidFile -Object ([ordered]@{ pid = $PID; startedAt = (Get-Date).ToString("o"); mode = $(if ($DryRun) { "dryrun" } else { "real" }) })
    if (Test-Path $P.StopFile) { Remove-Item $P.StopFile -Force -ErrorAction SilentlyContinue }

    $modeLabel = "REAL"
    if ($DryRun) { $modeLabel = "DRY RUN (terraform plan only, nothing is created)" }
    Write-Log "=== oracle-free-server-provisioner -- $modeLabel ===" "STEP"
    Set-Status -State "preflight" -Message "Running read-only checks."

    # ---- Configuration ----------------------------------------------------
    foreach ($tool in @($TerraformPath, $OciPath)) {
        if (-not (Test-CommandAvailable $tool) -and -not (Test-Path $tool)) {
            Exit-Loop -Code 10 -State "failed" -Message "Required tool '$tool' not found. Run .\setup.ps1 first."
        }
    }
    $script:Cfg = Read-JsonFile $P.TfvarsFile
    if (-not $script:Cfg) {
        Exit-Loop -Code 11 -State "failed" -Message "terraform/terraform.tfvars.json not found or invalid. Run .\setup.ps1 first."
    }
    foreach ($k in @("region", "tenancy_ocid", "image_ocid", "ssh_public_key_path", "admin_ssh_cidr", "instance_display_name")) {
        if ([string]::IsNullOrEmpty($script:Cfg.$k)) {
            Exit-Loop -Code 11 -State "failed" -Message "terraform.tfvars.json is missing '$k'. Run .\setup.ps1 again."
        }
    }
    $profileName = "DEFAULT"
    if ($script:Cfg.oci_config_profile) { $profileName = $script:Cfg.oci_config_profile }
    $ociCfg = Read-OciConfigProfile -Path (Get-OciConfigPath) -ProfileName $profileName
    if (-not $ociCfg) {
        Exit-Loop -Code 12 -State "failed" -Message "OCI config profile '$profileName' not found. Run .\setup.ps1 (authentication step)."
    }
    Set-OciContext -OciPath $OciPath -ProfileName $profileName
    $script:CompartmentOcid = $script:Cfg.tenancy_ocid
    if ($script:Cfg.compartment_ocid) { $script:CompartmentOcid = $script:Cfg.compartment_ocid }
    Write-Log ("Region: {0} | Compartment: {1} | Name: {2}" -f $script:Cfg.region, (Format-MaskedOcid $script:CompartmentOcid), $script:Cfg.instance_display_name)

    if (-not $DryRun -and (Test-Path $P.ProvisionedFile)) {
        Exit-Loop -Code 0 -State "succeeded" -Message "state/provisioned.json exists: the server was already provisioned. Nothing to do." -Level "OK"
    }

    $fingerprint = Get-ConfigFingerprint -Paths $P
    if (-not $DryRun) {
        $gate = Read-JsonFile $P.DryRunFile
        if (-not $gate -or $gate.fingerprint -ne $fingerprint) {
            Exit-Loop -Code 13 -State "blocked" -Message "No successful dry run for the current configuration. Run '.\start.ps1 -DryRun' first (required before the first real run and after any configuration change)."
        }
    }

    # ---- Read-only preflight ----------------------------------------------
    $h = Get-OciHomeRegion -TenancyOcid $script:Cfg.tenancy_ocid
    if (-not $h.Ok) {
        Write-Log "Could not read the Home Region: $($h.Error)" "ERROR"
        if ($h.Class -eq "Auth") { Exit-Loop -Code 40 -State "failed" -Message "OCI authentication failed. Run '.\setup.ps1' to fix authentication." }
        Exit-Loop -Code 20 -State "failed" -Message "Read-only preflight failed (Home Region)."
    }
    if ($h.Data.HomeRegion -ne $script:Cfg.region) {
        Exit-Loop -Code 21 -State "failed" -Message "Configured region '$($script:Cfg.region)' is not the tenancy Home Region '$($h.Data.HomeRegion)'. Always Free compute only exists in the Home Region."
    }
    Write-Log "Home Region confirmed: $($h.Data.HomeRegion)" "OK"

    $a = Get-OciAvailabilityDomains -TenancyOcid $script:Cfg.tenancy_ocid -Region $script:Cfg.region
    if (-not $a.Ok) { Exit-Loop -Code 20 -State "failed" -Message "Could not list Availability Domains: $($a.Error)" }
    $script:Ads = @($a.Data)
    Write-Log ("Availability Domains: {0}" -f (($script:Ads | ForEach-Object { Get-ShortAdName $_ }) -join ", ")) "OK"

    $s = Test-OciShapeAvailable -CompartmentOcid $script:CompartmentOcid -Region $script:Cfg.region
    if (-not $s.Ok) { Exit-Loop -Code 22 -State "failed" -Message "Shape check failed: $($s.Error)" }

    Set-Status -Message "terraform init"
    $init = Invoke-Terraform -Arguments @("init", "-input=false", "-no-color")
    if ($init.ExitCode -ne 0) {
        Write-ToolOutput $init.All
        Exit-Loop -Code 30 -State "failed" -Message "terraform init failed."
    }

    Assert-NoExistingServer

    $stateResources = Get-TerraformStateResources
    if (-not ($stateResources -contains "oci_core_vcn.main")) {
        $v = Get-OciVcnAvailability -TenancyOcid $script:Cfg.tenancy_ocid -Region $script:Cfg.region
        if ($v.Ok -and $null -ne $v.Data -and $v.Data -lt 1) {
            Exit-Loop -Code 24 -State "failed" -Message "No VCN quota left in this tenancy (Free Tier allows 2 VCNs). Remove an unused VCN in the Console or reuse it manually."
        } elseif (-not $v.Ok) {
            Write-Log "Could not read the VCN limit (continuing; Terraform will report it if exceeded): $($v.Error)" "WARN"
        }
    } elseif ($stateResources.Count -gt 0) {
        Write-Log "Network resources from a previous partial run were found in state; they will be reused (no duplicates)." "WARN"
    }

    $combos = Get-EligibleCombinations
    if ($combos.Count -eq 0) {
        Exit-Loop -Code 23 -State "blocked" -Message "No Always Free A1 allowance left for even the smallest tier (1 OCPU / 4 GB). Nothing will be attempted, so nothing can be charged."
    }
    Write-Log ("{0} eligible combination(s): {1}" -f $combos.Count, (($combos | ForEach-Object { "{0}:{1}/{2}" -f (Get-ShortAdName $_.AD), $_.OCPU, $_.MEM }) -join " "))

    # ---- Dry run ----------------------------------------------------------
    if ($DryRun) {
        $planned = @{}
        foreach ($c in $combos) {
            if ($planned.ContainsKey($c.AD)) { continue }
            $planned[$c.AD] = $true
            $label = "{0} / {1} OCPU / {2} GB" -f (Get-ShortAdName $c.AD), $c.OCPU, $c.MEM
            Set-Status -State "dry-run" -Message "Planning $label"
            $r = Invoke-PlanForCombination -Combo $c
            if (-not $r.Ok) {
                Write-ToolOutput $r.Text
                Exit-Loop -Code (Get-ProvisionExitCode $r.Class) -State "failed" -Message "Dry run plan failed for $label ($($r.Class))."
            }
            Write-Log "Plan OK and within the Always Free envelope: $label" "OK"
        }
        Remove-Item $P.PlanFile -Force -ErrorAction SilentlyContinue
        Write-JsonFile -Path $P.DryRunFile -Object ([ordered]@{ fingerprint = $fingerprint; at = (Get-Date).ToString("o"); combinations = $combos.Count })
        Exit-Loop -Code 0 -State "dry-run-ok" -Message "Dry run complete. No resource was created. You can now run '.\start.ps1'." -Level "OK"
    }

    # ---- Real rounds ------------------------------------------------------
    $networkStreak = 0
    for ($round = 1; $round -le $MaxRounds; $round++) {
        $script:Status.round = $round
        $script:Status.nextRoundAt = $null
        Write-Log "--- Round $round / $MaxRounds ---" "STEP"
        if (Test-StopRequested) { Exit-Loop -Code 5 -State "stopped" -Message "Stop requested. Exiting safely; nothing was deleted." -Level "WARN" }

        if ($round -gt 1) {
            Assert-NoExistingServer
            $combos = Get-EligibleCombinations
            if ($combos.Count -eq 0) {
                Exit-Loop -Code 23 -State "blocked" -Message "The Always Free A1 allowance is no longer available. Stopping."
            }
        }

        $roundOutcome = "Capacity"
        foreach ($c in $combos) {
            if (Test-StopRequested) { Exit-Loop -Code 5 -State "stopped" -Message "Stop requested. Exiting safely between attempts; nothing was deleted." -Level "WARN" }
            $label = "{0} / {1} OCPU / {2} GB" -f (Get-ShortAdName $c.AD), $c.OCPU, $c.MEM
            $script:Status.lastAttempt = $label
            Set-Status -State "attempting" -Message "Round $round, attempt $label"
            Write-Log "--- Attempt: $label ---"

            $planResult = Invoke-PlanForCombination -Combo $c
            $resultText = $null; $class = $null
            if ($planResult.Ok) {
                $apply = Invoke-Terraform -Arguments @("apply", "-input=false", "-no-color", "-lock-timeout=30s", $P.PlanFile)
                Remove-Item $P.PlanFile -Force -ErrorAction SilentlyContinue
                if ($apply.ExitCode -eq 0) {
                    $script:Status.lastResult = "success"
                    Save-Success -Reason "created in round $round ($label)"
                    Exit-Loop -Code 0 -State "succeeded" -Message "Server provisioned: $label." -Level "OK"
                }
                $resultText = $apply.All
            } else {
                $resultText = $planResult.Text
            }
            $class = Get-ProvisionErrorClassification -Text $resultText
            $script:Status.lastResult = $class

            if ($class -ne "Capacity") {
                # An apply can fail after the instance was accepted (timeout,
                # dropped connection). Never retry blindly in that case.
                $existing = Resolve-ExistingServer
                if ($existing -eq "ours") {
                    Save-Success -Reason "apply reported '$class' but the server exists"
                    Exit-Loop -Code 0 -State "succeeded" -Message "Server exists despite a '$class' error on apply. Check it with .\status.ps1 -Cloud." -Level "WARN"
                }
                if ($existing -ne "none") {
                    Exit-Loop -Code 31 -State "needs-review" -Message "Partial result after a '$class' error ($existing). Review before continuing."
                }
            }

            if ($class -eq "Capacity") {
                Write-Log "$label -- out of capacity. Trying the next combination." "WARN"
                if (-not (Wait-WithStopCheck -Seconds $DelayBetweenAttemptsSeconds)) {
                    Exit-Loop -Code 5 -State "stopped" -Message "Stop requested. Exiting safely; nothing was deleted." -Level "WARN"
                }
                continue
            }
            if (Test-ProvisionErrorTransient $class) {
                Write-Log "$label -- $class (temporary). Ending this round early; will retry next round." "WARN"
                Write-ToolOutput $resultText -Last 5 -Level "WARN"
                $roundOutcome = $class
                break
            }
            Write-ToolOutput $resultText
            $reason = switch ($class) {
                "Auth"      { "Authentication error. Fix OCI authentication (.\setup.ps1) -- not retrying." }
                "Quota"     { "Quota/service limit error. Review limits in the OCI Console -- not retrying." }
                "Billing"   { "Possible billing/paid-resource risk detected. Stopped immediately." }
                "Config"    { "Configuration error. Fix the configuration and run the dry run again." }
                "StateLock" { "Terraform state is locked (an interrupted run?). Make sure no other run is active before unlocking." }
                default     { "Unrecognized error. Stopping rather than continuing blindly." }
            }
            Exit-Loop -Code (Get-ProvisionExitCode $class) -State "failed" -Message "$label -- $reason"
        }

        if ($roundOutcome -eq "Network") { $networkStreak++ } else { $networkStreak = 0 }
        if ($networkStreak -ge 3) {
            Exit-Loop -Code 44 -State "failed" -Message "Network errors in 3 consecutive rounds. Check your internet connection."
        }

        if ($round -eq $MaxRounds) {
            Exit-Loop -Code 1 -State "max-rounds" -Message "Max rounds ($MaxRounds) reached, still out of capacity. No server was created. Run .\start.ps1 again later." -Level "WARN"
        }
        $next = (Get-Date).AddSeconds($waitSeconds)
        $script:Status.nextRoundAt = $next.ToString("o")
        Set-Status -State "waiting" -Message ("Round {0} result: {1}. Next round at {2:yyyy-MM-dd HH:mm}." -f $round, $roundOutcome, $next)
        Write-Log ("Next round at {0:yyyy-MM-dd HH:mm:ss}." -f $next)
        if (-not (Wait-WithStopCheck -Seconds $waitSeconds)) {
            Exit-Loop -Code 5 -State "stopped" -Message "Stop requested while waiting. Exiting safely; nothing was deleted." -Level "WARN"
        }
    }
} catch {
    $script:Status.exitCode = 60
    Set-Status -State "failed" -Message ("Unexpected exception: {0}" -f $_.Exception.Message)
    Write-Log ("Unexpected exception: {0} at {1}" -f $_.Exception.Message, ($_.InvocationInfo.PositionMessage -replace "[\r\n]+", " ")) "ERROR"
    exit 60
} finally {
    Remove-Item $P.PlanFile -Force -ErrorAction SilentlyContinue
    if ($lockStream) {
        Remove-Item $P.PidFile -Force -ErrorAction SilentlyContinue
        $lockStream.Close()
    }
}
