locals {
  node = "ps2"

  templates = {
    ubuntu2204 = {
      vmid     = 9100
      template = 9000
    }

    ubuntu2404 = {
      vmid     = 9101
      template = 9001
    }

    ubuntu2604 = {
      vmid     = 9102
      template = 9002
    }

    debian11 = {
      vmid     = 9103
      template = 9003
    }

    debian12 = {
      vmid     = 9104
      template = 9004
    }

    debian13 = {
      vmid     = 9105
      template = 9005
    }
  }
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
    cores = 1
    type  = "host"
  }

  memory {
    dedicated = 1024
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

