# Proxmox Cloud Template Builder

Automação de criação de templates de VMs no Proxmox VE a partir de imagens oficiais Ubuntu e Debian com Cloud-Init, e provisionamento de VMs de teste via Terraform.

---

## Visão geral

```
devops-proxmox/
├── prepare-cloud.sh        # Cria os templates de VM no Proxmox
├── prepare-terraform.sh    # Cria o usuário, role e token da API para o Terraform
├── terraform-test/         # Código Terraform para provisionar VMs a partir dos templates
│   ├── main.tf
│   ├── provider.tf
│   ├── variables.tf
│   └── terraform.tfvars    # NÃO versionar (sensível)
└── .gitignore
```

---

## Pré-requisitos

| Requisito | Versão mínima |
|---|---|
| Proxmox VE | 8.x ou 9.x |
| Terraform | 1.8+ |
| Provider bpg/proxmox | ~> 0.84 |
| Bash | 5.x |
| libguestfs-tools | qualquer recente |

Os scripts devem ser executados **diretamente no nó Proxmox como root**.

---

## Etapa 1 — Configurar usuário e permissões para o Terraform

Execute **uma única vez** (ou sempre que precisar atualizar permissões):

```bash
bash prepare-terraform.sh
```

O script:
- Detecta automaticamente a versão do Proxmox (8 ou 9)
- Cria o usuário `terraform@pve` se não existir
- Cria/atualiza a role `Terraform` com o conjunto mínimo de privilégios necessários
- Aplica a ACL na raiz `/`
- Cria o API token `terraform@pve!terraform` com `privsep=1` (recomendado)
- Aplica ACL separada para o token (necessário com `privsep=1`)

> **Guarde o secret do token** exibido ao final. Ele é exibido apenas uma vez.

### Opções disponíveis

```
--env-file FILE        Carregar variáveis de um arquivo .env
--user USER@REALM      Usuário Proxmox (padrão: terraform@pve)
--token-name NAME      Nome do token (padrão: terraform)
--role-name NAME       Nome da role (padrão: Terraform)
--acl-path PATH        Caminho da ACL (padrão: /)
--endpoint URL         Endpoint da API para exibição no resumo
--privsep 0|1          Separação de privilégios do token (padrão: 1)
--rotate-token         Recriar o token se já existir
--non-interactive      Modo não interativo (para CI/CD)
--dry-run              Exibir ações sem aplicar alterações
-h, --help             Exibir ajuda
```

### Exemplo com arquivo .env

```bash
# terraform.env (não versionar)
TERRAFORM_USER=terraform@pve
TOKEN_NAME=terraform
ROLE_NAME=Terraform
PVE_ENDPOINT=https://10.0.0.3:8006/api2/json
PRIVSEP=1
```

```bash
bash prepare-terraform.sh --env-file terraform.env
```

---

## Etapa 2 — Criar os templates de VM

Execute **no nó Proxmox como root**:

```bash
bash prepare-cloud.sh
```

O script:
- Instala dependências automaticamente (`wget`, `libguestfs-tools`, `openssl`)
- Baixa as imagens cloud oficiais (Ubuntu e Debian)
- Customiza cada imagem com `virt-customize`:
  - Instala e habilita `qemu-guest-agent`
  - Redireciona mirrors APT para a região `sa-east-1` (Ubuntu)
- Cria cada VM com configurações otimizadas para Proxmox 8/9
- Converte cada VM em template
- Valida o estado do template ao final

O processo é **idempotente**: pode ser executado múltiplas vezes sem efeitos indesejados.

### Templates criados por padrão

| VMID | Distribuição | Usuário Cloud-Init |
|---|---|---|
| 9001 | Ubuntu 24.04 LTS | ubuntu |
| 9002 | Ubuntu 26.04 | ubuntu |
| 9005 | Debian 13 | debian |

> Para adicionar ou remover imagens, edite o array `IMAGES` no início do script.

### Variáveis de ambiente

| Variável | Padrão | Descrição |
|---|---|---|
| `STORAGE` | `local-lvm` | Storage do Proxmox para os discos |
| `BRIDGE` | `vmbr0` | Bridge de rede das VMs |
| `WORKDIR` | `/var/lib/vz/template/cloud-images` | Diretório local das imagens |
| `SSH_KEY_FILE` | `/root/.ssh/id_ed25519.pub` | Chave pública para Cloud-Init |
| `ALLOW_RECREATE` | `0` | `1` para destruir e recriar VMIDs existentes |
| `ENABLE_PASSWORD_AUTH` | `0` | `1` para gerar senhas Cloud-Init (não recomendado) |
| `APT_MIRROR_UBUNTU` | `http://sa-east-1.ec2...` | Mirror APT para Ubuntu |
| `NAMESERVERS` | `10.0.0.250 10.0.1.250` | Servidores DNS para Cloud-Init |

```bash
# Exemplo com variáveis customizadas
STORAGE=ceph-pool BRIDGE=vmbr1 bash prepare-cloud.sh
```

---

## Etapa 3 — Provisionar VMs com Terraform

### Configurar credenciais

Crie o arquivo `terraform-test/terraform.tfvars` (não versionar):

```hcl
proxmox_endpoint  = "https://10.0.0.3:8006/api2/json"
proxmox_api_token = "terraform@pve!terraform=SEU-TOKEN-SECRET"
```

### Executar

```bash
cd terraform-test

terraform init
terraform plan
terraform apply
```

### O que é provisionado

O arquivo `main.tf` clona os templates criados na Etapa 2 e cria VMs de teste no nó `ps2`:

| VMID | Nome | Template de origem |
|---|---|---|
| 9100 | ubuntu2204 | 9000 |
| 9101 | ubuntu2404 | 9001 |
| 9102 | ubuntu2604 | 9002 |
| 9103 | debian11 | 9003 |
| 9104 | debian12 | 9004 |
| 9105 | debian13 | 9005 |

Para destruir as VMs:

```bash
terraform destroy
```

---

## Segurança

- **Nunca versione** `terraform.tfvars`, `terraform.tfstate` ou qualquer arquivo com token/senha.
- O `.gitignore` já está configurado para bloquear esses arquivos.
- Use `privsep=1` no token do Terraform (padrão neste projeto).
- Em produção, substitua `insecure = true` no `provider.tf` por um certificado TLS válido.
- Autenticação por senha Cloud-Init está desabilitada por padrão; use apenas chave SSH.

---

## Fluxo completo

```
Nó Proxmox
│
├── 1. bash prepare-terraform.sh   → cria usuário + token da API
│
└── 2. bash prepare-cloud.sh       → cria templates (VMIDs 9000–9005)

Máquina local / CI
│
└── 3. terraform apply             → clona templates e sobe VMs de teste
```

---

## Resolução de problemas

**Erro 403 ao aguardar interfaces de rede (QEMU agent)**

```
error waiting for VM network interfaces: received an HTTP 403 response
Reason: Permission check failed (/vms/XXXX, VM.GuestAgent.Audit|VM.GuestAgent.Unrestricted)
```

Execute novamente o `prepare-terraform.sh` para aplicar a permissão `VM.GuestAgent.Audit` e a ACL do token:

```bash
bash prepare-terraform.sh
```

---

**Template não encontrado ao clonar**

Verifique se o VMID do template existe no nó de destino:

```bash
qm config 9001
```

---

**Imagem já preparada mas template não existe**

O marker de idempotência é baseado no SHA-256 da imagem. Se a imagem foi atualizada no servidor upstream, o script irá reprocessá-la automaticamente.

---

**Recriar um template existente**

```bash
ALLOW_RECREATE=1 bash prepare-cloud.sh
```
