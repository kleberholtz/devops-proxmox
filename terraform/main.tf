locals {
  node = "ps2"

  templates = {
    sv1 = {
      vmid     = 110
      template = 9005
    }

    sv2 = {
      vmid     = 111
      template = 9005
    }
  }
}

locals {
  vm_ipv4_map = {
    for name, vm in proxmox_virtual_environment_vm.cloud_test :
    name => try(vm.ipv4_addresses[1][0], vm.ipv4_addresses[0][0])
  }

  ansible_inventory_lines = concat(
    ["[servers]"],
    [
      for name, ip in local.vm_ipv4_map :
      format(
        "%s ansible_host=%s ansible_user=%s ansible_python_interpreter=%s ansible_ssh_private_key_file=%s ansible_ssh_common_args='%s'",
        name,
        ip,
        var.ansible_user,
        var.ansible_python_interpreter,
        var.ansible_ssh_private_key_file,
        var.ansible_ssh_common_args
      )
    ]
  )
}

resource "proxmox_virtual_environment_vm" "cloud_test" {

  for_each = local.templates

  vm_id = each.value.vmid
  name  = each.key
  node_name = local.node

  clone {
    vm_id = each.value.template
  }

  started = true

  agent {
    enabled = true
  }

  cpu {
    cores = 2
    type  = "host"
  }

  memory {
    dedicated = 2048
  }

  network_device {
    bridge = "vmbr0"
  }

  initialization {

    ip_config {
      ipv4 {
        address = "dhcp"
      }

      ipv6 {
        address = "dhcp"
      }
    }
  }
}

resource "local_file" "ansible_inventory" {
  filename = "${path.module}/../ansible/inventory.ini"
  content  = join("\n", local.ansible_inventory_lines)

  depends_on = [proxmox_virtual_environment_vm.cloud_test]
}

resource "terraform_data" "run_ansible_after_vm_ready" {
  count = var.run_ansible_after_apply ? 1 : 0

  triggers_replace = [
    local_file.ansible_inventory.content_sha256,
    sha256(join("|", [for name, ip in local.vm_ipv4_map : "${name}:${ip}"]))
  ]

  provisioner "local-exec" {
    command = <<-EOT
      set -eu

      attempt=1
      max_attempts=${var.ansible_apply_retry_count}
      retry_delay=${var.ansible_apply_retry_delay_seconds}

      while [ "$attempt" -le "$max_attempts" ]; do
        echo "[terraform->ansible] tentativa $attempt/$max_attempts"
        if ${var.ansible_playbook_command}; then
          echo "[terraform->ansible] playbook concluido com sucesso"
          exit 0
        fi

        if [ "$attempt" -eq "$max_attempts" ]; then
          echo "[terraform->ansible] falha apos $max_attempts tentativas"
          exit 1
        fi

        echo "[terraform->ansible] aguardando ${var.ansible_apply_retry_delay_seconds}s para nova tentativa"
        sleep "$retry_delay"
        attempt=$((attempt + 1))
      done
    EOT
    working_dir = path.module
    environment = {
      ANSIBLE_HOST_KEY_CHECKING = "False"
      ANSIBLE_RETRY_FILES_ENABLED = "False"
    }
  }

  depends_on = [local_file.ansible_inventory]
}

