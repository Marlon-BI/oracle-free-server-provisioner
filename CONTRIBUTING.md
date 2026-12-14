# Contributing / Como contribuir

- `main` is protected: changes only through Pull Requests, with passing CI
  (`linux`, `powershell-windows`) and an approving review from the code owner
  (@Marlon-BI). Direct pushes, force pushes and branch deletion are blocked.
- Open a branch (`feat/...`, `fix/...`, `docs/...`), push it and open a PR.
- Before pushing: `.\tests\run-tests.ps1` and `terraform -chdir=terraform test`.
- Never include credentials, `terraform.tfvars.json`, Terraform state, logs,
  real OCIDs or IP addresses. See [SECURITY.md](SECURITY.md).

---

- A `main` é protegida: alterações só por Pull Request, com CI aprovado
  (`linux`, `powershell-windows`) e revisão aprovada do responsável
  (@Marlon-BI). Push direto, force push e exclusão da branch são bloqueados.
- Crie uma branch, envie e abra um PR.
- Antes de enviar: `.\tests\run-tests.ps1` e `terraform -chdir=terraform test`.
- Nunca inclua credenciais, `terraform.tfvars.json`, estado do Terraform,
  logs, OCIDs reais ou IPs. Veja [SECURITY.md](SECURITY.md).
