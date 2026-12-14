# oracle-free-server-provisioner

🇺🇸 [Read in English](README.md) · ⚡ [Guia rápido](QUICKSTART.md) · 🤖 [Usar com uma IA](AI_PROMPT.md)

Obtenha um **servidor ARM gratuito (Always Free) na Oracle Cloud** (Ampere A1,
Ubuntu 24.04) sem clicar em "Criar" cem vezes. O formato gratuito A1 vive
"sem capacidade" (**"Out of host capacity"**). Esta ferramenta tenta por você,
com segurança, a cada 30 minutos, em todos os Availability Domains da sua Home
Region, e para assim que o servidor existir.

Foi pensada para quem tem pouca experiência técnica: clone o repositório, abra
sua IA (Claude Code, ChatGPT, Copilot, Gemini…) e peça para ela conduzir. Veja
[AI_PROMPT.md](AI_PROMPT.md).

> Projeto independente, sem vínculo com a Oracle. Você é responsável pela sua
> conta; leia a seção [segurança de custos](#seguranca-de-custos).

> **Disponibilidade e custo:** esta ferramenta automatiza tentativas; não reserva capacidade e não garante a criação de um servidor, nem um prazo de sucesso. A disponibilidade depende da Oracle e da região principal da conta. Se a capacidade continuar indisponível após as rodadas configuradas, aguarde e tente novamente mais tarde, sem migrar para recursos pagos. Confirme os limites e a elegibilidade Always Free no Console antes de provisionar. As proteções reduzem o risco de cobranças, mas não substituem essa conferência. A versão pública foi validada com testes simulados; o primeiro provisionamento real ainda não foi validado.

## O que você recebe

| Item | Valor |
|---|---|
| Shape | `VM.Standard.A1.Flex` (Ampere A1, ARM64) |
| Tamanho | 2 OCPU / 12 GB de RAM (alternativas 2/6, 1/6, 1/4 se necessário) |
| Sistema | Canonical Ubuntu 24.04 LTS (aarch64), imagem mais recente da sua região |
| Rede | VCN nova, sub-rede pública, internet gateway; **SSH só a partir do seu IP** |
| Região | A **Home Region** da sua conta (ex.: Ashburn, São Paulo, Vinhedo) |
| Custo | Projetado para ficar dentro da franquia Always Free |

## Como funciona

```
setup.ps1           ferramentas → login OCI → Home Region → ADs → imagem → limites gratuitos → chave SSH → seu IP → configuração
start.ps1 -DryRun   verificações somente leitura + terraform plan (obrigatório, não cria nada)
start.ps1           a cada 30 min (48 rodadas por padrão):
                      para cada tamanho em 2/12, 2/6, 1/6, 1/4:
                        para cada AD da Home Region:
                          plan → inspeção do plano (trava de custo) → apply
                          "Out of host capacity" → próximo AD/tamanho
                          sucesso → para     qualquer outro erro → para
status.ps1          andamento, últimas linhas do log (-Cloud: estado do servidor e IP público)
stop.ps1            interrupção segura entre tentativas; nunca exclui nada
```

A estratégia (rodízio de ADs, tamanhos alternativos 2/12 → 2/6 → 1/6 → 1/4,
rodadas de 30 minutos e classificação de erros que nunca confunde um OPC
request ID contendo "401" com erro de autenticação) vem de uma automação real
que provisionou um servidor com sucesso em novembro de 2026.

## Requisitos

- Windows 10/11 com Windows PowerShell 5.1 ou PowerShell 7 (Linux/macOS:
  PowerShell 7, veja [abaixo](#linux-e-macos))
- Conta na Oracle Cloud (Free Tier ou Pay As You Go)
- Terraform ≥ 1.5, OCI CLI e cliente OpenSSH — o `setup.ps1` verifica e
  oferece instalar o que faltar

## Passo a passo

```powershell
git clone https://github.com/Marlon-BI/oracle-free-server-provisioner.git
cd oracle-free-server-provisioner
Set-ExecutionPolicy -Scope Process Bypass   # vale só para esta janela

.\setup.ps1            # guiado; pergunta antes de cada alteração
.\start.ps1 -DryRun    # obrigatório; não cria nada
.\start.ps1            # inicia as tentativas numa janela minimizada
.\status.ps1           # acompanhe quando quiser
.\status.ps1 -Cloud    # estado do servidor + IP público + comando SSH
.\stop.ps1             # interrompe as tentativas (não exclui nada)
```

Autenticação OCI: se você não tem `~/.oci/config`, o `setup.ps1` explica como
executar `oci setup bootstrap`. Esse comando abre o navegador, você entra na
Oracle Cloud e ele cria uma chave de API **no seu computador**. Nunca cole
senhas, chaves privadas ou tokens num chat com IA.

Quando o servidor existir:

```powershell
ssh -i "$HOME\.ssh\oci_free_server" ubuntu@<IP_PUBLICO>
```

## Comandos

| Comando | Para quê | Opções principais |
|---|---|---|
| `setup.ps1` | Instalação/configuração guiada (pode repetir) | `-Check` (só diagnóstico), `-Yes` (aceita padrões, sem perguntas), `-InstallMissing`, `-RefreshIp`, `-InstanceName`, `-CompartmentOcid`, `-OciProfile`, `-SshKeyPath`, `-AdminCidr` |
| `start.ps1` | DryRun / iniciar tentativas | `-DryRun`, `-Yes`, `-Foreground`, `-IntervalMinutes 30` (mínimo 30), `-MaxRounds 48` |
| `status.ps1` | Andamento (somente leitura) | `-Cloud`, `-Tail 15` |
| `stop.ps1` | Interrupção segura | `-WaitSeconds 60`, `-Force` (último recurso) |

## Segurança

<a id="seguranca-de-custos"></a>**Segurança de custos**

- Somente `VM.Standard.A1.Flex` e somente na **Home Region** (onde existe a
  computação Always Free). A região é detectada, nunca presumida.
- A franquia A1 Always Free é de **2 OCPU / 12 GB para a conta inteira**
  (1.500 OCPU-horas + 9.000 GB-horas por mês, conforme a página oficial
  [Always Free Resources](https://docs.oracle.com/en-us/iaas/Content/FreeTier/freetier_topic-Always_Free_Resources.htm)).
  Antes de cada rodada, a ferramenta lê quanto A1 a conta já usa (em todos os
  compartimentos) e só tenta tamanhos que ainda cabem.
- Três travas independentes: validação das variáveis do Terraform (máx. 2/12),
  pré-condições do recurso e inspeção de cada plano salvo antes do `apply`
  (só os 6 tipos de recurso esperados, somente criação, shape A1, tamanho
  dentro do saldo, volume de boot ≤ 200 GB, sem preemptível/host
  dedicado/reserva de capacidade, sem SSH aberto para a internet).
- Para imediatamente diante de cobrança, cota, limites, autenticação,
  configuração ou erro desconhecido. Só repete "Out of host capacity",
  limitação de taxa da API e quedas curtas de rede.
- Nunca executa `terraform destroy`, nunca faz upgrade da conta, nunca cria
  volumes extras, IPs reservados, balanceadores ou bancos de dados.

A Oracle pode mudar a oferta gratuita e as contas variam. Confira a página
oficial e **Billing & Cost Management** no Console. Contas Pay As You Go são
cobradas pelo que exceder os limites Always Free.

**Duplicidade e execuções parciais**

- Um loop por vez (arquivo de trava exclusivo, liberado automaticamente se o
  processo morrer).
- Recusa criar servidor se já existir um com o mesmo nome (em qualquer estado
  exceto terminado) ou se o estado do Terraform já tiver um.
- Se o `apply` falhar depois que a Oracle aceitou o servidor (timeout, queda
  de conexão), a ferramenta detecta o servidor e para em vez de tentar de novo.
- Recursos de rede deixados por uma execução interrompida são reaproveitados.
- A execução real exige um DryRun bem-sucedido da configuração **exata**
  atual (hash da configuração e dos arquivos Terraform).

**Privacidade**

- Credenciais ficam em `~/.oci/config` e na sua chave de API, fora do
  repositório. Nada aqui as lê ou imprime.
- Sua configuração real (`terraform/terraform.tfvars.json`), o estado do
  Terraform e os logs estão no `.gitignore`.
- Os logs mascaram OCIDs, IPs e fingerprints e descartam linhas que
  mencionem credenciais. O IP público aparece só na tela.

## Regiões

O servidor é sempre criado na **Home Region** da conta, escolhida no cadastro
e que não pode ser trocada. Exemplos:

| Região | Identificador | Availability Domains |
|---|---|---|
| US East (Ashburn) | `us-ashburn-1` | 3 |
| Brazil East (São Paulo) | `sa-saopaulo-1` | 1 |
| Brazil Southeast (Vinhedo) | `sa-vinhedo-1` | 1 |

Outras regiões funcionam igual; os ADs são descobertos automaticamente.
Regiões com um único AD simplesmente repetem esse AD a cada rodada.

## Códigos de saída e solução de problemas

| Código | Significado | O que fazer |
|---|---|---|
| 0 | Servidor existe / DryRun OK | `.\status.ps1 -Cloud` |
| 1 | Rodadas esgotadas, ainda sem capacidade | Normal no A1. Rode `.\start.ps1` de novo mais tarde |
| 3 | Já existe servidor com esse nome | Nada a fazer, ou outro nome com `setup.ps1 -InstanceName` **só** se ainda houver saldo gratuito |
| 5 | Interrompido pelo `stop.ps1` | — |
| 10/11/12 | Falta ferramenta / configuração / login OCI | `.\setup.ps1` |
| 13 | DryRun ausente ou desatualizado | `.\start.ps1 -DryRun` |
| 20 | Verificação somente leitura falhou | Leia a mensagem; confira internet/permissões |
| 21 | Região não é a Home Region | `.\setup.ps1` novamente |
| 22 | Shape ou imagem Ubuntu indisponível | Verifique a região no Console |
| 23 | Sem saldo A1 Always Free | A conta já usa os 2 OCPU/12 GB |
| 24 | Limite de VCN atingido | Exclua uma VCN sem uso |
| 30 | `terraform init` falhou | Verifique acesso a registry.terraform.io |
| 31 | Estado parcial precisa de revisão | `.\status.ps1 -Cloud` e `terraform -chdir=terraform plan` |
| 32 | Estado do Terraform travado | Confirme que nada está rodando e peça ajuda antes de destravar |
| 35 | Trava do plano recusou | Nada foi aplicado. Não contorne; abra uma issue |
| 40 | Erro de autenticação | `.\setup.ps1` (confira a chave de API) |
| 41 | Cota / limite de serviço | Console → Governance → Limits |
| 42 | Possível risco de cobrança | Pare. Leia a mensagem |
| 43 | Erro de configuração | Corrija e rode `.\start.ps1 -DryRun` |
| 44 | Erros de rede em 3 rodadas | Verifique a internet |
| 49 | Erro desconhecido | Leia o log em `state/logs/` (mascarado) |
| 50 | Outro loop em execução | `.\status.ps1` |

**O SSH parou de funcionar?** IPs residenciais mudam. Rode
`.\setup.ps1 -RefreshIp`, depois `terraform -chdir=terraform plan`; se o plano
alterar **somente** a security list, rode `terraform -chdir=terraform apply`.

## Depois do provisionamento

- Atualize o servidor: `sudo apt update && sudo apt upgrade -y`.
- A Oracle pode **recuperar instâncias ociosas** (7 dias com CPU p95, rede e
  memória abaixo de 20%). Mantenha backups do que for importante.
- Para excluir o servidor um dia, faça isso conscientemente no Console OCI
  (ou remova `prevent_destroy` de `terraform/compute.tf` e rode
  `terraform -chdir=terraform destroy`). Esta ferramenta nunca exclui nada.

## Linux e macOS

Instale o PowerShell 7 (`brew install powershell` no macOS; no Linux veja o
[guia da Microsoft](https://learn.microsoft.com/powershell/scripting/install/installing-powershell-on-linux))
e rode os mesmos scripts com `pwsh`:

```bash
pwsh ./setup.ps1
pwsh ./start.ps1 -DryRun
pwsh ./start.ps1          # em segundo plano via nohup
pwsh ./status.ps1
```

## Testes

Tudo é testado offline; nenhum teste acessa a Oracle Cloud.

```powershell
.\tests\run-tests.ps1                  # classificação, trava de plano, mascaramento, 20+ cenários simulados
terraform -chdir=terraform test        # travas do Terraform com provider simulado
```

## Limitações conhecidas

- Capacidade é decisão da Oracle: a ferramenta aumenta suas chances, não
  garante o servidor.
- O computador precisa ficar ligado e acordado durante as tentativas.
- Usa o compartimento raiz da conta, salvo se você passar `-CompartmentOcid`.
- Autenticação por token de sessão expira em ~1 hora; prefira chave de API
  (`oci setup bootstrap`).
- As regras do Free Tier podem mudar; o limite 2 OCPU/12 GB é uma constante
  em `lib/common.ps1` e `terraform/variables.tf`.

## Licença

[MIT](LICENSE)
