# Security / Segurança

## Reporting / Como reportar

Please report vulnerabilities privately through GitHub
(**Security → Report a vulnerability**) instead of a public issue.
Por favor, reporte vulnerabilidades em privado pelo GitHub
(**Security → Report a vulnerability**), não em issue pública.

## Never share / Nunca compartilhe

When opening issues or asking for help, **never** include
(ao abrir issues ou pedir ajuda, **nunca** inclua):

- `~/.oci/config`, API keys (`*.pem`), fingerprints, session tokens
- SSH private keys (`~/.ssh/oci_free_server`)
- `terraform/terraform.tfvars.json`, `*.tfstate`, `state/`
- Full OCIDs, your public IP, the server's IP

Logs in `state/logs/` are already sanitized, but review them before posting.
Os logs em `state/logs/` já são mascarados, mas revise antes de publicar.

If a secret leaked, rotate it: delete the API key in the OCI Console
(Profile → API keys) and create a new one (`oci setup bootstrap`).
Se um segredo vazou, troque-o: apague a chave de API no Console OCI
(Perfil → API keys) e crie outra (`oci setup bootstrap`).
