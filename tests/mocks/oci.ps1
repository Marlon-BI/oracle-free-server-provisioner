# Fake OCI CLI for tests. Never contacts Oracle Cloud. Behavior is driven
# by $env:OFSP_MOCK_SCENARIO; the "instance exists" flag is a marker file
# in $env:OFSP_MOCK_DIR written by the fake terraform apply.
$scenario = $env:OFSP_MOCK_SCENARIO
$cmd = $args -join " "
$created = Test-Path (Join-Path $env:OFSP_MOCK_DIR "instance-created")

function Out-Json($o) { Write-Output ($o | ConvertTo-Json -Depth 6 -Compress) }

if ($cmd -match "region-subscription list") {
    if ($scenario -eq "auth-preflight") {
        Write-Output 'ServiceError: {"code": "NotAuthenticated", "message": "The required information to complete authentication was not provided.", "status": 401}'
        exit 1
    }
    $homeRegion = "us-ashburn-1"
    if ($scenario -eq "wrong-region") { $homeRegion = "sa-saopaulo-1" }
    Out-Json @{ data = @(@{ "region-name" = $homeRegion; "is-home-region" = $true }) }
    exit 0
}
if ($cmd -match "availability-domain list") {
    Out-Json @{ data = @(@{ name = "Abcd:US-ASHBURN-AD-1" }, @{ name = "Abcd:US-ASHBURN-AD-2" }, @{ name = "Abcd:US-ASHBURN-AD-3" }) }
    exit 0
}
if ($cmd -match "shape list") {
    Out-Json @{ data = @(@{ shape = "VM.Standard.E2.1.Micro" }, @{ shape = "VM.Standard.A1.Flex" }) }
    exit 0
}
if ($cmd -match "image list") {
    Out-Json @{ data = @(
        @{ id = "ocid1.image.oc1.iad.aaaaaaaaminimalexample000001"; "display-name" = "Canonical-Ubuntu-24.04-Minimal-aarch64-2026.11.05-0" },
        @{ id = "ocid1.image.oc1.iad.aaaaaaaafullexample000000002"; "display-name" = "Canonical-Ubuntu-24.04-aarch64-2026.11.05-0" }
    ) }
    exit 0
}
if ($cmd -match "resource-availability get") {
    if ($cmd -match "vcn-count") { Out-Json @{ data = @{ used = 0; available = 2 } }; exit 0 }
    $isAd1 = ($cmd -match "AD-1")
    if ($cmd -match "standard-a1-core-count") {
        $used = 0; if ($scenario -eq "no-allowance" -and $isAd1) { $used = 2 }
        if ($scenario -eq "partial-allowance" -and $isAd1) { $used = 1 }
        Out-Json @{ data = @{ used = $used; available = (4 - $used) } }; exit 0
    }
    if ($cmd -match "standard-a1-memory-count") {
        $used = 0; if ($scenario -eq "no-allowance" -and $isAd1) { $used = 12 }
        if ($scenario -eq "partial-allowance" -and $isAd1) { $used = 6 }
        Out-Json @{ data = @{ used = $used; available = (24 - $used) } }; exit 0
    }
}
if ($cmd -match "instance list-vnics") {
    Out-Json @{ data = @(@{ "public-ip" = "198.51.100.23" }) }
    exit 0
}
if ($cmd -match "instance list") {
    if ($created -or $scenario -eq "duplicate") {
        Out-Json @{ data = @(@{ id = "ocid1.instance.oc1.iad.aaaaaaaaexampleinstance123456"; "display-name" = "free-arm-server"; "lifecycle-state" = "RUNNING"; "availability-domain" = "Abcd:US-ASHBURN-AD-2"; "shape-config" = @{ ocpus = 2; "memory-in-gbs" = 12 } }) }
    }
    exit 0
}
Write-Output "mock oci: unhandled command: $cmd"
exit 2
