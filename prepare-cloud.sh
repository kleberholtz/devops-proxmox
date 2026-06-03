#!/usr/bin/env bash

set -Eeuo pipefail
umask 077

# ---------------------------
# Configuracao principal
# ---------------------------
STORAGE="${STORAGE:-local-lvm}"
BRIDGE="${BRIDGE:-vmbr0}"
WORKDIR="${WORKDIR:-/var/lib/vz/template/cloud-images}"
LOCK_FILE="${LOCK_FILE:-/var/lock/proxmox-cloud-template-builder.lock}"
SSH_KEY_FILE="${SSH_KEY_FILE:-/root/.ssh/id_ed25519.pub}"

# Por padrao, nao destrua VMs existentes (idempotencia segura).
ALLOW_RECREATE="${ALLOW_RECREATE:-0}"

# Por padrao, usa apenas autenticacao por chave SSH.
ENABLE_PASSWORD_AUTH="${ENABLE_PASSWORD_AUTH:-0}"
PASSWORD_FILE="${PASSWORD_FILE:-/root/cloud-template-passwords.txt}"

APT_MIRROR_UBUNTU="${APT_MIRROR_UBUNTU:-http://sa-east-1.ec2.archive.ubuntu.com/ubuntu}"
NAMESERVERS="${NAMESERVERS:-10.0.0.250 10.0.1.250}"

# ---------------------------
# Inventario de imagens
# vmid|nome|ciuser|distro|url
# ---------------------------
IMAGES=(
    # "9000|ubuntu-22.04|ubuntu|ubuntu|https://cloud-images.ubuntu.com/jammy/current/jammy-server-cloudimg-amd64.img"
    "9001|ubuntu-24.04|ubuntu|ubuntu|https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img"
    "9002|ubuntu-26.04|ubuntu|ubuntu|https://cloud-images.ubuntu.com/releases/26.04/release/ubuntu-26.04-server-cloudimg-amd64.img"
    # "9003|debian-11|debian|debian|https://cloud.debian.org/images/cloud/bullseye/latest/debian-11-genericcloud-amd64.qcow2"
    # "9004|debian-12|debian|debian|https://cloud.debian.org/images/cloud/bookworm/latest/debian-12-genericcloud-amd64.qcow2"
    "9005|debian-13|debian|debian|https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2"
)

# ---------------------------
# Logging e utilitarios
# ---------------------------
log() {
    local level="$1"
    shift
    printf '%s level=%s msg="%s"\n' "$(date -Iseconds)" "$level" "$*"
}

die() {
    log "ERROR" "$*"
    exit 1
}

require_cmd() {
    local cmd="$1"
    command -v "$cmd" >/dev/null 2>&1 || die "Comando obrigatorio nao encontrado: $cmd"
}

generate_password() {
    openssl rand -base64 48 | tr -dc 'A-Za-z0-9!@#%^*_=+' | cut -c1-24
}

vm_exists() {
    qm status "$1" >/dev/null 2>&1
}

template_exists() {
    qm config "$1" 2>/dev/null | grep -q '^template: 1$'
}

prepare_lock() {
    exec 9>"$LOCK_FILE"
    if ! flock -n 9; then
        die "Outro processo do builder esta em execucao. Lock: $LOCK_FILE"
    fi
}

install_dependencies() {
    local packages=()
    dpkg -s wget >/dev/null 2>&1 || packages+=("wget")
    dpkg -s libguestfs-tools >/dev/null 2>&1 || packages+=("libguestfs-tools")
    dpkg -s openssl >/dev/null 2>&1 || packages+=("openssl")

    if [ "${#packages[@]}" -gt 0 ]; then
        log "INFO" "Instalando dependencias: ${packages[*]}"
        apt-get update
        apt-get install -y "${packages[@]}"
    fi
}

validate_runtime() {
    [ "$(id -u)" -eq 0 ] || die "Execute como root."

    require_cmd qm
    require_cmd pvesm
    require_cmd virt-customize
    require_cmd wget
    require_cmd flock
    require_cmd openssl
    require_cmd sha256sum

    pvesm status | awk '{print $1}' | grep -qx "$STORAGE" || die "Storage nao encontrado: $STORAGE"
    ip link show "$BRIDGE" >/dev/null 2>&1 || die "Bridge nao encontrada: $BRIDGE"

    [ -r "$SSH_KEY_FILE" ] || die "Arquivo de chave publica SSH nao encontrado: $SSH_KEY_FILE"
    grep -Eq '^ssh-(rsa|ed25519|ecdsa)' "$SSH_KEY_FILE" || die "Conteudo invalido em SSH_KEY_FILE: $SSH_KEY_FILE"

    mkdir -p "$WORKDIR"
    cd "$WORKDIR"
}

download_image() {
    local file="$1"
    local url="$2"

    if [ -s "$file" ]; then
        log "INFO" "Imagem ja existe: $file"
        return
    fi

    log "INFO" "Baixando imagem: $url"
    wget --https-only --retry-connrefused --waitretry=2 --read-timeout=20 --timeout=30 \
        --tries=5 --continue -O "$file" "$url"

    [ -s "$file" ] || die "Download incompleto para: $file"
}

prepare_image() {
    local file="$1"
    local distro="$2"

    local digest
    digest="$(sha256sum "$file" | awk '{print $1}')"
    local marker="${file}.${digest}.prepared.v2"

    if [ -f "$marker" ]; then
        log "INFO" "Imagem ja preparada: $file"
        return
    fi

    log "INFO" "Customizando imagem: $file"

    if [ "$distro" = "ubuntu" ]; then
        virt-customize \
            -a "$file" \
            --run-command "grep -rl 'archive.ubuntu.com' /etc/apt 2>/dev/null | xargs -r sed -i 's|http://archive.ubuntu.com/ubuntu|$APT_MIRROR_UBUNTU|g'" \
            --run-command "grep -rl 'archive.ubuntu.com' /etc/apt 2>/dev/null | xargs -r sed -i 's|https://archive.ubuntu.com/ubuntu|$APT_MIRROR_UBUNTU|g'" \
            --run-command "grep -rl 'security.ubuntu.com' /etc/apt 2>/dev/null | xargs -r sed -i 's|http://security.ubuntu.com/ubuntu|$APT_MIRROR_UBUNTU|g'" \
            --run-command "grep -rl 'security.ubuntu.com' /etc/apt 2>/dev/null | xargs -r sed -i 's|https://security.ubuntu.com/ubuntu|$APT_MIRROR_UBUNTU|g'" \
            --install qemu-guest-agent \
            --run-command "systemctl enable qemu-guest-agent || true"
    else
        virt-customize \
            -a "$file" \
            --install qemu-guest-agent \
            --run-command "systemctl enable qemu-guest-agent || true"
    fi

    touch "$marker"
}

create_password_file_if_enabled() {
    if [ "$ENABLE_PASSWORD_AUTH" = "1" ]; then
        : > "$PASSWORD_FILE"
        chmod 600 "$PASSWORD_FILE"
        {
            echo "Cloud Template Passwords"
            echo "Generated: $(date -Iseconds)"
            echo "=========================================================="
            echo
        } >> "$PASSWORD_FILE"
    fi
}

configure_vm_cloudinit() {
    local vmid="$1"
    local ciuser="$2"

    qm set "$vmid" \
        --ciuser "$ciuser" \
        --nameserver "$NAMESERVERS" \
        --ipconfig0 ip=dhcp,ip6=auto

    qm set "$vmid" --sshkeys "$SSH_KEY_FILE"

    if [ "$ENABLE_PASSWORD_AUTH" = "1" ]; then
        local password
        password="$(generate_password)"
        qm set "$vmid" --cipassword "$password"
        {
            echo "vmid=$vmid ciuser=$ciuser password=$password"
        } >> "$PASSWORD_FILE"
    fi
}

validate_template() {
    local vmid="$1"
    template_exists "$vmid" || die "VMID $vmid nao esta em modo template"
    qm config "$vmid" | grep -q '^agent: 1' || die "QEMU agent nao habilitado no VMID $vmid"
}

recreate_vm_if_allowed() {
    local vmid="$1"
    local name="$2"

    if ! vm_exists "$vmid"; then
        return
    fi

    if template_exists "$vmid"; then
        log "INFO" "Template ja existe para VMID $vmid ($name). Pulando."
        return 1
    fi

    if [ "$ALLOW_RECREATE" != "1" ]; then
        die "VMID $vmid ja existe e nao e template. Defina ALLOW_RECREATE=1 para destruir/recriar."
    fi

    log "WARN" "Recriando VMID existente: $vmid ($name)"
    qm stop "$vmid" --skiplock 1 >/dev/null 2>&1 || true
    qm destroy "$vmid" --purge
}

create_template() {
    local vmid="$1"
    local name="$2"
    local ciuser="$3"
    local file="$4"

    log "INFO" "Criando VM base: $name ($vmid)"

    qm create "$vmid" \
        --name "$name" \
        --ostype l26 \
        --machine q35 \
        --memory 512 \
        --cores 1 \
        --cpu host \
        --agent enabled=1,fstrim_cloned_disks=1 \
        --net0 virtio,bridge="$BRIDGE",firewall=1 \
        --scsihw virtio-scsi-single \
        --serial0 socket \
        --vga serial0 \
        --rng0 source=/dev/urandom

    log "INFO" "Importando disco para VMID $vmid"
    qm importdisk "$vmid" "$file" "$STORAGE"

    qm set "$vmid" --scsi0 "$STORAGE:vm-${vmid}-disk-0,discard=on,ssd=1,iothread=1"
    qm set "$vmid" --boot order=scsi0 --bootdisk scsi0
    qm set "$vmid" --ide2 "$STORAGE:cloudinit"
    qm resize "$vmid" scsi0 10G
    qm set "$vmid" --onboot 1 --tags "cloud-template;linux"

    configure_vm_cloudinit "$vmid" "$ciuser"

    log "INFO" "Convertendo para template: VMID $vmid"
    qm template "$vmid"
    validate_template "$vmid"
}

main() {
    prepare_lock
    install_dependencies
    validate_runtime
    create_password_file_if_enabled

    local row vmid name ciuser distro url file
    for row in "${IMAGES[@]}"; do
        IFS='|' read -r vmid name ciuser distro url <<< "$row"
        file="$(basename "$url")"

        log "INFO" "Processando nome=$name vmid=$vmid distro=$distro"

        if template_exists "$vmid"; then
            log "INFO" "Template ja existe para VMID $vmid. Pulando."
            continue
        fi

        download_image "$file" "$url"
        prepare_image "$file" "$distro"

        if ! recreate_vm_if_allowed "$vmid" "$name"; then
            continue
        fi

        create_template "$vmid" "$name" "$ciuser" "$file"
        log "INFO" "Template criado com sucesso nome=$name vmid=$vmid"
    done

    log "INFO" "Processo finalizado com sucesso"
    if [ "$ENABLE_PASSWORD_AUTH" = "1" ]; then
        log "INFO" "Arquivo de senhas: $PASSWORD_FILE"
    else
        log "INFO" "Password auth desabilitado (recomendado)."
    fi
}

main "$@"