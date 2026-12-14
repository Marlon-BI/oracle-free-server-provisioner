# Prompt for your AI assistant / Prompt para sua IA

Open a terminal **inside the cloned folder**, start your AI assistant there
(Claude Code, Codex, Copilot, Gemini CLI, Cursor…) and paste one of the
prompts below. If your AI cannot run commands (e.g. a web chat), it will tell
you what to type and you paste the results back — but **never paste
passwords, keys or tokens**.

---

## 🇧🇷 Português

```text
Quero criar um servidor gratuito (Always Free) na Oracle Cloud usando o
projeto oracle-free-server-provisioner, que já está nesta pasta.

Antes de tudo, leia AGENTS.md (e CLAUDE.md, se você for o Claude Code) e
siga essas regras à risca. Depois, conduza-me passo a passo, em português e
em linguagem simples:

1. Rode .\setup.ps1 -Check e me explique o que falta.
2. Instale o que faltar só depois de me perguntar.
3. Se eu ainda não tiver login configurado na Oracle, me diga para rodar
   eu mesmo "oci setup bootstrap" e me explique o que vai aparecer no
   navegador. Não peça minha senha, chave privada nem token.
4. Rode .\setup.ps1 -Yes para configurar (região, imagem Ubuntu ARM,
   chave SSH, meu IP) e me mostre o resumo.
5. Rode .\start.ps1 -DryRun e me explique o resultado.
6. Só com a minha confirmação explícita, rode .\start.ps1 -Yes.
7. Me ensine a acompanhar com .\status.ps1 e a parar com .\stop.ps1.
8. Quando o servidor existir, mostre o IP e o comando SSH
   (.\status.ps1 -Cloud) e me ajude a fazer o primeiro acesso.

Regras: não altere os limites gratuitos (2 OCPU / 12 GB), não crie nada pago,
não rode terraform destroy nem terraform apply manualmente, não abra o SSH
para a internet inteira, não faça commit de arquivos de configuração,
estado, logs ou chaves. Se aparecer erro de autenticação, cobrança, limite
ou desconhecido, pare e me explique.
```

---

## 🇺🇸 English

```text
I want to create a free (Always Free) Oracle Cloud server using the
oracle-free-server-provisioner project that is in this folder.

First read AGENTS.md (and CLAUDE.md if you are Claude Code) and follow those
rules strictly. Then guide me step by step, in plain language:

1. Run .\setup.ps1 -Check and explain what is missing.
2. Install missing tools only after asking me.
3. If my Oracle login is not configured, tell me to run "oci setup
   bootstrap" myself and explain what the browser will show. Never ask for
   my password, private key or token.
4. Run .\setup.ps1 -Yes to configure (region, Ubuntu ARM image, SSH key,
   my IP) and show me the summary.
5. Run .\start.ps1 -DryRun and explain the result.
6. Only with my explicit confirmation, run .\start.ps1 -Yes.
7. Show me how to follow progress with .\status.ps1 and stop with .\stop.ps1.
8. When the server exists, show the IP and SSH command (.\status.ps1 -Cloud)
   and help me log in for the first time.

Rules: do not change the free limits (2 OCPU / 12 GB), do not create anything
paid, do not run terraform destroy or a manual terraform apply, do not open
SSH to the whole internet, do not commit configuration, state, logs or keys.
On authentication, billing, limit or unknown errors, stop and explain.
```

> Linux/macOS: replace `.\script.ps1` with `pwsh ./script.ps1`.
