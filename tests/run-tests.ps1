<#
.SYNOPSIS
    Local, offline test suite. Never contacts Oracle Cloud: the provisioning
    scenarios use fake `oci` and `terraform` commands from tests/mocks/.

.DESCRIPTION
    1. Error classification (including the real "401 inside an OPC request
       ID" false-positive regression)
    2. Plan guard (cost-safety inspection of saved plans)
    3. Log sanitization
    4. End-to-end loop scenarios with mocks: capacity, success after
       retries, auth/quota/billing/unknown/state-lock errors, rate limit,
       network, duplicate server, no free allowance, wrong region, costly
       plan, dry-run gate, parallel-run lock, stop request, apply timeout
       with the server actually created.

    Exit code 0 when every case passes.

.EXAMPLE
    .\tests\run-tests.ps1
#>

[CmdletBinding()]
param([switch]$SkipScenarios)

$ErrorActionPreference = "Continue"
$Root = Split-Path -Parent $PSScriptRoot
. (Join-Path $Root "lib/common.ps1")
. (Join-Path $Root "lib/error-classification.ps1")
. (Join-Path $Root "lib/plan-guard.ps1")

$script:failures = 0
$script:passes = 0
$script:seq = 0

function Assert-Equal {
    param([string]$Name, $Expected, $Actual)
    if ("$Expected" -eq "$Actual") {
        Write-Host "PASS  $Name" -ForegroundColor Green; $script:passes++
    } else {
        Write-Host "FAIL  $Name -- expected '$Expected', got '$Actual'" -ForegroundColor Red; $script:failures++
    }
}

function Assert-True {
    param([string]$Name, [bool]$Condition, [string]$Detail = "")
    if ($Condition) { Write-Host "PASS  $Name" -ForegroundColor Green; $script:passes++ }
    else { Write-Host "FAIL  $Name $Detail" -ForegroundColor Red; $script:failures++ }
}

# ---- 1. Classification -------------------------------------------------------
Write-Host "=== 1. Error classification ===" -ForegroundColor Cyan
$cases = @(
    @("plain capacity", "Capacity", "500-InternalError: Out of host capacity."),
    @("capacity, request ID contains 401 (real regression)", "Capacity", "500-InternalError, Out of host capacity.`nOPC request ID: 80ddcb214761f1feef24e74ea78a728a/0F0BF3EEA4B00650CE11D06A49414424/B8469C929B4B38006DC2F4440166D177"),
    @("capacity, request ID contains 403", "Capacity", "500-InternalError, Out of host capacity.`nOPC request ID: AAAA4403BBBB1111/CCCC2222DDDD3333"),
    @("capacity, request ID contains 429", "Capacity", "500-InternalError, Out of host capacity.`nOPC request ID: AAAA4429BBBB1111/CCCC2222DDDD3333"),
    @("401-NotAuthenticated", "Auth", "401-NotAuthenticated"),
    @("HTTP 401 Unauthorized", "Auth", "HTTP 401 Unauthorized"),
    @("NotAuthorizedOrNotFound", "Auth", "404-NotAuthorizedOrNotFound, Authorization failed or requested resource not found"),
    @("missing OCI config", "Auth", "ERROR: Could not find config file at C:\Users\x\.oci\config"),
    @("429 TooManyRequests is transient rate limit", "RateLimit", "429 TooManyRequests"),
    @("LimitExceeded", "Quota", "400-LimitExceeded, The following service limits were exceeded: standard-a1-core-count"),
    @("QuotaExceeded", "Quota", "400-QuotaExceeded, quota exceeded for compartment"),
    @("Pay As You Go upgrade", "Billing", "Upgrade your account to Pay As You Go to use this shape"),
    @("PaymentRequired", "Billing", "402-PaymentRequired"),
    @("network i/o timeout", "Network", "dial tcp: lookup iaas.us-ashburn-1.oraclecloud.com: i/o timeout"),
    @("state lock", "StateLock", "Error: Error acquiring the state lock"),
    @("InvalidParameter", "Config", "400-InvalidParameter, Invalid shape config"),
    @("unknown", "Unknown", "500-InternalError: Something completely unexpected happened and nobody knows why."),
    @("empty text", "Unknown", "")
)
foreach ($c in $cases) { Assert-Equal "classify: $($c[0])" $c[1] (Get-ProvisionErrorClassification -Text $c[2]) }
Assert-True "Capacity/RateLimit/Network are transient" ((Test-ProvisionErrorTransient "Capacity") -and (Test-ProvisionErrorTransient "RateLimit") -and (Test-ProvisionErrorTransient "Network"))
Assert-True "Auth/Quota/Billing/Unknown are not transient" (-not ((Test-ProvisionErrorTransient "Auth") -or (Test-ProvisionErrorTransient "Quota") -or (Test-ProvisionErrorTransient "Billing") -or (Test-ProvisionErrorTransient "Unknown")))

# ---- 2. Plan guard -----------------------------------------------------------
Write-Host "`n=== 2. Plan guard ===" -ForegroundColor Cyan
function New-TestPlan {
    param([string]$Shape = "VM.Standard.A1.Flex", $Ocpus = 2, $Mem = 12, [string]$Action = "create", [string]$ExtraType = "", $Boot = $null, [string]$SshSource = "203.0.113.10/32", $Preemptible = @())
    $rcs = @(
        @{ address = "oci_core_vcn.main"; mode = "managed"; type = "oci_core_vcn"; change = @{ actions = @("create"); after = @{} } },
        @{ address = "oci_core_security_list.public"; mode = "managed"; type = "oci_core_security_list"; change = @{ actions = @("create"); after = @{ ingress_security_rules = @(@{ source = $SshSource }) } } },
        @{ address = "oci_core_instance.server"; mode = "managed"; type = "oci_core_instance"; change = @{ actions = @($Action); after = @{ shape = $Shape; shape_config = @(@{ ocpus = $Ocpus; memory_in_gbs = $Mem }); source_details = @(@{ boot_volume_size_in_gbs = $Boot }); preemptible_instance_config = $Preemptible } } }
    )
    if ($ExtraType) { $rcs += @{ address = "$ExtraType.x"; mode = "managed"; type = $ExtraType; change = @{ actions = @("create"); after = @{} } } }
    return (@{ resource_changes = $rcs } | ConvertTo-Json -Depth 10 | ConvertFrom-Json)
}
function Get-ViolationCount { param($Plan, $MaxO = 2, $MaxM = 12) return @(Test-PlanIsFree -Plan $Plan -MaxOcpus $MaxO -MaxMemoryGbs $MaxM).Count }
Assert-Equal "guard: valid 2/12 plan passes" 0 (Get-ViolationCount (New-TestPlan))
Assert-Equal "guard: 1/4 plan passes" 0 (Get-ViolationCount (New-TestPlan -Ocpus 1 -Mem 4))
Assert-True  "guard: 4 OCPU refused" ((Get-ViolationCount (New-TestPlan -Ocpus 4 -Mem 24)) -gt 0)
Assert-True  "guard: 2/12 refused when only 1/6 remains" ((Get-ViolationCount (New-TestPlan) -MaxO 1 -MaxM 6) -gt 0)
Assert-True  "guard: paid shape refused" ((Get-ViolationCount (New-TestPlan -Shape "VM.Standard.E5.Flex")) -gt 0)
Assert-True  "guard: replace/delete refused" ((Get-ViolationCount (New-TestPlan -Action "delete")) -gt 0)
Assert-True  "guard: unexpected resource type refused" ((Get-ViolationCount (New-TestPlan -ExtraType "oci_core_volume")) -gt 0)
Assert-True  "guard: boot volume 300 GB refused" ((Get-ViolationCount (New-TestPlan -Boot 300)) -gt 0)
Assert-True  "guard: SSH open to 0.0.0.0/0 refused" ((Get-ViolationCount (New-TestPlan -SshSource "0.0.0.0/0")) -gt 0)
Assert-True  "guard: preemptible refused" ((Get-ViolationCount (New-TestPlan -Preemptible @(@{ preemption_action = "x" }))) -gt 0)

# ---- 3. Sanitization ---------------------------------------------------------
Write-Host "`n=== 3. Log sanitization ===" -ForegroundColor Cyan
$pemHead = "-----BEGIN " + "PRIVATE KEY-----"; $pemTail = "-----END " + "PRIVATE KEY-----"
$raw = "instance ocid1.instance.oc1.sa-saopaulo-1.anwxeljrexampleexampleexample123456 at 198.51.100.23 in Abcd:US-ASHBURN-AD-2`nkey_file=/home/u/.oci/key.pem`nfp aa:bb:cc:dd:ee:ff:00:11:22:33:44:55:66:77:88:99`n$pemHead`nMIIEv...`n$pemTail"
$safe = Protect-Text $raw
Assert-True "sanitize: OCID masked" ($safe -notmatch "anwxeljrexample" -and $safe -match "ocid1\.instance\.\.\.123456")
Assert-True "sanitize: IP masked" ($safe -notmatch "100\.23" -and $safe -match "198\.51\.x\.x")
Assert-True "sanitize: AD prefix removed" ($safe -notmatch "Abcd:" -and $safe -match "US-ASHBURN-AD-2")
Assert-True "sanitize: key_file line dropped" ($safe -notmatch "key\.pem")
Assert-True "sanitize: fingerprint masked" ($safe -notmatch "aa:bb:cc")
Assert-True "sanitize: private key removed" ($safe -notmatch "MIIEv")

if ($SkipScenarios) { Write-Host "`nScenarios skipped." }
else {
# ---- 4. Scenarios ------------------------------------------------------------
Write-Host "`n=== 4. Provisioning loop scenarios (mocked oci/terraform) ===" -ForegroundColor Cyan
$hostExe = (Get-Process -Id $PID).Path
$worker = Join-Path $Root "lib/provision-loop.ps1"
$mockOci = Join-Path $PSScriptRoot "mocks/oci.ps1"
$mockTf = Join-Path $PSScriptRoot "mocks/terraform.ps1"
$work = Join-Path ([System.IO.Path]::GetTempPath()) ("ofsp-tests-" + [guid]::NewGuid().ToString("N").Substring(0, 8))
New-Item -ItemType Directory -Path $work -Force | Out-Null
$ociCfg = Join-Path $work "oci-config"
Set-Content -Path $ociCfg -Value "[DEFAULT]`nuser=ocid1.user.oc1..aaaaaaaatestuser000000`ntenancy=ocid1.tenancy.oc1..aaaaaaaatesttenancy0000`nregion=us-ashburn-1`nkey_file=~/.oci/test.pem"
$pubKey = Join-Path $work "test_key.pub"
Set-Content -Path $pubKey -Value "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITESTKEYONLYTESTKEYONLYTESTKEYONLYAA test"

function Invoke-Scenario {
    param([string]$Scenario, [switch]$DryRunFirst, [switch]$DryRunOnly, [int]$MaxRounds = 2, [int]$IntervalSeconds = 0, [scriptblock]$Before, [switch]$NoWait)
    $script:seq++
    $dir = Join-Path $work ("{0}-{1}" -f $Scenario, $script:seq)
    $tf = Join-Path $dir "tf"; $st = Join-Path $dir "state"; $mock = Join-Path $dir "mock"
    foreach ($d in @($tf, $st, $mock)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    Set-Content -Path (Join-Path $tf "main.tf") -Value "# test"
    $cfg = [ordered]@{
        oci_config_profile = "DEFAULT"; region = "us-ashburn-1"; tenancy_ocid = "ocid1.tenancy.oc1..aaaaaaaatesttenancy0000"; compartment_ocid = ""
        availability_domains = @("Abcd:US-ASHBURN-AD-1", "Abcd:US-ASHBURN-AD-2", "Abcd:US-ASHBURN-AD-3"); availability_domain = "Abcd:US-ASHBURN-AD-1"
        image_ocid = "ocid1.image.oc1.iad.aaaaaaaafullexample000000002"; instance_ocpus = 2; instance_memory_in_gbs = 12
        instance_display_name = "free-arm-server"; ssh_public_key_path = $pubKey; admin_ssh_cidr = "203.0.113.10/32"
    }
    Write-JsonFile -Path (Join-Path $tf "terraform.tfvars.json") -Object $cfg
    $env:OFSP_STATE_DIR = $st; $env:OFSP_TERRAFORM_DIR = $tf; $env:OFSP_MOCK_DIR = $mock
    $env:OFSP_MOCK_SCENARIO = $Scenario; $env:OFSP_TEST_MODE = "1"; $env:OCI_CLI_CONFIG_FILE = $ociCfg
    $common = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $worker, "-TerraformPath", $mockTf, "-OciPath", $mockOci, "-IntervalMinutes", "0", "-TestIntervalSeconds", "$IntervalSeconds", "-DelayBetweenAttemptsSeconds", "0", "-MaxRounds", "$MaxRounds")
    if ($DryRunFirst -or $DryRunOnly) {
        & $hostExe @common -DryRun *> (Join-Path $dir "dryrun.out")
        $dryCode = $LASTEXITCODE
        if ($DryRunOnly) { return @{ Code = $dryCode; Dir = $dir; State = $st; Mock = $mock } }
        if ($dryCode -ne 0) { return @{ Code = "dryrun-failed-$dryCode"; Dir = $dir; State = $st; Mock = $mock } }
    }
    if ($Before) { & $Before $st }
    if ($NoWait) {
        $argLine = ($common | ForEach-Object { if ($_ -match '\s') { "`"$_`"" } else { $_ } }) -join " "
        $isWin = ($PSVersionTable.PSVersion.Major -lt 6) -or $IsWindows
        if ($isWin) { $proc = Start-Process -FilePath $hostExe -ArgumentList $argLine -PassThru -WindowStyle Hidden }
        else { $proc = Start-Process -FilePath $hostExe -ArgumentList $argLine -PassThru -RedirectStandardOutput (Join-Path $dir "bg.out") }
        return @{ Proc = $proc; Dir = $dir; State = $st; Mock = $mock }
    }
    & $hostExe @common *> (Join-Path $dir "run.out")
    return @{ Code = $LASTEXITCODE; Dir = $dir; State = $st; Mock = $mock }
}

$r = Invoke-Scenario -Scenario "capacity" -DryRunOnly
Assert-Equal "scenario dry run succeeds and writes gate" 0 $r.Code
Assert-True  "dry run created nothing" (-not (Test-Path (Join-Path $r.Mock "instance-created")) -and -not (Test-Path (Join-Path $r.Mock "apply-count")))

$r = Invoke-Scenario -Scenario "capacity"
Assert-Equal "real run without dry run is blocked (gate)" 13 $r.Code

$r = Invoke-Scenario -Scenario "capacity" -DryRunFirst -MaxRounds 2
Assert-Equal "capacity everywhere -> max rounds (exit 1)" 1 $r.Code
Assert-Equal "capacity: 12 combinations x 2 rounds attempted" 24 ((Get-Content (Join-Path $r.Mock "apply-count") -Raw).Trim())
Assert-True  "capacity: no server created" (-not (Test-Path (Join-Path $r.Mock "instance-created")))

$r = Invoke-Scenario -Scenario "capacity-then-success" -DryRunFirst -MaxRounds 3
Assert-Equal "success after capacity retries (exit 0)" 0 $r.Code
Assert-True  "success: provisioned.json written" (Test-Path (Join-Path $r.State "provisioned.json"))
Assert-Equal "success: stopped at 5th attempt (alternating ADs, then 2/6 tier)" 5 ((Get-Content (Join-Path $r.Mock "apply-count") -Raw).Trim())
$logText = (Get-ChildItem (Join-Path $r.State "logs") -Filter "provision-*.log" | Get-Content -Raw)
Assert-True  "success: log does not contain the public IP" ($logText -notmatch "198\.51\.100\.23")
Assert-True  "success: log does not contain full OCIDs" ($logText -notmatch "aaaaaaaatesttenancy")

$r = Invoke-Scenario -Scenario "ratelimit" -DryRunFirst -MaxRounds 3
Assert-Equal "rate limit is retried next round, then success" 0 $r.Code

foreach ($pair in @(@("auth", 40), @("quota", 41), @("billing", 42), @("unknown", 49), @("statelock", 32))) {
    $r = Invoke-Scenario -Scenario $pair[0] -DryRunFirst -MaxRounds 3
    Assert-Equal "$($pair[0]) error stops immediately (exit $($pair[1]))" $pair[1] $r.Code
    Assert-Equal "$($pair[0]): only one attempt made" 1 ((Get-Content (Join-Path $r.Mock "apply-count") -Raw).Trim())
}

$r = Invoke-Scenario -Scenario "network" -DryRunFirst -MaxRounds 5
Assert-Equal "network errors in 3 consecutive rounds stop (exit 44)" 44 $r.Code

$r = Invoke-Scenario -Scenario "timeout-but-created" -DryRunFirst
Assert-Equal "apply error but server exists -> success, no retry" 0 $r.Code
Assert-Equal "timeout-but-created: single attempt" 1 ((Get-Content (Join-Path $r.Mock "apply-count") -Raw).Trim())

$r = Invoke-Scenario -Scenario "duplicate" -DryRunOnly
Assert-Equal "existing instance with same name -> refuse duplicate (exit 3)" 3 $r.Code

$r = Invoke-Scenario -Scenario "stale" -DryRunOnly
Assert-Equal "state has instance but OCI does not -> needs review (exit 31)" 31 $r.Code

$r = Invoke-Scenario -Scenario "no-allowance" -DryRunOnly
Assert-Equal "Always Free allowance already used -> blocked (exit 23)" 23 $r.Code

$r = Invoke-Scenario -Scenario "partial-allowance" -DryRunFirst -MaxRounds 1
Assert-Equal "partial allowance (1 OCPU/6 GB left): only small tiers tried" 6 ((Get-Content (Join-Path $r.Mock "apply-count") -Raw).Trim())

$r = Invoke-Scenario -Scenario "wrong-region" -DryRunOnly
Assert-Equal "configured region is not Home Region (exit 21)" 21 $r.Code

$r = Invoke-Scenario -Scenario "auth-preflight" -DryRunOnly
Assert-Equal "authentication failure in preflight (exit 40)" 40 $r.Code

$r = Invoke-Scenario -Scenario "costly" -DryRunOnly
Assert-Equal "plan above free allotment refused by plan guard (exit 35)" 35 $r.Code

# Parallel-run protection: hold the lock, then start a second loop.
$lockHolder = $null
$r = Invoke-Scenario -Scenario "capacity" -DryRunFirst -Before {
    param($st)
    $script:lockHolder = [System.IO.File]::Open((Join-Path $st "loop.lock"), [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
}
if ($script:lockHolder) { $script:lockHolder.Close() }
Assert-Equal "second concurrent loop refused (exit 50)" 50 $r.Code

# Stop request while waiting between rounds.
$r = Invoke-Scenario -Scenario "capacity" -DryRunFirst -MaxRounds 10 -IntervalSeconds 60 -NoWait
$deadline = (Get-Date).AddSeconds(60)
while ((Get-Date) -lt $deadline) {
    $s = Read-JsonFile (Join-Path $r.State "status.json")
    if ($s -and $s.state -eq "waiting") { break }
    Start-Sleep -Milliseconds 500
}
Set-Content -Path (Join-Path $r.State "STOP") -Value "test"
$exited = $r.Proc.WaitForExit(30000)
Assert-True "stop request ends the loop safely" $exited
if ($exited) { Assert-Equal "stop exit code 5" 5 $r.Proc.ExitCode } else { Stop-Process -Id $r.Proc.Id -Force }
Assert-True "stop: lock released" (-not (Get-LoopProcessInfo -Paths @{ PidFile = (Join-Path $r.State "loop.json"); LockFile = (Join-Path $r.State "loop.lock") }).Running)

# ---- 5. setup.ps1 with mocks -------------------------------------------------
Write-Host "`n=== 5. setup.ps1 (mocked oci/terraform) ===" -ForegroundColor Cyan
$setup = Join-Path $Root "setup.ps1"
$sdir = Join-Path $work "setup"
$stf = Join-Path $sdir "tf"; $sst = Join-Path $sdir "state"; $smock = Join-Path $sdir "mock"
foreach ($d in @($stf, $sst, $smock)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
$env:OFSP_STATE_DIR = $sst; $env:OFSP_TERRAFORM_DIR = $stf; $env:OFSP_MOCK_DIR = $smock
$env:OFSP_MOCK_SCENARIO = "capacity"; $env:OCI_CLI_CONFIG_FILE = $ociCfg
$setupArgs = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $setup, "-OciPath", $mockOci, "-TerraformPath", $mockTf, "-SshKeyPath", ($pubKey -replace '\.pub$', ''), "-AdminCidr", "203.0.113.10/32")
& $hostExe @setupArgs -Check *> (Join-Path $sdir "check.out")
Assert-Equal "setup -Check succeeds with everything in place" 0 $LASTEXITCODE
Assert-True  "setup -Check writes no configuration" (-not (Test-Path (Join-Path $stf "terraform.tfvars.json")))
& $hostExe @setupArgs -Yes *> (Join-Path $sdir "yes.out")
Assert-Equal "setup -Yes completes" 0 $LASTEXITCODE
$written = Read-JsonFile (Join-Path $stf "terraform.tfvars.json")
Assert-Equal "setup: Home Region detected" "us-ashburn-1" $written.region
Assert-Equal "setup: 3 Availability Domains discovered" 3 @($written.availability_domains).Count
Assert-Equal "setup: non-Minimal Ubuntu aarch64 image selected" "ocid1.image.oc1.iad.aaaaaaaafullexample000000002" $written.image_ocid
Assert-Equal "setup: default 2 OCPU" 2 $written.instance_ocpus
Assert-Equal "setup: default 12 GB" 12 $written.instance_memory_in_gbs
& $hostExe @setupArgs -Yes -AdminCidr "0.0.0.0/0" *> (Join-Path $sdir "open.out")
Assert-True  "setup refuses SSH open to the world" ($LASTEXITCODE -ne 0)
Assert-Equal "setup: previous safe CIDR kept" "203.0.113.10/32" (Read-JsonFile (Join-Path $stf "terraform.tfvars.json")).admin_ssh_cidr
$env:OFSP_MOCK_SCENARIO = "auth-preflight"
& $hostExe @setupArgs -Check *> (Join-Path $sdir "auth.out")
Assert-True  "setup reports authentication failure" ($LASTEXITCODE -ne 0)

foreach ($n in @("OFSP_STATE_DIR", "OFSP_TERRAFORM_DIR", "OFSP_MOCK_DIR", "OFSP_MOCK_SCENARIO", "OFSP_TEST_MODE", "OCI_CLI_CONFIG_FILE")) { Remove-Item "Env:$n" -ErrorAction SilentlyContinue }
Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ""
if ($script:failures -eq 0) {
    Write-Host "All $($script:passes) checks passed." -ForegroundColor Green
    exit 0
}
Write-Host "$($script:failures) check(s) failed, $($script:passes) passed." -ForegroundColor Red
exit 1
