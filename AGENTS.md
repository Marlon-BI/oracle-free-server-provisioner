# Instructions for AI assistants (AGENTS.md)

You are helping a person, possibly with little technical experience, get an
Oracle Cloud Always Free ARM server using this repository. Speak the user's
language (Portuguese if they write in Portuguese). Explain each step in plain
words before running it.

## Golden rules (never break these)

1. **Never ask for, read, print or store secrets**: Oracle password, API
   private key (`*.pem`), `~/.oci/config` contents, session tokens, SSH
   private keys. If the user pastes one, tell them to rotate it.
2. **Never commit or share** `terraform/terraform.tfvars.json`,
   `terraform/*.tfstate*`, `state/`, logs, or anything under `~/.oci` /
   `~/.ssh`. They are gitignored; keep it that way.
3. **Never change the free-tier guards**: shape `VM.Standard.A1.Flex`, the
   2 OCPU / 12 GB caps (`lib/common.ps1`, `terraform/variables.tf`,
   `terraform/compute.tf`), the plan guard (`lib/plan-guard.ps1`), the
   30-minute minimum interval, or the dry-run gate.
4. **Never** run `terraform destroy`, `terraform apply` by hand, delete cloud
   resources, upgrade the Oracle account, or open SSH to `0.0.0.0/0`.
5. **Ask for explicit confirmation** before `.\start.ps1` (the real run).
   Show the dry-run result first.
6. Do not provision anything in the user's account while testing this
   repository; tests use mocks (`.\tests\run-tests.ps1`).

## Workflow

| Step | Command | Notes |
|---|---|---|
| 1. Diagnose | `.\setup.ps1 -Check` | Read-only. Lists what is missing. |
| 2. Tools | `.\setup.ps1 -Yes -InstallMissing` | Installs Terraform/OCI CLI (winget/pip/brew) after the user agrees. Then a **new terminal** may be needed. |
| 3. OCI login | user runs `oci setup bootstrap` | Interactive + browser. **The user must run it themselves.** Do not try to automate it. |
| 4. Configure | `.\setup.ps1 -Yes` | Detects Home Region, ADs, image, limits; creates SSH key (no passphrase in `-Yes` mode; interactive mode lets the user set one); detects public IP; writes config; runs `terraform init`. |
| 5. Dry run | `.\start.ps1 -DryRun` | Mandatory. Creates nothing. Exit 0 = ready. |
| 6. Start | `.\start.ps1 -Yes` | Only after the user explicitly agrees. Runs in a separate minimized window. Use `-Foreground` only if the user wants to watch it. |
| 7. Follow | `.\status.ps1` / `.\status.ps1 -Cloud` | Read-only. |
| 8. Stop | `.\stop.ps1` | Safe; deletes nothing. |

Non-interactive shells: `Read-Host` answers "no" automatically, so prompts
never hang. Use `-Yes` when the user has agreed to the defaults.

Execution policy on Windows: run `Set-ExecutionPolicy -Scope Process Bypass`
in the same session, or call scripts with
`powershell -ExecutionPolicy Bypass -File .\setup.ps1`.

## Interpreting results

Use the exit-code table in [README.md](README.md#exit-codes-and-troubleshooting).
Key points:

- Exit 1 after many rounds is **normal**: Oracle had no free A1 capacity.
  Suggest running `.\start.ps1` again later (nights/weekends often help).
- Exits 40/41/42/43/49 are not retried on purpose. Explain the sanitized
  message; do not "work around" them.
- Exit 35 means the plan guard blocked a possible cost risk: stop and report.
- Exit 3 means a server with that name already exists: do not create another
  unless the user understands the free allowance is shared (2 OCPU/12 GB total).

## Code map

- `setup.ps1`, `start.ps1`, `status.ps1`, `stop.ps1` — user entry points
- `lib/provision-loop.ps1` — the worker (rounds, attempts, safety checks)
- `lib/error-classification.ps1` — pure error classifier
- `lib/plan-guard.ps1` — pure plan inspection (cost guard)
- `lib/oci.ps1` — read-only OCI CLI queries
- `lib/common.ps1` — paths, logging, sanitization, constants
- `terraform/` — the VM and its minimal network
- `tests/` — offline tests with mocked `oci`/`terraform`

When changing code: keep Windows PowerShell 5.1 compatibility (no `??`,
`?:`, `&&`), keep scripts ASCII-only, run `.\tests\run-tests.ps1` and
`terraform -chdir=terraform test`.
