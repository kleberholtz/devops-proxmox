# Proxmox Cloud Template Builder

> Automação de criação de templates Cloud-Init no Proxmox VE (Ubuntu e Debian) e provisionamento de VMs via Terraform.

![Proxmox VE](https://img.shields.io/badge/Proxmox_VE-8.x%20%7C%209.x-E57000?style=flat-square&logo=proxmox&logoColor=white)
![Terraform](https://img.shields.io/badge/Terraform-≥%201.8-7B42BC?style=flat-square&logo=terraform&logoColor=white)
![Bash](https://img.shields.io/badge/Bash-5.x-4EAA25?style=flat-square&logo=gnubash&logoColor=white)
![bpg/proxmox](https://img.shields.io/badge/provider-bpg%2Fproxmox%200.84-blue?style=flat-square)

---

## Sumário

1. [Visão geral](#visão-geral)
2. [Arquitetura de VMIDs](#arquitetura-de-vmids)
3. [Pré-requisitos](#pré-requisitos)
4. [Fluxo de execução](#fluxo-de-execução)
5. [Etapa 1 — RBAC Terraform](#etapa-1--configurar-rbac-para-o-terraform)
6. [Etapa 2 — Templates de VM](#etapa-2--criar-os-templates-de-vm)
7. [Etapa 3 — Provisionar com Terraform](#etapa-3--provisionar-vms-com-terraform)
8. [Segurança](#segurança)
9. [Resolução de problemas](#resolução-de-problemas)

---

## Visão geral

```
proxmox/
├── prepare-terraform.sh    # Cria usuário, role e token da API para o Terraform
├── prepare-cloud.sh        # Baixa imagens, customiza e cria templates no Proxmox
├── terraform/              # Código Terraform para provisionar VMs a partir dos templates
│   ├── main.tf             # Recursos de VM (clone dos templates)
│   ├── provider.tf         # Configuração do provider bpg/proxmox
│   ├── variables.tf        # Declaração de variáveis
│   └── terraform.tfvars    # ⚠ Credenciais — NÃO versionar
├── .gitignore
└── README.md
```

---

## Arquitetura de VMIDs

Os VMIDs seguem a convenção `9000–9005` para templates e `9100–9105` para VMs clonadas.

| VMID | Tipo | Distribuição | Usuário Cloud-Init |
|------|------|-------------|--------------------|
| 9000 | Template | Ubuntu 22.04 LTS (Jammy) | ubuntu |
| 9001 | Template | Ubuntu 24.04 LTS (Noble) | ubuntu |
| 9002 | Template | Ubuntu 26.04 | ubuntu |
| 9003 | Template | Debian 11 (Bullseye) | debian |
| 9004 | Template | Debian 12 (Bookworm) | debian |
| 9005 | Template | Debian 13 (Trixie) | debian |
| 9100–9105 | VM (clone) | Mesmas distros acima | — |

> Os templates ativos no `prepare-cloud.sh` podem diferir da tabela acima.
> Consulte o array `IMAGES` no início do script para a lista real habilitada.

---

## Pré-requisitos

| Componente | Versão | Onde executa |
|---|---|---|
| Proxmox VE | 8.x ou 9.x | Nó Proxmox |
| Bash | 5.x | Nó Proxmox |
| libguestfs-tools | qualquer recente | Nó Proxmox (instalado automaticamente) |
| Terraform | ≥ 1.8 | Máquina local ou CI |
| Provider bpg/proxmox | ~> 0.84 | Instalado pelo `terraform init` |

Os scripts Bash **devem ser executados diretamente no nó Proxmox como root**.
O Terraform pode ser executado de qualquer máquina com acesso à API do Proxmox.

---

## Fluxo de execução

```
Nó Proxmox
├── 1. bash prepare-terraform.sh
│        └─ cria terraform@pve, role Terraform, ACL e API token
│
└── 2. bash prepare-cloud.sh
         └─ baixa imagens → customiza → cria VMs → converte em templates
                                                    (VMIDs 9000–9005)

Máquina local / CI/CD
└── 3. terraform apply
         └─ clona templates → provisiona VMs de teste
                              (VMIDs 9100–9105, nó ps2)
```

---

## Etapa 1 — Configurar RBAC para o Terraform

Execute **uma única vez** no nó Proxmox, ou sempre que precisar atualizar permissões:

```bash
bash prepare-terraform.sh
```

O script realiza automaticamente:

| Ação | Comportamento |
|---|---|
| Detectar versão do Proxmox | Aplica conjunto de privilégios correto para PVE 8 ou 9 |
| Criar usuário `terraform@pve` | Idempotente — ignora se já existir |
| Criar/atualizar role `Terraform` | Sempre atualiza os privilégios |
| Aplicar ACL em `/` | Sempre aplica para garantir consistência |
| Criar token `terraform@pve!terraform` | Cria se não existir; exige `--rotate-token` para recriar |
| Aplicar ACL para o token | Necessário quando `privsep=1` |

> [!IMPORTANT]
> **O secret do token é exibido apenas uma vez.** Salve-o imediatamente em um gerenciador de segredos (Vault, 1Password, Bitwarden, etc.).

### Opções disponíveis

| Flag | Padrão | Descrição |
|---|---|---|
| `--env-file FILE` | — | Carregar variáveis de um arquivo `.env` |
| `--user USER@REALM` | `terraform@pve` | Usuário Proxmox |
| `--token-name NAME` | `terraform` | Nome do token de API |
| `--role-name NAME` | `Terraform` | Nome da role |
| `--acl-path PATH` | `/` | Caminho da ACL |
| `--endpoint URL` | — | Endpoint para exibição no resumo final |
| `--privsep 0\|1` | `1` | Separação de privilégios do token |
| `--rotate-token` | — | Recriar o token se já existir |
| `--non-interactive` | — | Modo não interativo para CI/CD |
| `--dry-run` | — | Exibir ações sem aplicar alterações |
| `-h, --help` | — | Exibir ajuda |

### Uso com arquivo .env

Crie um arquivo de configuração (não versionar):

```bash
# terraform.env
TERRAFORM_USER=terraform@pve
TOKEN_NAME=terraform
ROLE_NAME=Terraform
PVE_ENDPOINT=https://10.0.0.3:8006/api2/json
PRIVSEP=1
```

```bash
bash prepare-terraform.sh --env-file terraform.env
```

### Uso em CI/CD

```bash
bash prepare-terraform.sh \
  --non-interactive \
  --rotate-token \
  --endpoint "https://10.0.0.3:8006/api2/json"
```

### Dry-run (auditoria sem alterações)

```bash
bash prepare-terraform.sh --dry-run
```

---

## Etapa 2 — Criar os templates de VM

Execute no nó Proxmox como root:

```bash
bash prepare-cloud.sh
```

O script realiza automaticamente:

1. Instala dependências faltantes (`wget`, `libguestfs-tools`, `openssl`)
2. Valida o ambiente: storage, bridge de rede, chave SSH, comandos obrigatórios
3. Baixa cada imagem cloud oficial com retries e verificação de integridade
4. Customiza a imagem com `virt-customize`:
   - Instala e habilita `qemu-guest-agent`
   - Redireciona mirrors APT para `sa-east-1` (Ubuntu)
5. Cria a VM com configurações modernas para Proxmox 8/9
6. Converte em template e valida o resultado

O processo é **totalmente idempotente**: a re-execução pula templates já existentes e imagens já preparadas (marker baseado em SHA-256 da imagem).

### Variáveis de ambiente

| Variável | Padrão | Descrição |
|---|---|---|
| `STORAGE` | `local-lvm` | Storage para os discos das VMs |
| `BRIDGE` | `vmbr0` | Bridge de rede |
| `WORKDIR` | `/var/lib/vz/template/cloud-images` | Diretório de trabalho para as imagens |
| `SSH_KEY_FILE` | `/root/.ssh/id_ed25519.pub` | Chave pública injetada via Cloud-Init |
| `ALLOW_RECREATE` | `0` | `1` para destruir e recriar VMIDs existentes |
| `ENABLE_PASSWORD_AUTH` | `0` | `1` para gerar e salvar senhas Cloud-Init |
| `APT_MIRROR_UBUNTU` | `http://sa-east-1.ec2.archive.ubuntu.com/ubuntu` | Mirror APT para Ubuntu |
| `NAMESERVERS` | `10.0.0.250 10.0.1.250` | DNS injetado via Cloud-Init |

### Exemplos de uso

```bash
# Execução padrão
bash prepare-cloud.sh

# Storage e bridge customizados
STORAGE=ceph-pool BRIDGE=vmbr1 bash prepare-cloud.sh

# Recriar templates existentes (⚠ destrói VMs com esses VMIDs)
ALLOW_RECREATE=1 bash prepare-cloud.sh

# Habilitar senha além de chave SSH
ENABLE_PASSWORD_AUTH=1 bash prepare-cloud.sh
```

### Adicionar ou remover imagens

Edite o array `IMAGES` no início de `prepare-cloud.sh`. O formato de cada entrada é:

```
"VMID|nome|ciuser|distro|url"
```

Exemplo:

```bash
IMAGES=(
  # "9000|ubuntu-22.04|ubuntu|ubuntu|https://cloud-images.ubuntu.com/jammy/current/jammy-server-cloudimg-amd64.img"
  "9001|ubuntu-24.04|ubuntu|ubuntu|https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img"
  "9005|debian-13|debian|debian|https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2"
)
```

---

## Etapa 3 — Provisionar VMs com Terraform

### Configurar credenciais

Crie o arquivo `terraform/terraform.tfvars` (não versionar):

```hcl
proxmox_endpoint  = "https://10.0.0.3:8006/api2/json"
proxmox_api_token = "terraform@pve!terraform=SEU-TOKEN-SECRET"
```

### Executar

```bash
cd terraform

terraform init
terraform plan
terraform apply
```

### Integração automática com Ansible

Após o `terraform apply`, o Terraform agora:

1. Gera automaticamente o inventário em `ansible/inventory.ini` com os IPs reportados pelo QEMU Guest Agent.
2. Executa o playbook `ansible/playbook.yml` via `local-exec`.

Variáveis de controle (em `terraform/variables.tf`):

- `run_ansible_after_apply` (padrão: `true`): habilita/desabilita o disparo automático.
- `ansible_playbook_command`: comando usado para executar o Ansible.
- `ansible_user`: usuário SSH remoto para as VMs.
- `ansible_ssh_private_key_file`: chave SSH usada pelo Ansible.
- `ansible_python_interpreter`: interpretador Python remoto.

Exemplo para desativar o Ansible automático em um apply específico:

```bash
terraform apply -var='run_ansible_after_apply=false'
```

### O que é provisionado

Cada VM é um clone do template correspondente, criado no nó `ps2`:

| VM | VMID | Template (VMID) | Distribuição |
|---|---|---|---|
| ubuntu2204 | 9100 | 9000 | Ubuntu 22.04 |
| ubuntu2404 | 9101 | 9001 | Ubuntu 24.04 |
| ubuntu2604 | 9102 | 9002 | Ubuntu 26.04 |
| debian11 | 9103 | 9003 | Debian 11 |
| debian12 | 9104 | 9004 | Debian 12 |
| debian13 | 9105 | 9005 | Debian 13 |

### Destruir

```bash
terraform destroy
```

---

## Segurança

| Item | Configuração neste projeto |
|---|---|
| Token Proxmox | `privsep=1` — token tem ACL própria, não herda tudo do usuário |
| Autenticação nas VMs | Somente chave SSH (senha desabilitada por padrão) |
| Arquivos sensíveis | Bloqueados pelo `.gitignore` |
| TLS do provider | `insecure = true` no momento — substituir por certificado válido em produção |
| Permissões de arquivos | `umask 077` nos scripts — arquivos criados com permissão 600 |

> [!CAUTION]
> Antes de usar em produção, configure um certificado TLS válido no Proxmox e altere `insecure = false` em `terraform/provider.tf`.

---

## Resolução de problemas

### Erro 403 ao aguardar interfaces de rede (QEMU agent)

```
error waiting for VM network interfaces: received an HTTP 403 response
Reason: Permission check failed (/vms/XXXX, VM.GuestAgent.Audit|VM.GuestAgent.Unrestricted)
```

**Causa:** o token da API não possui a permissão `VM.GuestAgent.Audit` ou a ACL do token não foi aplicada.

**Solução:** execute novamente o `prepare-terraform.sh` para atualizar a role e reaplicar as ACLs:

```bash
bash prepare-terraform.sh
```

---

### Template não encontrado ao clonar

**Causa:** o VMID do template não existe no nó de destino ou a Etapa 2 não foi concluída.

**Verificar:**

```bash
qm list | grep 900
qm config 9001
```

---

### Imagem corrompida ou download interrompido

O script valida que o arquivo existe e não está vazio. Para forçar novo download, remova o arquivo:

```bash
rm /var/lib/vz/template/cloud-images/noble-server-cloudimg-amd64.img
bash prepare-cloud.sh
```

---

### Reprocessar uma imagem já preparada

O marker de idempotência é baseado no SHA-256 da imagem. Se a imagem foi atualizada upstream, o script a reprocessa automaticamente. Para forçar manualmente:

```bash
rm /var/lib/vz/template/cloud-images/*.prepared.*
bash prepare-cloud.sh
```

---

### Recriar um template existente

```bash
ALLOW_RECREATE=1 bash prepare-cloud.sh
```

> [!WARNING]
> `ALLOW_RECREATE=1` destrói qualquer VM com o mesmo VMID, inclusive VMs que **não** são templates. Use com cuidado.
