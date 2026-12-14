# Quickstart / Guia rápido

## 🇧🇷 Português (5 passos)

1. **Crie sua conta** em <https://www.oracle.com/cloud/free/> e anote a
   **Home Region** escolhida (ex.: São Paulo). Ela não pode ser trocada.
2. **Baixe o projeto** (PowerShell):
   ```powershell
   git clone https://github.com/Marlon-BI/oracle-free-server-provisioner.git
   cd oracle-free-server-provisioner
   Set-ExecutionPolicy -Scope Process Bypass
   ```
3. **Configure**: `.\setup.ps1` — responda às perguntas. Se pedir login na
   Oracle, rode `oci setup bootstrap` **você mesmo** e siga o navegador.
4. **Teste sem criar nada**: `.\start.ps1 -DryRun`
5. **Comece**: `.\start.ps1` — depois acompanhe com `.\status.ps1`.
   Para parar: `.\stop.ps1`. Quando terminar: `.\status.ps1 -Cloud` mostra o
   IP e o comando SSH.

Prefere ajuda? Abra sua IA nesta pasta e cole o prompt de
[AI_PROMPT.md](AI_PROMPT.md).

## 🇺🇸 English (5 steps)

1. **Create your account** at <https://www.oracle.com/cloud/free/> and note
   your **Home Region** (it cannot be changed later).
2. **Get the project** (PowerShell):
   ```powershell
   git clone https://github.com/Marlon-BI/oracle-free-server-provisioner.git
   cd oracle-free-server-provisioner
   Set-ExecutionPolicy -Scope Process Bypass
   ```
3. **Configure**: `.\setup.ps1` — answer the questions. If it asks for an
   Oracle login, run `oci setup bootstrap` **yourself** and follow the browser.
4. **Test without creating anything**: `.\start.ps1 -DryRun`
5. **Start**: `.\start.ps1` — then follow it with `.\status.ps1`. To stop:
   `.\stop.ps1`. When done, `.\status.ps1 -Cloud` shows the IP and the SSH
   command.

Want help? Open your AI assistant in this folder and paste the prompt from
[AI_PROMPT.md](AI_PROMPT.md).

## Linux / macOS

Same steps with PowerShell 7: `pwsh ./setup.ps1`, `pwsh ./start.ps1 -DryRun`,
`pwsh ./start.ps1`, `pwsh ./status.ps1`.
