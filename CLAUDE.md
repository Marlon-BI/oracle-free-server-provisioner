# CLAUDE.md

Follow [AGENTS.md](AGENTS.md) — it is the single source of rules for AI
assistants in this repository. Claude Code specifics:

- **Interactive commands** (`oci setup bootstrap`, `ssh-keygen` with a
  passphrase, `.\setup.ps1` without `-Yes`): ask the user to type them with
  the `!` prefix (e.g. `! oci setup bootstrap`) so they run in this session
  with the user's own keyboard and browser. Never ask the user to paste the
  results of those commands if they contain secrets.
- On Windows, prefer the PowerShell tool. Prefix calls with
  `powershell -NoProfile -ExecutionPolicy Bypass -File` when the execution
  policy blocks scripts.
- `.\start.ps1` (real run) is an outward-facing action in the user's cloud
  account: confirm with the user first, every time, then pass `-Yes`.
- Do not use `-Foreground` for long runs from Claude Code: the default
  background window keeps running after the session ends. Check progress with
  `.\status.ps1`.
- Never read `~/.oci/config`, `*.pem`, `terraform/terraform.tfvars.json`,
  `*.tfstate` or `state/` contents into the conversation unless the user asks
  and you mask OCIDs/IPs. `.\status.ps1` already prints a safe summary.
- Before committing changes to this repository: `.\tests\run-tests.ps1`,
  `terraform -chdir=terraform fmt -check -recursive`,
  `terraform -chdir=terraform test`, and `git status` to confirm no
  gitignored file is staged.
