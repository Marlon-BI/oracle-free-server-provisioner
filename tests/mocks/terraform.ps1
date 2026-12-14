# Fake Terraform for tests. Never contacts Oracle Cloud and never creates
# anything outside $env:OFSP_MOCK_DIR. Driven by $env:OFSP_MOCK_SCENARIO.
$scenario = $env:OFSP_MOCK_SCENARIO
$mockDir = $env:OFSP_MOCK_DIR
$rest = @($args | Where-Object { $_ -notlike "-chdir=*" })
$sub = $rest[0]
$marker = Join-Path $mockDir "instance-created"
$counterFile = Join-Path $mockDir "apply-count"

switch ($sub) {
    "init"    { Write-Output "Terraform has been successfully initialized!"; exit 0 }
    "version" { Write-Output "Terraform v1.9.0"; exit 0 }
    "state" {
        if (Test-Path $marker) {
            "oci_core_instance.server", "oci_core_internet_gateway.main", "oci_core_route_table.public", "oci_core_security_list.public", "oci_core_subnet.public", "oci_core_vcn.main" | ForEach-Object { Write-Output $_ }
        } elseif ($scenario -eq "stale") {
            Write-Output "oci_core_instance.server"
        }
        exit 0
    }
    "plan" {
        $out = ($rest | Where-Object { $_ -like "-out=*" }) -replace "^-out=", ""
        if ($out) { Set-Content -Path $out -Value "fake plan" }
        $ocpus = 2; $mem = 12
        foreach ($a in $rest) {
            if ($a -match "^-var=instance_ocpus=(\d+)") { $ocpus = [int]$Matches[1] }
            if ($a -match "^-var=instance_memory_in_gbs=(\d+)") { $mem = [int]$Matches[1] }
        }
        Set-Content -Path (Join-Path $mockDir "last-plan-size") -Value "$ocpus/$mem"
        Write-Output "Plan: 6 to add, 0 to change, 0 to destroy."
        exit 0
    }
    "show" {
        $size = "2/12"
        $sizeFile = Join-Path $mockDir "last-plan-size"
        if (Test-Path $sizeFile) { $size = (Get-Content $sizeFile -Raw).Trim() }
        $ocpus = [int]($size.Split("/")[0]); $mem = [int]($size.Split("/")[1])
        if ($scenario -eq "costly") { $ocpus = 4; $mem = 24 }
        $plan = @{
            format_version = "1.2"
            resource_changes = @(
                @{ address = "oci_core_vcn.main"; mode = "managed"; type = "oci_core_vcn"; change = @{ actions = @("create"); after = @{ cidr_blocks = @("10.0.0.0/16") } } },
                @{ address = "oci_core_security_list.public"; mode = "managed"; type = "oci_core_security_list"; change = @{ actions = @("create"); after = @{ ingress_security_rules = @(@{ source = "203.0.113.10/32"; protocol = "6" }) } } },
                @{ address = "oci_core_instance.server"; mode = "managed"; type = "oci_core_instance"; change = @{ actions = @("create"); after = @{
                    shape = "VM.Standard.A1.Flex"; shape_config = @(@{ ocpus = $ocpus; memory_in_gbs = $mem })
                    source_details = @(@{ source_type = "image"; boot_volume_size_in_gbs = $null }); preemptible_instance_config = @()
                } } }
            )
        }
        Write-Output ($plan | ConvertTo-Json -Depth 10 -Compress)
        exit 0
    }
    "apply" {
        $n = 0
        if (Test-Path $counterFile) { $n = [int](Get-Content $counterFile -Raw) }
        $n++
        Set-Content -Path $counterFile -Value $n
        $capacityMsg = "Error: 500-InternalError, Out of host capacity.`nOPC request ID: 80ddcb214761f1feef24e74ea78a728a/0F0BF3EEA4B00650CE11D06A49414424/B8469C929B4B38006DC2F4440166D177"
        $fail = $null
        switch ($scenario) {
            "capacity"              { $fail = $capacityMsg }
            "partial-allowance"     { $fail = $capacityMsg }
            "capacity-then-success" { if ($n -le 4) { $fail = $capacityMsg } }
            "ratelimit"             { if ($n -eq 1) { $fail = "Error: 429-TooManyRequests, Too many requests for the tenant" } }
            "auth"                  { $fail = "Error: 401-NotAuthenticated, The required information to complete authentication was not provided." }
            "quota"                 { $fail = "Error: 400-LimitExceeded, The following service limits were exceeded: standard-a1-core-count" }
            "billing"               { $fail = "Error: 402-PaymentRequired, Upgrade your account to Pay As You Go to launch this shape." }
            "unknown"               { $fail = "Error: 500-InternalError, Something completely unexpected happened." }
            "network"               { $fail = "Error: dial tcp: lookup iaas.us-ashburn-1.oraclecloud.com: i/o timeout" }
            "statelock"             { $fail = "Error: Error acquiring the state lock`nLock Info: ID: 1234" }
            "timeout-but-created"   { Set-Content -Path $marker -Value "created"; $fail = "Error: context deadline exceeded while waiting for state to become 'RUNNING'" }
        }
        if ($fail) { Write-Output $fail; exit 1 }
        Set-Content -Path $marker -Value "created"
        Write-Output "Apply complete! Resources: 6 added, 0 changed, 0 destroyed."
        exit 0
    }
    "output" {
        Write-Output (@{
            instance_display_name  = @{ value = "free-arm-server" }
            availability_domain    = @{ value = "Abcd:US-ASHBURN-AD-2" }
            instance_ocpus         = @{ value = 2 }
            instance_memory_in_gbs = @{ value = 12 }
            lifecycle_state        = @{ value = "RUNNING" }
            public_ip              = @{ value = "198.51.100.23" }
            private_ip             = @{ value = "10.0.1.10" }
        } | ConvertTo-Json -Compress)
        exit 0
    }
}
Write-Output "mock terraform: unhandled: $($rest -join ' ')"
exit 2
