<#
.SYNOPSIS
    Pure, deterministic classification of a terraform/OCI error blob.
    No OCI/terraform calls, no side effects, no file I/O -- safe to
    dot-source from the provisioning loop or from a test script.

.DESCRIPTION
    Classes, checked in this fixed order:
      1. Capacity   -- transient: try the next AD/shape, then the next round.
      2. StateLock  -- Terraform state is locked: stop (needs review).
      3. Auth       -- stop.
      4. RateLimit  -- transient: end this round early, wait for the next.
      5. Quota      -- service limit / quota: stop.
      6. Billing    -- possible paid-resource risk: stop.
      7. Network    -- transient connectivity problem: wait for next round.
      8. Config     -- invalid parameter / bad configuration: stop.
      9. Unknown    -- fallback: stop.

    Capacity is checked FIRST so a real "Out of host capacity" message is
    never miscategorized because some unrelated identifier in the same
    output (an OPC request ID, OCID, UUID or hash) happens to contain a
    bare HTTP-status-looking number.

    None of the patterns is a bare HTTP status code (401/403/409/429/500).
    Those digits turn up by pure coincidence inside OPC request IDs. This
    was observed in a real run: a genuine "Out of host capacity" error
    whose request ID contained the substring "401" was once misclassified
    as an authentication error by a bare "(?i)401" pattern.
#>

$script:ProvisionCapacityPatterns = @(
    "(?i)out of (host )?capacity",
    "(?i)outofcapacity",
    "(?i)insufficient.*capacity",
    "(?i)host capacity",
    "(?i)capacity (is )?not available"
)

$script:ProvisionStateLockPatterns = @(
    "(?i)error acquiring the state lock",
    "(?i)state lock",
    "(?i)lock info:"
)

$script:ProvisionAuthPatterns = @(
    "(?i)\bnotauthenticated\b",
    "(?i)authentication failed",
    "(?i)authorization failed",
    "(?i)invalid.*signature",
    "(?i)notauthorizedornotfound",
    "(?i)unable to authenticate",
    "(?i)did not find a proper configuration for (private )?key",
    "(?i)could not find (the )?config file",
    "(?i)401\s*-\s*notauthenticated",
    "(?i)http/?\s*401\b",
    "(?i)status\s*code\s*[:=]?\s*401\b"
)

# Rate limiting is not a service limit: Oracle throttles bursts of API
# calls. It is treated as transient (wait for the next round).
$script:ProvisionRateLimitPatterns = @(
    "(?i)toomanyrequests",
    "(?i)too many requests",
    "(?i)429\s*-\s*toomanyrequests"
)

$script:ProvisionQuotaPatterns = @(
    "(?i)limitexceeded",
    "(?i)quota exceeded",
    "(?i)quotaexceeded",
    "(?i)servicelimit",
    "(?i)service limit",
    "(?i)limit .* (has been |was )?exceeded"
)

$script:ProvisionBillingPatterns = @(
    "(?i)pay.?as.?you.?go",
    "(?i)upgrade.*account",
    "(?i)billing",
    "(?i)requires.*payment",
    "(?i)subscription required",
    "(?i)paymentrequired",
    "(?i)not available for (the )?free tier",
    "(?i)free.?tier.*not (allowed|eligible|supported)"
)

$script:ProvisionNetworkPatterns = @(
    "(?i)dial tcp",
    "(?i)i/o timeout",
    "(?i)connection reset by peer",
    "(?i)no such host",
    "(?i)tls handshake timeout",
    "(?i)connection refused",
    "(?i)temporary failure in name resolution",
    "(?i)could not connect to the endpoint"
)

$script:ProvisionConfigPatterns = @(
    "(?i)invalidparameter",
    "(?i)400\s*-\s*invalid",
    "(?i)invalid value for variable",
    "(?i)unsupported argument",
    "(?i)missing required argument",
    "(?i)resource precondition failed"
)

# Classes the loop may recover from by waiting. Everything else stops it.
$script:ProvisionTransientClasses = @("Capacity", "RateLimit", "Network")

function Test-ProvisionErrorPattern {
    param([string]$Text, [string[]]$Patterns)
    foreach ($p in $Patterns) {
        if ($Text -match $p) { return $true }
    }
    return $false
}

function Get-ProvisionErrorClassification {
    <#
    .SYNOPSIS
        Classifies $Text (combined stdout+stderr of one terraform/oci
        call) into Capacity, StateLock, Auth, RateLimit, Quota, Billing,
        Network, Config or Unknown. Pure function.
    #>
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)

    if (Test-ProvisionErrorPattern -Text $Text -Patterns $script:ProvisionCapacityPatterns)   { return "Capacity" }
    if (Test-ProvisionErrorPattern -Text $Text -Patterns $script:ProvisionStateLockPatterns)  { return "StateLock" }
    if (Test-ProvisionErrorPattern -Text $Text -Patterns $script:ProvisionAuthPatterns)       { return "Auth" }
    if (Test-ProvisionErrorPattern -Text $Text -Patterns $script:ProvisionRateLimitPatterns)  { return "RateLimit" }
    if (Test-ProvisionErrorPattern -Text $Text -Patterns $script:ProvisionQuotaPatterns)      { return "Quota" }
    if (Test-ProvisionErrorPattern -Text $Text -Patterns $script:ProvisionBillingPatterns)    { return "Billing" }
    if (Test-ProvisionErrorPattern -Text $Text -Patterns $script:ProvisionNetworkPatterns)    { return "Network" }
    if (Test-ProvisionErrorPattern -Text $Text -Patterns $script:ProvisionConfigPatterns)     { return "Config" }
    return "Unknown"
}

function Test-ProvisionErrorTransient {
    param([Parameter(Mandatory)][string]$Classification)
    return ($script:ProvisionTransientClasses -contains $Classification)
}

function Get-ProvisionExitCode {
    # Maps a stopping classification to the loop's exit code.
    param([Parameter(Mandatory)][string]$Classification)
    switch ($Classification) {
        "StateLock" { return 32 }
        "Auth"      { return 40 }
        "Quota"     { return 41 }
        "Billing"   { return 42 }
        "Config"    { return 43 }
        "Network"   { return 44 }
        default     { return 49 }
    }
}
