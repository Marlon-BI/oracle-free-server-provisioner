<#
.SYNOPSIS
    Pure inspection of a saved Terraform plan (output of
    `terraform show -json <planfile>`, already parsed with ConvertFrom-Json).
    Returns a list of human-readable violations; an empty list means the
    plan only creates the Always Free resources this project expects.

.DESCRIPTION
    Third, independent cost-safety layer (after variables.tf validation and
    compute.tf preconditions). Refuses, among others:
      - any resource type other than the six this project manages;
      - any delete/replace/update (the loop only ever creates);
      - a shape other than VM.Standard.A1.Flex;
      - OCPU/memory above what remains of the Always Free allotment;
      - boot volumes above the 200 GB storage allotment;
      - preemptible, dedicated-host or capacity-reservation launches;
      - SSH open to the whole internet.
#>

$script:PlanAllowedResourceTypes = @(
    "oci_core_vcn",
    "oci_core_internet_gateway",
    "oci_core_route_table",
    "oci_core_security_list",
    "oci_core_subnet",
    "oci_core_instance"
)

function Get-PlanFieldValue {
    # Returns the first element when the provider encodes a block as a list.
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $null }
    $value = $prop.Value
    if ($value -is [System.Array]) {
        if ($value.Count -eq 0) { return $null }
        return $value[0]
    }
    return $value
}

function Test-PlanIsFree {
    param(
        [Parameter(Mandatory)]$Plan,
        [Parameter(Mandatory)][double]$MaxOcpus,
        [Parameter(Mandatory)][double]$MaxMemoryGbs,
        [int]$MaxBootVolumeGbs = 200
    )

    $violations = New-Object System.Collections.Generic.List[string]
    $changes = @($Plan.resource_changes)
    $instanceCreates = 0

    foreach ($rc in $changes) {
        if ($null -eq $rc) { continue }
        $actions = @($rc.change.actions)
        $isNoop = ($actions.Count -eq 1 -and ($actions[0] -eq "no-op" -or $actions[0] -eq "read"))
        if ($isNoop) { continue }

        if ($rc.mode -eq "data") { continue }

        if ($script:PlanAllowedResourceTypes -notcontains $rc.type) {
            $violations.Add("Unexpected resource type '$($rc.type)' ($($rc.address)).")
            continue
        }
        if (-not ($actions.Count -eq 1 -and $actions[0] -eq "create")) {
            $violations.Add("Action '$($actions -join ',')' on $($rc.address) -- the loop only creates resources; anything else needs manual review.")
            continue
        }

        $after = $rc.change.after

        if ($rc.type -eq "oci_core_instance") {
            $instanceCreates++
            if ($after.shape -ne "VM.Standard.A1.Flex") {
                $violations.Add("Instance shape '$($after.shape)' is not VM.Standard.A1.Flex.")
            }
            $shapeConfig = Get-PlanFieldValue -Object $after -Name "shape_config"
            $ocpus = Get-PlanFieldValue -Object $shapeConfig -Name "ocpus"
            $mem = Get-PlanFieldValue -Object $shapeConfig -Name "memory_in_gbs"
            if ($null -eq $ocpus -or [double]$ocpus -gt $MaxOcpus) {
                $violations.Add("Instance OCPUs '$ocpus' exceed the remaining Always Free allotment ($MaxOcpus).")
            }
            if ($null -eq $mem -or [double]$mem -gt $MaxMemoryGbs) {
                $violations.Add("Instance memory '$mem' GB exceeds the remaining Always Free allotment ($MaxMemoryGbs GB).")
            }
            $source = Get-PlanFieldValue -Object $after -Name "source_details"
            $boot = Get-PlanFieldValue -Object $source -Name "boot_volume_size_in_gbs"
            if ($null -ne $boot -and "$boot" -ne "" -and [double]$boot -gt $MaxBootVolumeGbs) {
                $violations.Add("Boot volume $boot GB exceeds the $MaxBootVolumeGbs GB Always Free storage allotment.")
            }
            foreach ($forbidden in @("preemptible_instance_config", "dedicated_vm_host_id", "capacity_reservation_id", "compute_cluster_id")) {
                $v = Get-PlanFieldValue -Object $after -Name $forbidden
                if ($null -ne $v -and "$v" -ne "") {
                    $violations.Add("Instance sets '$forbidden' -- not part of the Always Free launch this project allows.")
                }
            }
        }

        if ($rc.type -eq "oci_core_security_list") {
            foreach ($rule in @($after.ingress_security_rules)) {
                if ($null -eq $rule) { continue }
                if ($rule.source -eq "0.0.0.0/0" -or $rule.source -eq "::/0") {
                    $violations.Add("Security list opens ingress to the whole internet ($($rule.source)).")
                }
            }
        }
    }

    if ($instanceCreates -gt 1) {
        $violations.Add("Plan creates $instanceCreates instances; at most one is allowed.")
    }

    # Unrolled on purpose: callers wrap the result in @() to count it.
    return $violations.ToArray()
}
