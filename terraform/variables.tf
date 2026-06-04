variable "proxmox_endpoint" {
  type = string
}

variable "proxmox_api_token" {
  type      = string
  sensitive = true
}

variable "ansible_user" {
  type        = string
  description = "Usuario SSH usado pelo Ansible nas VMs provisionadas"
  default     = "debian"
}

variable "ansible_ssh_private_key_file" {
  type        = string
  description = "Caminho da chave privada SSH usada pelo Ansible"
  default     = "~/.ssh/id_ed25519"
}

variable "ansible_python_interpreter" {
  type        = string
  description = "Interpretador Python remoto para o Ansible"
  default     = "/usr/bin/python3"
}

variable "ansible_ssh_common_args" {
  type        = string
  description = "Argumentos SSH extras para conexao nao interativa do Ansible"
  default     = "-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o ConnectTimeout=5"
}

variable "run_ansible_after_apply" {
  type        = bool
  description = "Executa o ansible-playbook automaticamente apos criar/atualizar as VMs"
  default     = true
}

variable "ansible_playbook_command" {
  type        = string
  description = "Comando executado pelo Terraform para aplicar o playbook"
  default     = "ansible-playbook -i ../ansible/inventory.ini ../ansible/playbook.yml"
}

variable "ansible_apply_retry_count" {
  type        = number
  description = "Quantidade de tentativas para executar o playbook apos o provisionamento"
  default     = 10
}

variable "ansible_apply_retry_delay_seconds" {
  type        = number
  description = "Intervalo em segundos entre tentativas do playbook"
  default     = 15
}

