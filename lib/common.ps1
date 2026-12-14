<#
.SYNOPSIS
    Shared helpers for setup.ps1, start.ps1, status.ps1, stop.ps1 and the
    provisioning loop. Dot-source only; defines functions, runs nothing.
    Compatible with Windows PowerShell 5.1 and PowerShell 7+ (Windows,
    Linux, macOS).
#>

# Always Free Ampere A1 allotment for the whole tenancy (Oracle docs,
# "Always Free Resources": 1,500 OCPU-hours + 9,000 GB-hours per month).
$script:FreeA1MaxOcpus = 2
$script:FreeA1MaxMemoryGbs = 12
$script:FreeStorageGbs = 200
$script:AllowedShape = "VM.Standard.A1.Flex"

# Fallback matrix preserved from the original, successful automation:
# primary 2 OCPU/12 GB, then 2/6, 1/6 and 1/4.
$script:ShapeTiers = @(
    @{ OCPU = 2; MEM = 12 },
    @{ OCPU = 2; MEM = 6 },
    @{ OCPU = 1; MEM = 6 },
    @{ OCPU = 1; MEM = 4 }
)

$script:KnownRegions = @{
    "us-ashburn-1"  = "US East (Ashburn)"
    "sa-saopaulo-1" = "Brazil East (Sao Paulo)"
    "sa-vinhedo-1"  = "Brazil Southeast (Vinhedo)"
}

function Get-OfspPaths {
    $root = Split-Path -Parent $PSScriptRoot
    $stateDir = $env:OFSP_STATE_DIR
    if ([string]::IsNullOrEmpty($stateDir)) { $stateDir = Join-Path $root "state" }
    $tfDir = $env:OFSP_TERRAFORM_DIR
    if ([string]::IsNullOrEmpty($tfDir)) { $tfDir = Join-Path $root "terraform" }
    return @{
        Root            = $root
        Lib             = $PSScriptRoot
        TerraformDir    = $tfDir
        TfvarsFile      = Join-Path $tfDir "terraform.tfvars.json"
        ProvisionedVars = Join-Path $tfDir "provisioned.auto.tfvars.json"
        StateDir        = $stateDir
        LogDir          = Join-Path $stateDir "logs"
        StatusFile      = Join-Path $stateDir "status.json"
        LockFile        = Join-Path $stateDir "loop.lock"
        PidFile         = Join-Path $stateDir "loop.json"
        StopFile        = Join-Path $stateDir "STOP"
        DryRunFile      = Join-Path $stateDir "dryrun-ok.json"
        ProvisionedFile = Join-Path $stateDir "provisioned.json"
        SetupFile       = Join-Path $stateDir "setup-summary.json"
        PlanFile        = Join-Path $stateDir "attempt.tfplan"
    }
}

function Initialize-OfspStateDir {
    param([hashtable]$Paths)
    foreach ($d in @($Paths.StateDir, $Paths.LogDir)) {
        if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    }
}

# ---- Sanitization -----------------------------------------------------------

function Format-MaskedOcid {
    param([string]$Ocid)
    if ([string]::IsNullOrEmpty($Ocid)) { return "-" }
    if ($Ocid.Length -le 14) { return $Ocid }
    $parts = $Ocid.Split(".")
    $kind = "ocid"
    if ($parts.Count -ge 2) { $kind = "ocid1.$($parts[1])" }
    return "{0}...{1}" -f $kind, $Ocid.Substring($Ocid.Length - 6)
}

function Format-MaskedIp {
    param([string]$Ip)
    if ($Ip -match '^(\d{1,3})\.(\d{1,3})\.\d{1,3}\.\d{1,3}(/\d+)?$') {
        return "{0}.{1}.x.x{2}" -f $Matches[1], $Matches[2], $Matches[3]
    }
    return $Ip
}

function Protect-Text {
    <#
    .SYNOPSIS
        Masks OCIDs, IPv4 addresses, key fingerprints, PEM blocks and
        tenancy namespaces; drops lines that mention credential material.
        Applied to everything written to logs or the status file.
    #>
    param([AllowNull()][AllowEmptyString()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return "" }
    $t = $Text
    $t = [regex]::Replace($t, '-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(-----END [A-Z ]*PRIVATE KEY-----|$)', '[REDACTED PRIVATE KEY]')
    $t = [regex]::Replace($t, 'ocid1\.([a-z0-9]+)\.[A-Za-z0-9._:-]*([A-Za-z0-9]{6})', 'ocid1.$1...$2')
    $t = [regex]::Replace($t, '\b(\d{1,3})\.(\d{1,3})\.\d{1,3}\.\d{1,3}\b', '$1.$2.x.x')
    $t = [regex]::Replace($t, '\b([0-9a-fA-F]{2}:){15}[0-9a-fA-F]{2}\b', '[REDACTED FINGERPRINT]')
    $t = [regex]::Replace($t, '(?i)(ssh-(ed25519|rsa)|ecdsa-sha2-[a-z0-9]+) [A-Za-z0-9+/=]{20,}', '$1 [REDACTED PUBLIC KEY]')
    # Availability Domain names carry a tenancy-specific prefix ("Abcd:SA-SAOPAULO-1-AD-1").
    $t = [regex]::Replace($t, '\b[A-Za-z0-9]{3,8}:([A-Z]{2}-[A-Z]+(-\d+)?-AD-\d+)\b', '$1')
    $keywords = '(?i)(private[_ ]?key|pass_?phrase|password|secret|api[_ ]?key|security_token|key_file\s*=|fingerprint\s*=|token\s*[:=])'
    $lines = $t -split "`r?`n" | ForEach-Object {
        if ($_ -match $keywords) { "[line redacted: mentions credential material]" } else { $_ }
    }
    return ($lines -join "`n")
}

function Get-ShortAdName {
    # "Abcd:US-ASHBURN-AD-1" -> "AD-1"
    param([string]$AdName)
    if ($AdName -match '(AD-\d+)$') { return $Matches[1] }
    return (Protect-Text $AdName)
}

# ---- Logging ----------------------------------------------------------------

$script:OfspLogFile = $null

function Start-OfspLog {
    param([hashtable]$Paths, [string]$Name)
    Initialize-OfspStateDir -Paths $Paths
    $script:OfspLogFile = Join-Path $Paths.LogDir ("{0}-{1}.log" -f $Name, (Get-Date -Format "yyyyMMdd-HHmmss"))
    return $script:OfspLogFile
}

function Write-Log {
    param([string]$Message, [string]$Level = "INFO")
    $safe = Protect-Text $Message
    $line = "[{0}] [{1}] {2}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Level, $safe
    $color = switch ($Level) {
        "ERROR" { "Red" }
        "WARN"  { "Yellow" }
        "OK"    { "Green" }
        "STEP"  { "Cyan" }
        default { "Gray" }
    }
    Write-Host $line -ForegroundColor $color
    if ($script:OfspLogFile) {
        try { Add-Content -Path $script:OfspLogFile -Value $line -Encoding UTF8 } catch { }
    }
}

# ---- Small utilities --------------------------------------------------------

function Test-CommandAvailable {
    param([string]$Name)
    return [bool](Get-Command $Name -ErrorAction SilentlyContinue)
}

function Get-OfspHome {
    if ($env:HOME) { return $env:HOME }
    return $env:USERPROFILE
}

function Get-OciConfigPath {
    if ($env:OCI_CLI_CONFIG_FILE) { return $env:OCI_CLI_CONFIG_FILE }
    return (Join-Path (Join-Path (Get-OfspHome) ".oci") "config")
}

function Read-OciConfigProfile {
    <#
    .SYNOPSIS
        Parses ~/.oci/config and returns the non-secret fields of one
        profile (tenancy, region, user presence). Never returns key
        material or the fingerprint. $null if the profile is missing.
    #>
    param([string]$Path, [string]$ProfileName = "DEFAULT")
    if (-not (Test-Path $Path)) { return $null }
    $current = $null
    $result = $null
    foreach ($raw in (Get-Content $Path)) {
        $line = $raw.Trim()
        if ($line -eq "" -or $line.StartsWith("#")) { continue }
        if ($line -match '^\[(.+)\]$') {
            $current = $Matches[1]
            if ($current -eq $ProfileName) { $result = @{ tenancy = $null; region = $null; hasUser = $false; hasKeyFile = $false; hasToken = $false } }
            continue
        }
        if ($current -ne $ProfileName -or $null -eq $result) { continue }
        if ($line -match '^([A-Za-z_]+)\s*=\s*(.*)$') {
            $k = $Matches[1].ToLower(); $v = $Matches[2].Trim()
            switch ($k) {
                "tenancy"              { $result.tenancy = $v }
                "region"               { $result.region = $v }
                "user"                 { $result.hasUser = $true }
                "key_file"             { $result.hasKeyFile = $true }
                "security_token_file"  { $result.hasToken = $true }
            }
        }
    }
    return $result
}

function Invoke-Native {
    <#
    .SYNOPSIS
        Runs a native command (or a .ps1 mock in tests) capturing stdout and
        stderr separately. Returns @{ ExitCode; StdOut; StdErr; All }.
    #>
    param([Parameter(Mandatory)][string]$FilePath, [string[]]$Arguments = @())
    $errFile = [System.IO.Path]::GetTempFileName()
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $global:LASTEXITCODE = 0
        $out = & $FilePath @Arguments 2> $errFile
        $code = $LASTEXITCODE
        if ($null -eq $code) { $code = 0 }
        $stdout = ($out | Out-String)
        $stderr = ""
        if (Test-Path $errFile) { $stderr = (Get-Content $errFile -Raw) }
        if ($null -eq $stderr) { $stderr = "" }
        return @{ ExitCode = [int]$code; StdOut = $stdout; StdErr = $stderr; All = ($stdout + "`n" + $stderr) }
    } finally {
        $ErrorActionPreference = $prevEap
        Remove-Item $errFile -Force -ErrorAction SilentlyContinue
    }
}

function ConvertFrom-JsonSafe {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    try { return ($Text | ConvertFrom-Json) } catch { return $null }
}

function Read-JsonFile {
    param([string]$Path)
    if (-not (Test-Path $Path)) { return $null }
    try { return (Get-Content $Path -Raw | ConvertFrom-Json) } catch { return $null }
}

function Write-JsonFile {
    param([string]$Path, $Object)
    $json = $Object | ConvertTo-Json -Depth 8
    # UTF-8 without BOM so Terraform can read *.tfvars.json files.
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Get-ConfigFingerprint {
    <#
    .SYNOPSIS
        SHA-256 over the tfvars file and every *.tf file. The dry-run gate
        is only valid for the exact configuration it was run against.
    #>
    param([hashtable]$Paths)
    $sb = New-Object System.Text.StringBuilder
    if (Test-Path $Paths.TfvarsFile) { [void]$sb.Append((Get-Content $Paths.TfvarsFile -Raw)) }
    Get-ChildItem -Path $Paths.TerraformDir -Filter "*.tf" -ErrorAction SilentlyContinue | Sort-Object Name | ForEach-Object {
        [void]$sb.Append($_.Name)
        [void]$sb.Append((Get-Content $_.FullName -Raw))
    }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes(($sb.ToString() -replace "`r`n", "`n"))
        return ([BitConverter]::ToString($sha.ComputeHash($bytes)) -replace "-", "").ToLower()
    } finally { $sha.Dispose() }
}

function Get-LoopProcessInfo {
    <#
    .SYNOPSIS
        Returns @{ Running; Pid; StartedAt; Mode } from the pid file,
        confirming the lock is really held (a stale pid file is ignored).
    #>
    param([hashtable]$Paths)
    $info = @{ Running = $false; Pid = $null; StartedAt = $null; Mode = $null }
    $pidData = Read-JsonFile $Paths.PidFile
    if ($pidData) {
        $info.Pid = $pidData.pid; $info.StartedAt = $pidData.startedAt; $info.Mode = $pidData.mode
    }
    if (Test-Path $Paths.LockFile) {
        try {
            $fs = [System.IO.File]::Open($Paths.LockFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
            $fs.Close()
        } catch {
            $info.Running = $true
        }
    }
    return $info
}

function Read-YesNo {
    <#
    .SYNOPSIS
        Asks a yes/no question. Returns $true with -AssumeYes. When the
        session is not interactive (e.g. driven by an AI agent without a
        terminal), returns $false -- the safe default.
    #>
    param([string]$Question, [switch]$AssumeYes)
    if ($AssumeYes) { Write-Host "$Question [auto: yes]"; return $true }
    $interactive = [Environment]::UserInteractive
    try { if ([Console]::IsInputRedirected) { $interactive = $false } } catch { }
    if (-not $interactive) {
        Write-Host "$Question [non-interactive: no]" -ForegroundColor Yellow
        return $false
    }
    try {
        $answer = Read-Host "$Question [y/N]"
    } catch {
        return $false
    }
    return ($answer -match '^(?i)(y|yes|s|sim)$')
}
