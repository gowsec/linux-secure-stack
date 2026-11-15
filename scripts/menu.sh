#!/usr/bin/env bash
# =============================================================================
# menu.sh — Interactive admin menu for linux-secure-stack
#
# Usage: sudo ./menu.sh
# =============================================================================
set -euo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
# shellcheck source=lib.sh
source "${SCRIPT_DIR}/lib.sh"

readonly MENU_TITLE="Linux Secure Stack — Admin Menu"
readonly MENU_VERSION="1.0.0"

# -----------------------------------------------------------------------------
# MENU ITEM REGISTRY
# Format: "KEY|LABEL|FUNCTION_NAME|REQUIRES_ROOT"
# -----------------------------------------------------------------------------
declare -a MENU_ITEMS=(
    "1|System Update & Upgrade         |menu_system_update    |1"
    "2|Configure SSH Hardening         |menu_ssh_harden       |1"
    "3|Setup UFW Firewall              |menu_ufw_setup        |1"
    "4|Configure Fail2ban              |menu_fail2ban_setup   |1"
    "5|Setup Auditd                    |menu_auditd_setup     |1"
    "6|Configure Nginx + SSL           |menu_nginx_setup      |1"
    "7|Tailscale VPN Status            |menu_tailscale_status |0"
    "8|View Logs                       |menu_view_logs        |0"
    "9|System Health Check             |menu_health_check     |0"
    "s|Show Running Services           |menu_show_services    |0"
    "q|Quit                            |menu_quit             |0"
)

# -----------------------------------------------------------------------------
# DRAW MENU
# -----------------------------------------------------------------------------
draw_menu() {
    clear
    local width=62
    local line; line="$(printf '═%.0s' $(seq 1 "${width}"))"

    echo -e "${C_BOLD}${C_BLUE}╔${line}╗${C_RESET}"
    printf "${C_BOLD}${C_BLUE}║${C_RESET}${C_WHITE}${C_BOLD}  %-${width}s${C_RESET}${C_BOLD}${C_BLUE}║${C_RESET}\n" \
           "$(center_text "${MENU_TITLE}" "${width}")"
    printf "${C_BOLD}${C_BLUE}║${C_RESET}${C_DIM}  %-${width}s${C_RESET}${C_BOLD}${C_BLUE}║${C_RESET}\n" \
           "$(center_text "v${MENU_VERSION}  |  $(date '+%A, %d %b %Y %H:%M')" "${width}")"
    echo -e "${C_BOLD}${C_BLUE}╠${line}╣${C_RESET}"

    local item key label
    for item in "${MENU_ITEMS[@]}"; do
        IFS='|' read -r key label _func _root <<< "${item}"
        local root_badge=""
        [[ "${_root}" == "1" ]] && root_badge="${C_RED}[root]${C_RESET}"
        printf "${C_BOLD}${C_BLUE}║${C_RESET}  ${C_CYAN}${C_BOLD}%s${C_RESET}  ${C_WHITE}%-38s${C_RESET} %-10b${C_BOLD}${C_BLUE}║${C_RESET}\n" \
               "${key}" "${label}" "${root_badge}"
    done

    echo -e "${C_BOLD}${C_BLUE}╚${line}╝${C_RESET}"
    echo
    printf '%s%s%s' "${C_BOLD}${C_MAGENTA}" "Enter choice: " "${C_RESET}"
}

# Center text within a given width
center_text() {
    local text="$1"
    local width="$2"
    local text_len="${#text}"
    local pad=$(( (width - text_len) / 2 ))
    printf '%*s%s%*s' "${pad}" '' "${text}" "$(( width - text_len - pad ))" ''
}

# -----------------------------------------------------------------------------
# PAUSE HELPER
# -----------------------------------------------------------------------------
pause() {
    echo
    read -r -p "${C_DIM}Press [Enter] to return to menu...${C_RESET}" _
}

# -----------------------------------------------------------------------------
# MENU HANDLERS  — replace stubs with real scripts / function calls
# -----------------------------------------------------------------------------

menu_system_update() {
    log_section "System Update & Upgrade"
    if (( OPT_DRY_RUN )); then
        log_warn "DRY-RUN: would run apt update && apt upgrade -y"
        pause; return
    fi
    ask_yes_no "Proceed with apt update && apt full-upgrade?" || { log_warn "Skipped."; pause; return; }
    apt update && apt full-upgrade -y
    log_ok "System updated."
    pause
}

menu_ssh_harden() {
    log_section "SSH Hardening"
    log_warn "TODO: call scripts/hardening/ssh-harden.sh"
    # run_cmd bash "${SCRIPT_DIR}/hardening/ssh-harden.sh"
    pause
}

menu_ufw_setup() {
    log_section "UFW Firewall Setup"
    log_warn "TODO: call scripts/hardening/ufw-setup.sh"
    pause
}

menu_fail2ban_setup() {
    log_section "Fail2ban Setup"
    log_warn "TODO: call scripts/hardening/fail2ban-setup.sh"
    pause
}

menu_auditd_setup() {
    log_section "Auditd Setup"
    log_warn "TODO: call scripts/hardening/auditd-setup.sh"
    pause
}

menu_nginx_setup() {
    log_section "Nginx + SSL"
    log_warn "TODO: call scripts/app/nginx-setup.sh"
    pause
}

menu_tailscale_status() {
    log_section "Tailscale VPN Status"
    if command -v tailscale &>/dev/null; then
        tailscale status
    else
        log_warn "tailscale not installed."
    fi
    pause
}

menu_view_logs() {
    log_section "View Logs"

    local log_choices=(
        "syslog      → /var/log/syslog"
        "auth        → /var/log/auth.log"
        "fail2ban    → /var/log/fail2ban.log"
        "ufw         → /var/log/ufw.log"
        "nginx       → /var/log/nginx/error.log"
        "audit       → /var/log/audit/audit.log"
        "back"
    )

    local PS3="${C_BOLD}Select log: ${C_RESET}"
    select choice in "${log_choices[@]}"; do
        [[ "${choice}" == "back" ]] && break
        local log_file
        log_file="$(echo "${choice}" | awk -F'→' '{print $2}' | tr -d ' ')"
        if [[ -f "${log_file}" ]]; then
            less -R "${log_file}"
        else
            log_warn "File not found: ${log_file}"
        fi
        break
    done
    pause
}

menu_show_services() {
    log_section "Running Services"
    systemctl list-units --type=service --state=running --no-pager
    pause
}

menu_health_check() {
    log_section "System Health Check"

    local w=30
    printf "${C_BOLD}%-${w}s${C_RESET} %s\n" "Hostname:"        "$(hostname -f)"
    printf "${C_BOLD}%-${w}s${C_RESET} %s\n" "Kernel:"          "$(uname -r)"
    printf "${C_BOLD}%-${w}s${C_RESET} %s\n" "Uptime:"          "$(uptime -p 2>/dev/null || uptime)"
    printf "${C_BOLD}%-${w}s${C_RESET} %s\n" "Load avg:"        "$(cut -d' ' -f1-3 /proc/loadavg)"
    printf "${C_BOLD}%-${w}s${C_RESET} %s\n" "Memory:"          "$(free -h | awk '/^Mem/{printf "%s used / %s total", $3, $2}')"
    printf "${C_BOLD}%-${w}s${C_RESET} %s\n" "Disk (/):"        "$(df -h / | awk 'NR==2{printf "%s used / %s total (%s)", $3, $2, $5}')"
    printf "${C_BOLD}%-${w}s${C_RESET} %s\n" "IP address:"      "$(hostname -I | awk '{print $1}')"

    echo
    printf "${C_BOLD}%-${w}s${C_RESET} " "SSH:"
    service_is_active sshd && echo "${C_GREEN}active${C_RESET}" || echo "${C_RED}inactive${C_RESET}"

    printf "${C_BOLD}%-${w}s${C_RESET} " "UFW:"
    if command -v ufw &>/dev/null; then
        ufw status | grep -q "Status: active" && echo "${C_GREEN}active${C_RESET}" || echo "${C_RED}inactive${C_RESET}"
    else
        echo "${C_DIM}not installed${C_RESET}"
    fi

    printf "${C_BOLD}%-${w}s${C_RESET} " "Fail2ban:"
    service_is_active fail2ban && echo "${C_GREEN}active${C_RESET}" || echo "${C_RED}inactive${C_RESET}"

    printf "${C_BOLD}%-${w}s${C_RESET} " "Nginx:"
    service_is_active nginx && echo "${C_GREEN}active${C_RESET}" || echo "${C_RED}inactive${C_RESET}"

    printf "${C_BOLD}%-${w}s${C_RESET} " "Tailscale:"
    service_is_active tailscaled && echo "${C_GREEN}active${C_RESET}" || echo "${C_DIM}inactive${C_RESET}"

    pause
}

menu_quit() {
    log_info "Goodbye."
    exit 0
}

# -----------------------------------------------------------------------------
# ARGUMENT PARSING
# -----------------------------------------------------------------------------
OPT_DRY_RUN=0

parse_args() {
    while getopts ":hnv" opt; do
        case "${opt}" in
            h) cat >&2 <<EOF
${MENU_TITLE} v${MENU_VERSION}

Usage: $(basename "$0") [-h] [-n] [-v]

  -h   Show this help
  -n   Dry-run mode (no changes)
  -v   Verbose / debug output
EOF
               exit 0 ;;
            n) OPT_DRY_RUN=1 ;;
            v) LOG_LEVEL="${LOG_DEBUG}"; export LOG_LEVEL ;;
            \?) log_error "Unknown option: -${OPTARG}"; exit 2 ;;
        esac
    done
}

# -----------------------------------------------------------------------------
# DISPATCH
# -----------------------------------------------------------------------------
dispatch() {
    local choice="$1"
    local item key func requires_root

    for item in "${MENU_ITEMS[@]}"; do
        IFS='|' read -r key _label func requires_root <<< "${item}"
        if [[ "${key}" == "${choice}" ]]; then
            if [[ "${requires_root}" == "1" ]] && [[ "${EUID}" -ne 0 ]]; then
                log_error "Option '${key}' requires root. Re-run with sudo."
                pause
                return
            fi
            # Strip leading/trailing whitespace from func name
            func="${func// /}"
            if declare -f "${func}" &>/dev/null; then
                "${func}"
            else
                log_error "Handler not implemented: ${func}"
                pause
            fi
            return
        fi
    done

    log_warn "Invalid choice: '${choice}'. Please try again."
    sleep 1
}

# -----------------------------------------------------------------------------
# MAIN LOOP
# -----------------------------------------------------------------------------
main() {
    parse_args "$@"

    while true; do
        draw_menu
        local choice
        read -r choice
        dispatch "${choice}"
    done
}

main "$@"
