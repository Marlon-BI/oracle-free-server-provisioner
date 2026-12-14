# oracle-free-server-provisioner

🇧🇷 [Leia em português](README.pt-BR.md) · ⚡ [Quickstart](QUICKSTART.md) · 🤖 [Use it with an AI assistant](AI_PROMPT.md)

Get an **Oracle Cloud Always Free ARM server** (Ampere A1, Ubuntu 24.04) without
clicking "Create" a hundred times. The free A1 shape is often
**"Out of host capacity"**. This tool keeps trying for you, safely, every
30 minutes, across every Availability Domain of your Home Region, and stops as
soon as the server exists.

It is designed for people with little technical experience: clone the
repository, open your AI assistant (Claude Code, ChatGPT, Copilot, Gemini…)
and ask it to guide you. See [AI_PROMPT.md](AI_PROMPT.md).

> Not affiliated with Oracle. "Oracle Cloud" and "OCI" are trademarks of their
> owners. You are responsible for your own account; read the
> [cost safety](#cost-safety) section.

> **Availability and cost:** this tool automates retries; it does not reserve capacity or guarantee a server or a time to success. Availability depends on Oracle and your account's home region. If capacity remains unavailable after the configured rounds, wait and retry later without switching to paid resources. Verify Always Free eligibility and limits in the Console before provisioning. The safeguards reduce billing risk but do not replace this verification. The public version has been validated with simulated tests; a live provisioning run has not yet been validated.

## What you get

| Item | Value |
|---|---|
| Shape | `VM.Standard.A1.Flex` (Ampere A1, ARM64) |
| Size | 2 OCPU / 12 GB RAM (falls back to 2/6, 1/6, 1/4 if needed) |
| OS | Canonical Ubuntu 24.04 LTS (aarch64), newest image of your region |
| Network | New VCN, public subnet, internet gateway; **SSH only from your IP** |
| Region | Your tenancy **Home Region** (e.g. Ashburn, São Paulo, Vinhedo) |
| Cost | Designed to stay inside the Always Free allotment |

## How it works

```
setup.ps1        tools → OCI login → Home Region → ADs → image → free limits → SSH key → your IP → config
start.ps1 -DryRun   read-only checks + terraform plan (mandatory, creates nothing)
start.ps1           every 30 min (48 rounds by default):
                      for tier in 2/12, 2/6, 1/6, 1/4:
                        for AD in your Home Region ADs:
                          plan → inspect plan (cost guard) → apply
                          "Out of host capacity" → next AD/tier
                          success → stop    any other error → stop
status.ps1       progress, last log lines (-Cloud: server state and public IP)
stop.ps1         safe stop between attempts; never deletes anything
```

The retry strategy (AD rotation, tier fallback 2/12 → 2/6 → 1/6 → 1/4,
30-minute rounds, error classification that never mistakes an OPC request ID
containing "401" for an auth error) comes from a real automation that
successfully provisioned a server in November 2026.

## Requirements

- Windows 10/11 with Windows PowerShell 5.1 or PowerShell 7 (Linux/macOS:
  PowerShell 7, see [below](#linux-and-macos))
- An Oracle Cloud account (Free Tier or Pay As You Go)
- Terraform ≥ 1.5, OCI CLI, OpenSSH client — `setup.ps1` checks them and offers
  to install what is missing

## Step by step

```powershell
git clone https://github.com/Marlon-BI/oracle-free-server-provisioner.git
cd oracle-free-server-provisioner
Set-ExecutionPolicy -Scope Process Bypass   # only for this terminal window

.\setup.ps1            # guided; asks before every change
.\start.ps1 -DryRun    # mandatory; creates nothing
.\start.ps1            # starts the attempts in a minimized window
.\status.ps1           # check progress any time
.\status.ps1 -Cloud    # server state + public IP + SSH command
.\stop.ps1             # stop the attempts (deletes nothing)
```

OCI authentication: if you have no `~/.oci/config`, `setup.ps1` explains how to
run `oci setup bootstrap`. That command opens your browser, you log in to
Oracle Cloud, and it creates an API key **on your computer**. Never paste
passwords, private keys or tokens into a chat with an AI.

When the server exists:

```powershell
ssh -i "$HOME\.ssh\oci_free_server" ubuntu@<PUBLIC_IP>
```

## Commands

| Command | Purpose | Main options |
|---|---|---|
| `setup.ps1` | Guided install/config (safe to re-run) | `-Check` (diagnose only), `-Yes` (accept defaults, non-interactive), `-InstallMissing`, `-RefreshIp`, `-InstanceName`, `-CompartmentOcid`, `-OciProfile`, `-SshKeyPath`, `-AdminCidr` |
| `start.ps1` | Dry run / start attempts | `-DryRun`, `-Yes`, `-Foreground`, `-IntervalMinutes 30` (minimum 30), `-MaxRounds 48` |
| `status.ps1` | Progress (read-only) | `-Cloud`, `-Tail 15` |
| `stop.ps1` | Safe stop | `-WaitSeconds 60`, `-Force` (last resort) |

## Safety design

**Cost safety**<a id="cost-safety"></a>

- Only `VM.Standard.A1.Flex`, only in the **Home Region** (Always Free compute
  exists only there). The region is detected, never guessed.
- The Always Free A1 allotment is **2 OCPU / 12 GB for the whole tenancy**
  (1,500 OCPU-hours + 9,000 GB-hours per month, per Oracle's
  [Always Free Resources](https://docs.oracle.com/en-us/iaas/Content/FreeTier/freetier_topic-Always_Free_Resources.htm)
  page). Before every round the tool reads how much A1 your tenancy already
  uses (all compartments) and only tries sizes that still fit.
- Three independent guards: Terraform variable validation (max 2/12),
  resource preconditions, and an inspection of every saved plan before
  `apply` (only the 6 expected resource types, create-only, A1 shape, size
  within the remaining allotment, boot volume ≤ 200 GB, no
  preemptible/dedicated/reservation launches, no SSH open to the world).
- Stops immediately on anything that looks like billing, quota, limits,
  authentication, configuration or an unknown error. Retries only
  "Out of host capacity", API rate limiting and short network outages.
- Never runs `terraform destroy`, never upgrades your account, never creates
  block volumes, reserved IPs, load balancers or databases.

Oracle can change its free offer and accounts differ. Check the official page
and **Billing & Cost Management** in the Console. Pay As You Go accounts are
charged for anything above the Always Free limits.

**Duplicates and partial runs**

- One loop at a time (exclusive lock file; released automatically if the
  process dies).
- Refuses to create a server if one with the same name exists (any state
  except terminated) or if Terraform state already has one.
- If an apply fails after Oracle accepted the server (timeout, dropped
  connection), the tool detects the server and stops instead of trying again.
- Network resources left by an interrupted run are reused, not duplicated.
- A real run requires a successful dry run of the **exact** current
  configuration (hash of the config and Terraform files).

**Privacy**

- Credentials stay in `~/.oci/config` and your API key file, outside the
  repository. Nothing in this repository reads or prints them.
- Your real configuration (`terraform/terraform.tfvars.json`), Terraform state
  and logs are gitignored.
- Logs mask OCIDs, IP addresses, key fingerprints and drop any line that
  mentions credential material. The public IP is shown on screen only.

## Regions

The server is always created in your tenancy **Home Region**, chosen when you
signed up and impossible to change. Examples:

| Region | Identifier | Availability Domains |
|---|---|---|
| US East (Ashburn) | `us-ashburn-1` | 3 |
| Brazil East (São Paulo) | `sa-saopaulo-1` | 1 |
| Brazil Southeast (Vinhedo) | `sa-vinhedo-1` | 1 |

Any other region works the same way; the ADs are discovered automatically.
Regions with a single AD simply retry that AD in every round.

## Exit codes and troubleshooting

| Code | Meaning | What to do |
|---|---|---|
| 0 | Server exists / dry run OK | `.\status.ps1 -Cloud` |
| 1 | Max rounds reached, still no capacity | Normal for A1. Run `.\start.ps1` again later |
| 3 | A server with that name already exists | Nothing to do, or choose another name with `setup.ps1 -InstanceName` **only** if you still have free allowance |
| 5 | Stopped by `stop.ps1` | — |
| 10/11/12 | Tool / config / OCI login missing | `.\setup.ps1` |
| 13 | Dry run missing or outdated | `.\start.ps1 -DryRun` |
| 20 | Read-only check failed | Read the message; check internet/permissions |
| 21 | Region is not the Home Region | `.\setup.ps1` again |
| 22 | Shape or Ubuntu image unavailable | Check the region in the Console |
| 23 | No Always Free A1 allowance left | Your tenancy already uses its 2 OCPU/12 GB |
| 24 | VCN limit reached | Delete an unused VCN |
| 30 | `terraform init` failed | Check internet access to registry.terraform.io |
| 31 | Partial state needs review | `.\status.ps1 -Cloud`, then `terraform -chdir=terraform plan` |
| 32 | Terraform state locked | Make sure no run is active, then ask for help before unlocking |
| 35 | Plan guard refused the plan | Nothing applied. Do not bypass; open an issue |
| 40 | Authentication error | `.\setup.ps1` (check API key) |
| 41 | Quota / service limit | Console → Governance → Limits |
| 42 | Possible billing risk | Stop. Read the message |
| 43 | Configuration error | Fix config, `.\start.ps1 -DryRun` |
| 44 | Network errors in 3 rounds | Check internet |
| 49 | Unknown error | Read the log in `state/logs/` (sanitized) |
| 50 | Another loop is running | `.\status.ps1` |

**SSH stopped working?** Home IPs change. Run `.\setup.ps1 -RefreshIp`, then
`terraform -chdir=terraform plan`; if the plan **only** updates the security
list, run `terraform -chdir=terraform apply`.

## After provisioning

- Update the server: `sudo apt update && sudo apt upgrade -y`.
- Oracle may **reclaim idle** Always Free instances (7 days with CPU p95,
  network and memory all below 20%). Keep backups of anything important.
- To delete the server one day, do it consciously in the OCI Console (or
  remove `prevent_destroy` from `terraform/compute.tf` and run
  `terraform -chdir=terraform destroy`). This tool never deletes anything.

## Linux and macOS

Install PowerShell 7 (`brew install powershell` on macOS; see
[Microsoft's guide](https://learn.microsoft.com/powershell/scripting/install/installing-powershell-on-linux)
on Linux), then run the same scripts with `pwsh`:

```bash
pwsh ./setup.ps1
pwsh ./start.ps1 -DryRun
pwsh ./start.ps1          # background via nohup
pwsh ./status.ps1
```

## Tests

Everything is tested offline; no test touches Oracle Cloud.

```powershell
.\tests\run-tests.ps1                  # classification, plan guard, sanitization, 20+ mocked scenarios
terraform -chdir=terraform test        # Terraform guards with a mock provider
```

## Known limitations

- Capacity is Oracle's decision: the tool raises your chances, it cannot
  guarantee a server.
- Your computer must stay on and awake while attempts run (no cloud scheduler).
- Uses the tenancy root compartment unless you pass `-CompartmentOcid`.
- Session-token authentication expires after ~1 hour; prefer API keys
  (`oci setup bootstrap`).
- Free Tier rules can change; the 2 OCPU/12 GB limit is a constant in
  `lib/common.ps1` and `terraform/variables.tf`.

## License

[MIT](LICENSE)
