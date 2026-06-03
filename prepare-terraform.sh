#!/usr/bin/env bash

set -Eeuo pipefail
umask 077

# ================================
# Proxmox Terraform RBAC bootstrap
# Compatible with Proxmox VE 8/9
# ================================

SCRIPT_NAME="$(basename "$0")"
LOCK_FILE="/var/lock/${SCRIPT_NAME}.lock"

TERRAFORM_USER="terraform@pve"
TOKEN_NAME="terraform"
ROLE_NAME="Terraform"
ACL_PATH="/"
PVE_ENDPOINT="https://SEU-PROXMOX:8006/api2/json"
PRIVSEP="1"

ENV_FILE=""
NON_INTERACTIVE="0"
ROTATE_TOKEN="0"
DRY_RUN="0"

if [ -t 1 ]; then
    C_RESET='\033[0m'
    C_RED='\033[31m'
    C_GREEN='\033[32m'
    C_YELLOW='\033[33m'
    C_BLUE='\033[34m'
else
    C_RESET=''
    C_RED=''
    C_GREEN=''
    C_YELLOW=''
    C_BLUE=''
fi

log() {
    local level="$1"
    shift
    local color=""
    case "$level" in
        INFO) color="$C_BLUE" ;;
        OK) color="$C_GREEN" ;;
        WARN) color="$C_YELLOW" ;;
        ERROR) color="$C_RED" ;;
    esac
    printf '%b%s [%s] %s%b\n' "$color" "$(date -Iseconds)" "$level" "$*" "$C_RESET"
}

die() {
    log ERROR "$*"
    exit 1
}

run_cmd() {
    if [ "$DRY_RUN" = "1" ]; then
        log INFO "DRY-RUN: $*"
        return 0
    fi
    "$@"
}

usage() {
    cat <<USAGE
Usage: $SCRIPT_NAME [options]

Options:
    --env-file FILE            Load variables from FILE (.env format)
    --user USER@REALM          Proxmox user (default: $TERRAFORM_USER)
    --token-name NAME          API token name (default: $TOKEN_NAME)
    --role-name NAME           Role name (default: $ROLE_NAME)
    --acl-path PATH            ACL path (default: $ACL_PATH)
    --endpoint URL             Proxmox API endpoint for summary output
    --privsep 0|1              Token privilege separation (default: $PRIVSEP)
    --rotate-token             Recreate token if it already exists
    --non-interactive          Fail instead of prompting in interactive steps
    --dry-run                  Print actions without applying changes
    -h, --help                 Show this help

Env vars accepted:
    TERRAFORM_USER, TOKEN_NAME, ROLE_NAME, ACL_PATH, PVE_ENDPOINT,
    PRIVSEP, ROTATE_TOKEN, NON_INTERACTIVE, DRY_RUN
USAGE
}

require_cmd() {
    local cmd="$1"
    command -v "$cmd" >/dev/null 2>&1 || die "Missing required command: $cmd"
}

load_env_file() {
    local file="$1"
    [ -f "$file" ] || die "Env file not found: $file"
    set -a
    # shellcheck disable=SC1090
    . "$file"
    set +a
}

parse_args() {
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --env-file)
                [ "$#" -ge 2 ] || die "Missing value for --env-file"
                ENV_FILE="$2"
                shift 2
                ;;
            --user)
                [ "$#" -ge 2 ] || die "Missing value for --user"
                TERRAFORM_USER="$2"
                shift 2
                ;;
            --token-name)
                [ "$#" -ge 2 ] || die "Missing value for --token-name"
                TOKEN_NAME="$2"
                shift 2
                ;;
            --role-name)
                [ "$#" -ge 2 ] || die "Missing value for --role-name"
                ROLE_NAME="$2"
                shift 2
                ;;
            --acl-path)
                [ "$#" -ge 2 ] || die "Missing value for --acl-path"
                ACL_PATH="$2"
                shift 2
                ;;
            --endpoint)
                [ "$#" -ge 2 ] || die "Missing value for --endpoint"
                PVE_ENDPOINT="$2"
                shift 2
                ;;
            --privsep)
                [ "$#" -ge 2 ] || die "Missing value for --privsep"
                PRIVSEP="$2"
                shift 2
                ;;
            --rotate-token)
                ROTATE_TOKEN="1"
                shift
                ;;
            --non-interactive)
                NON_INTERACTIVE="1"
                shift
                ;;
            --dry-run)
                DRY_RUN="1"
                shift
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *)
                die "Unknown option: $1"
                ;;
        esac
    done
}

validate_inputs() {
    [ "$(id -u)" -eq 0 ] || die "This script must run as root"
    [[ "$TERRAFORM_USER" =~ ^[^@[:space:]]+@[^@[:space:]]+$ ]] || die "Invalid user format: $TERRAFORM_USER"
    [[ "$TOKEN_NAME" =~ ^[a-zA-Z0-9._-]+$ ]] || die "Invalid token name: $TOKEN_NAME"
    [[ "$ROLE_NAME" =~ ^[a-zA-Z0-9._-]+$ ]] || die "Invalid role name: $ROLE_NAME"
    [[ "$PRIVSEP" =~ ^[01]$ ]] || die "--privsep must be 0 or 1"
}

prepare_lock() {
    exec 9>"$LOCK_FILE"
    flock -n 9 || die "Another execution is in progress: $LOCK_FILE"
}

detect_pve_major() {
    local line
    line="$(pveversion 2>/dev/null | head -n1 || true)"
    [[ "$line" =~ pve-manager/([0-9]+) ]] || die "Could not detect Proxmox version from: $line"
    printf '%s' "${BASH_REMATCH[1]}"
}

build_privs() {
    local pve_major="$1"
    local -a privs=(
        Datastore.AllocateSpace
        Datastore.AllocateTemplate
        Datastore.Audit
        Pool.Allocate
        SDN.Use
        Sys.Audit
        VM.Allocate
        VM.Audit
        VM.Clone
        VM.Config.CDROM
        VM.Config.Cloudinit
        VM.Config.CPU
        VM.Config.Disk
        VM.Config.HWType
        VM.Config.Memory
        VM.Config.Network
        VM.Config.Options
        VM.GuestAgent.Audit
        VM.Migrate
        VM.PowerMgmt
    )

    # Keep optional permissions behind compatibility checks and explicit rationale.
    if [ "$pve_major" -ge 9 ]; then
        privs+=(Pool.Audit)
        privs+=(Sys.Console)
        privs+=(Sys.Modify)
    else
        privs+=(Sys.Console)
        privs+=(Sys.Modify)
        privs+=(VM.Monitor)
    fi

    printf '%s\n' "${privs[@]}" | sort -u | tr '\n' ' ' | sed 's/[[:space:]]*$//'
}

user_exists() {
    pveum user list | awk '{print $1}' | grep -qx -- "$1"
}

role_exists() {
    pveum role list | awk '{print $1}' | grep -qx -- "$1"
}

token_exists() {
    local user="$1"
    local token="$2"
    pveum user token list "$user" | awk '{print $1}' | grep -qx -- "$token"
}

ensure_user() {
    if user_exists "$TERRAFORM_USER"; then
        log OK "User already exists: $TERRAFORM_USER"
    else
        run_cmd pveum user add "$TERRAFORM_USER"
        log OK "User created: $TERRAFORM_USER"
    fi
}

ensure_role() {
    local privs="$1"
    if role_exists "$ROLE_NAME"; then
        run_cmd pveum role modify "$ROLE_NAME" -privs "$privs"
        log OK "Role updated: $ROLE_NAME"
    else
        run_cmd pveum role add "$ROLE_NAME" -privs "$privs"
        log OK "Role created: $ROLE_NAME"
    fi
}

ensure_acl() {
    run_cmd pveum acl modify "$ACL_PATH" -user "$TERRAFORM_USER" -role "$ROLE_NAME"
    log OK "User ACL applied: path=$ACL_PATH user=$TERRAFORM_USER role=$ROLE_NAME"
}

ensure_token_acl_when_privsep() {
    if [ "$PRIVSEP" = "1" ]; then
        run_cmd pveum acl modify "$ACL_PATH" -token "${TERRAFORM_USER}!${TOKEN_NAME}" -role "$ROLE_NAME"
        log OK "Token ACL applied (privsep=1): ${TERRAFORM_USER}!${TOKEN_NAME}"
    fi
}

ensure_token() {
    if token_exists "$TERRAFORM_USER" "$TOKEN_NAME"; then
        if [ "$ROTATE_TOKEN" = "1" ]; then
            run_cmd pveum user token delete "$TERRAFORM_USER" "$TOKEN_NAME"
            log WARN "Token deleted for rotation: ${TERRAFORM_USER}!${TOKEN_NAME}"
        else
            log OK "Token already exists: ${TERRAFORM_USER}!${TOKEN_NAME}"
            if [ "$NON_INTERACTIVE" = "0" ] && [ "$DRY_RUN" = "0" ]; then
                log INFO "Use --rotate-token to recreate and print a new secret"
            fi
            return
        fi
    fi

    log WARN "A new token secret will be displayed once. Store it in a secret manager."
    run_cmd pveum user token add "$TERRAFORM_USER" "$TOKEN_NAME" --privsep "$PRIVSEP"
}

print_summary() {
    cat <<EOF

=================================================
SUMMARY
=================================================
User      : $TERRAFORM_USER
Role      : $ROLE_NAME
Token     : $TOKEN_NAME
ACL path  : $ACL_PATH
Privsep   : $PRIVSEP
Endpoint  : $PVE_ENDPOINT

Terraform provider example:

provider "proxmox" {
    endpoint  = "$PVE_ENDPOINT"
    api_token = "${TERRAFORM_USER}!${TOKEN_NAME}=TOKEN_SECRET"

    # Recommended for production with valid TLS certificates:
    insecure  = false
}

EOF
}

main() {
    require_cmd pveversion
    require_cmd pveum
    require_cmd awk
    require_cmd grep
    require_cmd sed
    require_cmd flock

    # Pre-parse only --env-file so configuration can be loaded before full CLI parsing.
    local -a argv=("$@")
    local i=0
    while [ "$i" -lt "${#argv[@]}" ]; do
        if [ "${argv[$i]}" = "--env-file" ]; then
            [ $((i + 1)) -lt "${#argv[@]}" ] || die "Missing value for --env-file"
            ENV_FILE="${argv[$((i + 1))]}"
            break
        fi
        i=$((i + 1))
    done

    if [ -n "$ENV_FILE" ]; then
        load_env_file "$ENV_FILE"
    fi

    TERRAFORM_USER="${TERRAFORM_USER:-terraform@pve}"
    TOKEN_NAME="${TOKEN_NAME:-terraform}"
    ROLE_NAME="${ROLE_NAME:-Terraform}"
    ACL_PATH="${ACL_PATH:-/}"
    PVE_ENDPOINT="${PVE_ENDPOINT:-https://SEU-PROXMOX:8006/api2/json}"
    PRIVSEP="${PRIVSEP:-1}"
    ROTATE_TOKEN="${ROTATE_TOKEN:-0}"
    NON_INTERACTIVE="${NON_INTERACTIVE:-0}"
    DRY_RUN="${DRY_RUN:-0}"

    # CLI has highest priority and overrides defaults/.env values.
    parse_args "$@"

    validate_inputs
    prepare_lock

    local pve_major
    pve_major="$(detect_pve_major)"
    log INFO "Detected Proxmox VE major version: $pve_major"

    local privs
    privs="$(build_privs "$pve_major")"
    log INFO "Applying role privileges: $privs"

    ensure_user
    ensure_role "$privs"
    ensure_acl
    ensure_token
    ensure_token_acl_when_privsep

    if [ "$PRIVSEP" = "0" ]; then
        log WARN "privsep=0 grants token full user privileges and is less secure"
    fi

    print_summary
}

main "$@"