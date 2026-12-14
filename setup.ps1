<#
.SYNOPSIS
    Guided installation and configuration. Safe to run many times.

.DESCRIPTION
    Steps (each one is checked first and only changed with your consent):
      1. PowerShell version
      2. Tools: Terraform, OCI CLI, ssh-keygen (guided installation)
      3. OCI authentication (~/.oci/config), validated with a read-only call
      4. Home Region and Availability Domains
      5. VM.Standard.A1.Flex availability and Ubuntu 24.04 ARM64 image
      6. Always Free A1 usage and VCN limit
      7. Duplicate check (instance with the same name)
      8. SSH key pair (generated locally; the private key never leaves your PC)
      9. Your public IP -> SSH access rule (/32)
     10. Writes terraform/terraform.tfvars.json (gitignored) and runs
         `terraform init` (downloads the provider; creates nothing in OCI)

    Nothing here creates cloud resources. The only cloud calls are
    read-only queries.

.PARAMETER Check
    Diagnostics only. Changes nothing (no install, no key, no file).
.PARAMETER Yes
    Accept the safe defaults without prompting (for AI assistants /
    non-interactive terminals). Software is installed only with
    -InstallMissing as well.
.PARAMETER InstallMissing
    Allow installing missing tools (winget/pip/brew).
.PARAMETER RefreshIp
    Only update the SSH access rule (admin_ssh_cidr) to your current IP.
.PARAMETER Force
    Rewrite an existing configuration (never allowed after provisioning
    for image/AD; those stay pinned).

.EXAMPLE
    .\setup.ps1
.EXAMPLE
    .\setup.ps1 -Check
.EXAMPLE
    .\setup.ps1 -Yes -InstallMissing
#>

[CmdletBinding()]
param(
    [switch]$Check,
    [switch]$Yes,
    [switch]$InstallMissing,
    [switch]$RefreshIp,
    [switch]$Force,
    [string]$OciProfile = "DEFAULT",
    [string]$CompartmentOcid = "",
    [string]$InstanceName = "free-arm-server",
    [string]$SshKeyPath = "",
    [string]$AdminCidr = "",
    [string]$OciPath = "oci",
    [string]$TerraformPath = "terraform"
)

$ErrorActionPreference = "Continue"
. (Join-Path $PSScriptRoot "lib/common.ps1")
. (Join-Path $PSScriptRoot "lib/error-classification.ps1")
. (Join-Path $PSScriptRoot "lib/oci.ps1")

$P = Get-OfspPaths
Initialize-OfspStateDir -Paths $P
$null = Start-OfspLog -Paths $P -Name "setup"
$isWin = ($PSVersionTable.PSVersion.Major -lt 6) -or $IsWindows
$isMac = ($PSVersionTable.PSVersion.Major -ge 6) -and $IsMacOS
$pending = New-Object System.Collections.Generic.List[string]

function Step { param([string]$T) Write-Host ""; Write-Log "== $T" "STEP" }
function Ok   { param([string]$T) Write-Log "[OK] $T" "OK" }
function Todo { param([string]$T) Write-Log "[ACTION NEEDED] $T" "WARN"; $pending.Add($T) }
function Fail { param([string]$T) Write-Log "[FAIL] $T" "ERROR"; $pending.Add($T) }

function Confirm-Change {
    param([string]$Question)
    if ($Check) { return $false }
    return (Read-YesNo -Question $Question -AssumeYes:$Yes)
}

function Update-SessionPath {
    $machine = [Environment]::GetEnvironmentVariable("Path", "Machine")
    $user = [Environment]::GetEnvironmentVariable("Path", "User")
    if ($machine -or $user) { $env:Path = "$machine;$user" }
}

function Get-PublicIPv4 {
    foreach ($url in @("https://api.ipify.org", "https://checkip.amazonaws.com", "https://ifconfig.me/ip")) {
        try {
            $r = (Invoke-RestMethod -Uri $url -TimeoutSec 10 -UseBasicParsing).ToString().Trim()
            if ($r -match '^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$') {
                $ok = $true
                foreach ($i in 1..4) { if ([int]$Matches[$i] -gt 255) { $ok = $false } }
                if ($ok) { return $r }
            }
        } catch { }
    }
    return $null
}

Write-Log "=== oracle-free-server-provisioner setup $(if ($Check) { '(check only, no changes)' }) ===" "STEP"

# ---- 1. PowerShell ----------------------------------------------------------
Step "1/10 PowerShell"
$psv = $PSVersionTable.PSVersion
if ($psv.Major -ge 7 -or ($psv.Major -eq 5 -and $psv.Minor -ge 1)) { Ok "PowerShell $psv" }
else { Fail "PowerShell $psv is too old. Install PowerShell 7: https://aka.ms/powershell" }

# ---- 2. Tools ---------------------------------------------------------------
Step "2/10 Tools"
if (Test-CommandAvailable $TerraformPath) {
    $tv = Invoke-Native -FilePath $TerraformPath -Arguments @("version")
    Ok ("Terraform: {0}" -f (($tv.StdOut -split "`n")[0]).Trim())
} else {
    $installed = $false
    if ($InstallMissing -or -not $Yes) {
        if ($isWin -and (Test-CommandAvailable "winget")) {
            if (Confirm-Change "Terraform is missing. Install it with 'winget install Hashicorp.Terraform'?") {
                & winget install --id Hashicorp.Terraform -e --accept-source-agreements --accept-package-agreements
                Update-SessionPath
                $installed = Test-CommandAvailable $TerraformPath
            }
        } elseif ($isMac -and (Test-CommandAvailable "brew")) {
            if (Confirm-Change "Terraform is missing. Install it with Homebrew (hashicorp/tap/terraform)?") {
                & brew tap hashicorp/tap; & brew install hashicorp/tap/terraform
                $installed = Test-CommandAvailable $TerraformPath
            }
        }
    }
    if ($installed) { Ok "Terraform installed." }
    else { Todo "Install Terraform >= 1.5: https://developer.hashicorp.com/terraform/install (Windows: winget install Hashicorp.Terraform). Then open a new terminal." }
}

if (Test-CommandAvailable $OciPath) {
    $ov = Invoke-Native -FilePath $OciPath -Arguments @("--version")
    Ok ("OCI CLI: {0}" -f $ov.StdOut.Trim())
} else {
    $installed = $false
    $py = $null
    foreach ($c in @("python", "python3", "py")) { if (Test-CommandAvailable $c) { $py = $c; break } }
    if ($InstallMissing -or -not $Yes) {
        if ($isMac -and (Test-CommandAvailable "brew")) {
            if (Confirm-Change "OCI CLI is missing. Install it with 'brew install oci-cli'?") {
                & brew install oci-cli
                $installed = Test-CommandAvailable $OciPath
            }
        } elseif ($py) {
            if (Confirm-Change "OCI CLI is missing. Install it with '$py -m pip install --user oci-cli'?") {
                & $py -m pip install --user --upgrade oci-cli
                $scripts = (& $py -c "import sysconfig,os;print(sysconfig.get_path('scripts', os.name + '_user'))" 2>$null)
                if ($scripts -and (Test-Path $scripts)) { $env:Path = "$env:Path$([IO.Path]::PathSeparator)$scripts" }
                $installed = Test-CommandAvailable $OciPath
                if ($installed) { Write-Log "Add this folder to your PATH permanently: $scripts" "WARN" }
            }
        }
    }
    if ($installed) { Ok "OCI CLI installed." }
    else { Todo "Install the OCI CLI: https://docs.oracle.com/en-us/iaas/Content/API/SDKDocs/cliinstall.htm (Windows: MSI installer from https://github.com/oracle/oci-cli/releases, or 'pip install oci-cli'). Then open a new terminal." }
}

if (Test-CommandAvailable "ssh-keygen") { Ok "ssh-keygen available" }
else { Todo "Install the OpenSSH client (Windows: Settings > System > Optional features > OpenSSH Client)." }

if (-not (Test-CommandAvailable $OciPath)) {
    Write-Log "Cannot continue without the OCI CLI. Fix the items above and run .\setup.ps1 again." "ERROR"
    exit 1
}

# ---- 3. OCI authentication --------------------------------------------------
Step "3/10 OCI authentication"
$cfgPath = Get-OciConfigPath
$ociCfg = Read-OciConfigProfile -Path $cfgPath -ProfileName $OciProfile
if (-not $ociCfg) {
    Write-Log "No OCI profile '$OciProfile' in $cfgPath." "WARN"
    Write-Host "  The easiest way: 'oci setup bootstrap'. It opens the browser, you log in to Oracle Cloud,"
    Write-Host "  and it creates an API key and the config file for you (the key stays on this computer)."
    $interactive = $true
    try { if ([Console]::IsInputRedirected) { $interactive = $false } } catch { }
    if ($interactive -and -not $Check -and (Read-YesNo -Question "Run 'oci setup bootstrap' now?")) {
        & $OciPath setup bootstrap --profile-name $OciProfile
        $ociCfg = Read-OciConfigProfile -Path $cfgPath -ProfileName $OciProfile
    }
}
if (-not $ociCfg) {
    Todo "Run 'oci setup bootstrap' YOURSELF in a terminal (it needs your browser login), then run .\setup.ps1 again. AI assistants: ask the user to run it; never ask for passwords or keys."
    exit 1
}
if (-not $ociCfg.tenancy) { Fail "Profile '$OciProfile' has no 'tenancy' entry."; exit 1 }
if ($ociCfg.hasToken -and -not $ociCfg.hasUser) {
    Write-Log "Profile uses a session token (expires in about 1 hour). For a 24 h loop prefer an API key ('oci setup bootstrap')." "WARN"
}
Set-OciContext -OciPath $OciPath -ProfileName $OciProfile
$tenancy = $ociCfg.tenancy
$h = Get-OciHomeRegion -TenancyOcid $tenancy
if (-not $h.Ok) {
    Fail "Authentication test failed ($($h.Class)): $($h.Error)"
    Write-Host "  Check the API key in the Console (Profile > API keys) and the file $cfgPath." -ForegroundColor Yellow
    exit 1
}
Ok "Authenticated. Tenancy $(Format-MaskedOcid $tenancy)"

# ---- 4. Home Region / ADs ---------------------------------------------------
Step "4/10 Home Region and Availability Domains"
$region = $h.Data.HomeRegion
$friendly = $script:KnownRegions[$region]
if (-not $friendly) { $friendly = $region }
Ok "Home Region: $region ($friendly). Always Free compute can only be created here."
if ($ociCfg.region -and $ociCfg.region -ne $region) {
    Write-Log "Your OCI config default region is $($ociCfg.region); this project always uses the Home Region $region explicitly." "WARN"
}
$a = Get-OciAvailabilityDomains -TenancyOcid $tenancy -Region $region
if (-not $a.Ok) { Fail "Could not list Availability Domains: $($a.Error)"; exit 1 }
$ads = @($a.Data)
Ok ("{0} Availability Domain(s): {1}" -f $ads.Count, (($ads | ForEach-Object { Get-ShortAdName $_ }) -join ", "))

$existingCfg = Read-JsonFile $P.TfvarsFile
if (-not $CompartmentOcid -and $existingCfg -and $existingCfg.compartment_ocid) { $CompartmentOcid = $existingCfg.compartment_ocid }
$compartment = $tenancy
if ($CompartmentOcid) { $compartment = $CompartmentOcid }

# ---- 5. Shape and image -----------------------------------------------------
Step "5/10 Shape VM.Standard.A1.Flex and Ubuntu 24.04 ARM64 image"
$s = Test-OciShapeAvailable -CompartmentOcid $compartment -Region $region
if ($s.Ok) { Ok "VM.Standard.A1.Flex is offered in $region." } else { Fail "Shape: $($s.Error)" }
$img = Get-OciUbuntuArmImage -CompartmentOcid $compartment -Region $region
if ($img.Ok) { Ok "Image: $($img.Data.Name)" } else { Fail "Image: $($img.Error)" }

# ---- 6. Free allowance ------------------------------------------------------
Step "6/10 Always Free allowance"
$u = Get-OciA1Usage -TenancyOcid $tenancy -Region $region -AvailabilityDomains $ads
if ($u.Ok) {
    $remO = $script:FreeA1MaxOcpus - $u.Data.UsedOcpus
    $remM = $script:FreeA1MaxMemoryGbs - $u.Data.UsedMemoryGbs
    $msg = "A1 in use: {0} OCPU / {1} GB. Free remaining: {2} OCPU / {3} GB (allotment {4}/{5})." -f $u.Data.UsedOcpus, $u.Data.UsedMemoryGbs, $remO, $remM, $script:FreeA1MaxOcpus, $script:FreeA1MaxMemoryGbs
    if ($remO -ge 1 -and $remM -ge 4) { Ok $msg } else { Fail "$msg Not enough free allowance for a new server." }
    $limO = ($u.Data.AvailableOcpus.Values | Measure-Object -Maximum).Maximum
    if ($null -ne $limO -and $limO -lt 1) { Write-Log "Service limit shows no A1 OCPU available in any AD. Check Governance > Limits in the Console." "WARN" }
} else {
    Fail "Could not read A1 limits ($($u.Class)): $($u.Error). The user needs permission to read limits (tenancy administrators have it)."
}
$v = Get-OciVcnAvailability -TenancyOcid $tenancy -Region $region
if ($v.Ok -and $null -ne $v.Data) {
    if ($v.Data -ge 1) { Ok "VCNs still available: $($v.Data)" } else { Fail "No VCN available (Free Tier allows 2). Delete an unused VCN first." }
}

# ---- 7. Duplicate check -----------------------------------------------------
Step "7/10 Existing server check"
$name = $InstanceName
if ($existingCfg -and $existingCfg.instance_display_name -and -not $PSBoundParameters.ContainsKey("InstanceName")) { $name = $existingCfg.instance_display_name }
$d = Find-OciInstanceByName -CompartmentOcid $compartment -Region $region -DisplayName $name
if ($d.Ok -and @($d.Data).Count -gt 0) {
    if (Test-Path $P.ProvisionedFile) { Ok "Server '$name' already provisioned by this tool." }
    else { Write-Log "An instance named '$name' already exists. The loop will refuse to create a duplicate. Use -InstanceName for a different name only if you have free allowance left." "WARN" }
} elseif ($d.Ok) { Ok "No instance named '$name' exists yet." }
else { Fail "Duplicate check failed: $($d.Error)" }

# ---- 8. SSH key -------------------------------------------------------------
Step "8/10 SSH key"
if (-not $SshKeyPath) {
    if ($existingCfg -and $existingCfg.ssh_public_key_path) { $SshKeyPath = $existingCfg.ssh_public_key_path -replace '\.pub$', '' }
    else { $SshKeyPath = Join-Path (Join-Path (Get-OfspHome) ".ssh") "oci_free_server" }
}
$SshKeyPath = $SshKeyPath -replace '\.pub$', ''
$pubPath = "$SshKeyPath.pub"
if (Test-Path $pubPath) {
    Ok "Public key found: $pubPath"
} elseif (Confirm-Change "Generate a new SSH key pair at $SshKeyPath (ed25519)?") {
    $sshDir = Split-Path -Parent $SshKeyPath
    if (-not (Test-Path $sshDir)) { New-Item -ItemType Directory -Path $sshDir -Force | Out-Null }
    if ($Yes) {
        # Non-interactive: empty passphrase (CreateProcess-style argument
        # string so the empty value survives PowerShell 5.1 and 7).
        Start-Process -FilePath "ssh-keygen" -ArgumentList ('-q -t ed25519 -f "{0}" -C "oci-free-server" -N ""' -f $SshKeyPath) -NoNewWindow -Wait
    } else {
        Write-Host "  You may type a passphrase (recommended) or press Enter twice for none."
        & ssh-keygen -t ed25519 -f $SshKeyPath -C "oci-free-server"
    }
    if (Test-Path $pubPath) { Ok "Key pair created. Private key: $SshKeyPath (never share or commit it)." }
    else { Fail "ssh-keygen did not create $pubPath." }
} else {
    Todo "Create an SSH key: ssh-keygen -t ed25519 -f `"$SshKeyPath`""
}

# ---- 9. Public IP -----------------------------------------------------------
Step "9/10 Your public IP for SSH access"
$cidr = $AdminCidr
if (-not $cidr) {
    $ip = Get-PublicIPv4
    if ($ip) { $cidr = "$ip/32"; Ok "Detected public IPv4 $(Format-MaskedIp $ip) -> rule $(Format-MaskedIp $cidr) (only this address can reach port 22)." }
    else { Todo "Could not detect your public IPv4. Re-run with -AdminCidr x.x.x.x/32." }
} else {
    Ok "Using -AdminCidr $(Format-MaskedIp $cidr)"
}
if ($cidr -and ($cidr -eq "0.0.0.0/0" -or $cidr -notmatch '^\d{1,3}(\.\d{1,3}){3}/\d{1,2}$')) {
    Fail "Invalid or unsafe CIDR '$cidr'. Opening SSH to the whole internet is refused."
    $cidr = $null
}
Write-Host "  Note: home connections often change IP. If SSH stops working later, run .\setup.ps1 -RefreshIp (see README)."

# ---- 10. Write configuration and terraform init -----------------------------
Step "10/10 Configuration file and terraform init"
if ($Check) {
    Write-Log "Check mode: no file written." "INFO"
} elseif ($RefreshIp) {
    if (-not $existingCfg) { Fail "No configuration to refresh. Run .\setup.ps1 first." }
    elseif ($cidr) {
        $existingCfg.admin_ssh_cidr = $cidr
        Write-JsonFile -Path $P.TfvarsFile -Object $existingCfg
        Ok "admin_ssh_cidr updated."
        if (Test-Path $P.ProvisionedFile) {
            Write-Host "  The server exists: apply the new rule with 'terraform -chdir=terraform plan' and, after checking that ONLY the security list changes, 'terraform -chdir=terraform apply'." -ForegroundColor Yellow
        }
    }
} else {
    $canWrite = $true
    $provisioned = Test-Path $P.ProvisionedFile
    if ($existingCfg -and -not $Force) {
        $canWrite = Confirm-Change "terraform.tfvars.json already exists. Update it with the values above?"
    }
    if (-not $img.Ok -or -not $cidr -or -not (Test-Path $pubPath)) {
        $canWrite = $false
        Todo "Configuration not written because some items above are pending."
    }
    if ($canWrite) {
        $imageId = $img.Data.Id
        if ($provisioned -and $existingCfg -and $existingCfg.image_ocid) { $imageId = $existingCfg.image_ocid }
        $cfg = [ordered]@{
            oci_config_profile     = $OciProfile
            region                 = $region
            tenancy_ocid           = $tenancy
            compartment_ocid       = $CompartmentOcid
            availability_domains   = $ads
            availability_domain    = $ads[0]
            image_ocid             = $imageId
            instance_ocpus         = 2
            instance_memory_in_gbs = 12
            instance_display_name  = $name
            ssh_public_key_path    = ($pubPath -replace '\\', '/')
            admin_ssh_cidr         = $cidr
        }
        Write-JsonFile -Path $P.TfvarsFile -Object $cfg
        Write-JsonFile -Path $P.SetupFile -Object ([ordered]@{ at = (Get-Date).ToString("o"); region = $region; imageName = $img.Data.Name; availabilityDomains = $ads.Count })
        Ok "Wrote terraform/terraform.tfvars.json (gitignored; contains your OCIDs, never commit it)."
    }
}

if (-not $Check -and (Test-Path $P.TfvarsFile) -and (Test-CommandAvailable $TerraformPath)) {
    $init = Invoke-Native -FilePath $TerraformPath -Arguments @("-chdir=$($P.TerraformDir)", "init", "-input=false", "-no-color")
    if ($init.ExitCode -eq 0) { Ok "terraform init OK (provider downloaded; nothing created in OCI)." }
    else { Fail "terraform init failed:"; Write-Host (Protect-Text $init.All) }
}

Write-Host ""
if ($pending.Count -eq 0) {
    Write-Log "Setup complete. Next step: .\start.ps1 -DryRun" "OK"
    exit 0
}
Write-Log "Setup has $($pending.Count) pending item(s):" "WARN"
$pending | ForEach-Object { Write-Host "  - $_" -ForegroundColor Yellow }
exit 1
