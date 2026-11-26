#!/usr/bin/env bash
# =============================================================================
# menu.sh - Menu quản trị tương tác của linux-secure-stack (điểm vào bộ công cụ)
#
# Điều phối 5 công cụ bắt buộc của đề (mục 5.1): deploy, backup, restore,
# health-check, xoay vòng log. Mỗi công cụ chạy bằng TIẾN TRÌNH RIÊNG
# (bash <tool>.sh), nên một tool lỗi chỉ được báo mã thoát chứ không làm sập menu.
#
# Usage:  sudo ./menu.sh [OPTIONS]        (xem ./menu.sh --help)
# =============================================================================
set -Eeuo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
# shellcheck source=lib.sh
source "${SCRIPT_DIR}/lib.sh"

readonly MENU_TITLE="Linux Secure Stack - Admin Menu"
readonly MENU_VERSION="2.0.0"
readonly MENU_WIDTH=62

# Thư mục chứa các tool (mặc định: cùng thư mục với menu.sh)
TOOLS_DIR="${OPS_TOOLS_DIR:-${SCRIPT_DIR}}"
OPT_RUN_KEY=""            # -r KEY : chạy một mục rồi thoát (không tương tác)
MENU_NONINTERACTIVE=0

# -----------------------------------------------------------------------------
# DANH SÁCH MỤC MENU
# Định dạng: "PHÍM|NHÃN|HÀM_XỬ_LÝ|CẦN_ROOT"
# -----------------------------------------------------------------------------
declare -a MENU_ITEMS=(
    "1|Deploy Application & Config|menu_deploy|1"
    "2|Backup System (DB + Web)|menu_backup|1"
    "3|Restore System from Backup|menu_restore|1"
    "4|System Health Check|menu_health_check|0"
    "5|Rotate & Compress Logs|menu_logrotate|1"
    "6|Service & Port Status|menu_service_status|0"
    "7|Tailscale Status|menu_tailscale_status|0"
    "8|System Package Update|menu_system_update|1"
    "9|View Logs|menu_view_logs|0"
    "q|Quit|menu_quit|0"
)

# -----------------------------------------------------------------------------
# VẼ MENU  (độ rộng tính trên chữ thuần, màu chỉ bọc bên ngoài nên không lệch cột)
# -----------------------------------------------------------------------------
_menu_row_center() {   # VĂN_BẢN MÀU
    local text="${1:0:${MENU_WIDTH}}" color="${2:-}"
    local len="${#text}"
    local left=$(( (MENU_WIDTH - len) / 2 ))
    local right=$(( MENU_WIDTH - len - left ))
    printf '%s║%s%*s%s%s%s%*s%s║%s\n' \
        "${C_BOLD}${C_BLUE}" "${C_RESET}" \
        "${left}" "" "${color}" "${text}" "${C_RESET}" "${right}" "" \
        "${C_BOLD}${C_BLUE}" "${C_RESET}"
}

draw_menu() {
    if [[ -t 1 ]]; then clear 2>/dev/null || true; fi
    local line item key label func root badge
    printf -v line '%*s' "${MENU_WIDTH}" ''
    line="${line// /═}"

    printf '%s╔%s╗%s\n' "${C_BOLD}${C_BLUE}" "${line}" "${C_RESET}"
    _menu_row_center "${MENU_TITLE}" "${C_WHITE}${C_BOLD}"
    _menu_row_center "v${MENU_VERSION} | $(date '+%a, %d %b %Y %H:%M') | ${HOSTNAME%%.*}" "${C_DIM}"
    printf '%s╠%s╣%s\n' "${C_BOLD}${C_BLUE}" "${line}" "${C_RESET}"

    for item in "${MENU_ITEMS[@]}"; do
        IFS='|' read -r key label func root <<< "${item}"
        badge=""
        if [[ "${root}" == "1" ]]; then badge="[root]"; fi
        # 2 + 1 + 2 + 38 + 1 + 6 = 50 ký tự hiển thị; phần còn lại là khoảng trắng đệm
        printf '%s║%s  %s%s%s  %s%-38s%s %s%-6s%s%*s%s║%s\n' \
            "${C_BOLD}${C_BLUE}" "${C_RESET}" \
            "${C_CYAN}${C_BOLD}" "${key}" "${C_RESET}" \
            "${C_WHITE}" "${label}" "${C_RESET}" \
            "${C_RED}" "${badge}" "${C_RESET}" \
            $(( MENU_WIDTH - 50 )) "" \
            "${C_BOLD}${C_BLUE}" "${C_RESET}"
    done

    printf '%s╚%s╝%s\n\n' "${C_BOLD}${C_BLUE}" "${line}" "${C_RESET}"
    printf '%s%sEnter choice: %s' "${C_BOLD}" "${C_MAGENTA}" "${C_RESET}"
}

pause() {
    if (( MENU_NONINTERACTIVE )) || [[ ! -t 0 ]]; then return 0; fi
    printf '\n%sPress [Enter] to return to menu...%s' "${C_DIM}" "${C_RESET}" >&2
    read -r _ || true
}

# -----------------------------------------------------------------------------
# GỌI TOOL: bash <tool> [--dry-run] [args...]   -> trả mã thoát của tool
# -----------------------------------------------------------------------------
run_tool() {
    local IFS=' '                 # IFS toàn cục là $'\n\t' -> "$*" cần nối bằng dấu cách
    local tool="$1"; shift
    local path="${TOOLS_DIR}/${tool}" rc=0
    local -a pass=()
    if (( OPT_DRY_RUN )); then pass+=(--dry-run); fi
    if [[ ! -f "${path}" ]]; then
        log_error "Tool not found: ${path} (chưa được triển khai?)"
        return "${EX_PRECOND}"
    fi
    log_info "Running: ${tool} ${pass[*]:-} $*"
    bash "${path}" "${pass[@]}" "$@" || rc=$?
    if (( rc == 0 )); then
        log_ok "${tool} finished successfully."
    else
        log_error "${tool} exited with code ${rc}."
    fi
    return "${rc}"
}

# Mẫu chung cho mục menu chỉ việc chạy một tool
_menu_tool() {   # TIÊU_ĐỀ TOOL [ARGS...]
    local title="$1" tool="$2" rc=0
    shift 2
    log_section "${title}"
    run_tool "${tool}" "$@" || rc=$?
    pause
    return "${rc}"
}

# -----------------------------------------------------------------------------
# CÁC MỤC MENU
# (Lưu ý: handler được gọi trong ngữ cảnh `||` nên `set -e` KHÔNG có hiệu lực bên
#  trong chúng; vì vậy mọi lệnh có thể lỗi đều được kiểm tra rõ ràng bằng if/||.)
# -----------------------------------------------------------------------------
menu_deploy() {
    if (( MENU_NONINTERACTIVE )); then
        _menu_tool "Deploy Application & Config" deploy.sh --force
    else
        _menu_tool "Deploy Application & Config" deploy.sh
    fi
}
menu_backup()  { _menu_tool "Backup System (DB + Web)" backup.sh; }
menu_restore() { _menu_tool "Restore System from Backup" restore.sh; }

menu_health_check() {
    local rc=0
    log_section "System Health Check"
    if [[ -f "${TOOLS_DIR}/healthcheck.sh" ]]; then
        run_tool healthcheck.sh || rc=$?
    else
        log_warn "healthcheck.sh chưa có: dùng bộ kiểm tra tích hợp trong lib.sh."
        if load_config "${CONFIG_FILE}"; then
            health_run "" || rc=$?
        else
            log_error "Invalid configuration: ${CONFIG_FILE}"
            rc="${EX_PRECOND}"
        fi
    fi
    pause
    return "${rc}"
}

# Giao diện logrotate.sh: xoay log chỉ định hoặc toàn bộ /var/log/ops-toolkit
menu_logrotate() {
    local target="" keep="" post_cmd="" rc=0
    local -a extra_args=()
    log_section "Rotate & Compress Logs"
    if ! ask_input "Log file or directory to rotate" target "${LOG_DIR}"; then pause; return 1; fi
    if ! ask_input "Generations to keep" keep "7"; then pause; return 1; fi
    if [[ ! "${keep}" =~ ^[0-9]+$ ]] || (( keep < 1 )); then
        log_error "Invalid number of generations: '${keep}'"
        pause
        return "${EX_USAGE}"
    fi
    if ask_yes_no "Use --copytruncate (recommended for active daemon logs like Nginx/auditd)?" n; then
        extra_args+=(--copytruncate)
    else
        ask_input "Optional postrotate command (leave empty for none)" post_cmd "" || true
        if [[ -n "${post_cmd}" ]]; then
            extra_args+=(--postrotate "${post_cmd}")
        fi
    fi
    target="${target:-${LOG_DIR}}"
    if [[ -d "${target}" ]]; then
        run_tool logrotate.sh -k "${keep}" "${extra_args[@]}" -d "${target}" || rc=$?
    elif [[ -f "${target}" ]]; then
        run_tool logrotate.sh -k "${keep}" "${extra_args[@]}" "${target}" || rc=$?
    else
        log_error "Target path not found: ${target}"
        pause
        return "${EX_PRECOND}"
    fi
    pause
    return "${rc}"
}

menu_service_status() {
    local item
    local -a items
    log_section "Service & Port Status"
    load_config "${CONFIG_FILE}" || log_warn "Configuration problem: using what could be loaded."
    {
        local IFS=' '
        read -r -a items <<< "${CHECK_SERVICES}"
        for item in "${items[@]}"; do
            if service_is_active "${item}"; then
                printf '  %sactive  %s  service %s\n' "${C_GREEN}" "${C_RESET}" "${item}"
            else
                printf '  %sINACTIVE%s  service %s\n' "${C_RED_B}" "${C_RESET}" "${item}"
            fi
        done
        read -r -a items <<< "${CHECK_PORTS}"
        for item in "${items[@]}"; do
            if port_is_listening "${item}"; then
                printf '  %slistening%s port %s\n' "${C_GREEN}" "${C_RESET}" "${item}"
            else
                printf '  %sCLOSED   %s  port %s\n' "${C_RED_B}" "${C_RESET}" "${item}"
            fi
        done
    }
    if command -v systemctl &>/dev/null && ask_yes_no "List ALL running services?" n; then
        systemctl list-units --type=service --state=running --no-pager || true
    fi
    pause
    return 0
}

menu_tailscale_status() {
    log_section "Tailscale Status"
    if command -v tailscale &>/dev/null; then
        tailscale status || log_warn "tailscale status returned an error."
        tailscale ip -4 2>/dev/null || true
    else
        log_warn "tailscale is not installed."
    fi
    pause
    return 0
}

menu_system_update() {
    local rc=0
    log_section "System Package Update"
    if ! ask_yes_no "Run a full package update/upgrade?" n; then
        log_warn "Skipped."
        pause
        return 0
    fi
    if command -v apt-get &>/dev/null; then
        run_mut apt-get update || rc=$?
        if (( rc == 0 )); then run_mut apt-get upgrade -y || rc=$?; fi
    elif command -v dnf &>/dev/null; then
        run_mut dnf upgrade -y || rc=$?
    else
        log_error "No supported package manager found (apt-get/dnf)."
        rc="${EX_PRECOND}"
    fi
    if (( rc == 0 )); then log_ok "Packages updated."; fi
    pause
    return "${rc}"
}

menu_view_logs() {
    local f choice
    local -a files=()
    log_section "View Logs"
    shopt -s nullglob
    for f in "${LOG_DIR}"/*.log /var/log/syslog /var/log/auth.log /var/log/fail2ban.log \
             /var/log/ufw.log /var/log/nginx/access.log /var/log/nginx/error.log \
             /var/log/audit/audit.log; do
        if [[ -r "${f}" ]]; then files+=("${f}"); fi
    done
    shopt -u nullglob
    if (( ${#files[@]} == 0 )); then
        log_warn "No readable log files found."
        pause
        return 0
    fi
    local i
    for (( i = 0; i < ${#files[@]}; i++ )); do
        printf '  %s%2d%s  %s\n' "${C_CYAN}" $(( i + 1 )) "${C_RESET}" "${files[i]}"
    done
    printf '\n%sSelect log number (Enter = back): %s' "${C_BOLD}" "${C_RESET}"
    if ! read -r choice; then echo; return 0; fi
    choice="${choice//[[:space:]]/}"
    if [[ -z "${choice}" ]]; then return 0; fi
    if [[ ! "${choice}" =~ ^[0-9]+$ ]] || (( choice < 1 || choice > ${#files[@]} )); then
        log_warn "Invalid selection: '${choice}'"
        pause
        return "${EX_USAGE}"
    fi
    f="${files[choice-1]}"
    if [[ -t 1 ]] && command -v less &>/dev/null; then
        less -R +G "${f}" || true
    else
        tail -n 200 "${f}" || true
    fi
    pause
    return 0
}

menu_quit() {
    log_info "Goodbye."
    LIB_QUIET_EXIT=1
    exit "${EX_OK}"
}

# -----------------------------------------------------------------------------
# THAM SỐ DÒNG LỆNH
# -----------------------------------------------------------------------------
usage() {
    cat <<EOF
${MENU_TITLE} v${MENU_VERSION}

USAGE
    $(basename "$0") [OPTIONS]

OPTIONS
    -h, --help         Show this help message and exit
    -V, --version      Print version and exit
    -v, --verbose      Verbose / debug output
    -n, --dry-run      Pass --dry-run to every tool (no changes are made)
    -r, --run KEY      Run one menu item non-interactively, then exit
                       (KEY: 1 deploy, 2 backup, 3 restore, 4 health,
                        5 logrotate, 6 status, 7 tailscale, 8 update, 9 logs)

ENVIRONMENT
    OPS_TOOLS_DIR      Directory holding deploy.sh, backup.sh, ... (default: this directory)
    LOG_LEVEL / LOG_FILE / LOG_NO_COLOR   See lib.sh

EXIT CODES
    0 OK | 1 error | 2 bad usage | 3 precondition failed (e.g. root required)
    In --run mode the exit code is the one returned by the tool.
EOF
}

parse_args() {
    if ! expand_long_opts help=h version=V verbose=v dry-run=n run=r: -- "$@"; then
        usage >&2
        LIB_QUIET_EXIT=1
        exit "${EX_USAGE}"
    fi
    set -- "${EXPANDED_ARGS[@]}"

    local opt
    OPTIND=1
    while getopts ":hVvnr:" opt; do
        case "${opt}" in
            h) usage; LIB_QUIET_EXIT=1; exit "${EX_OK}" ;;
            V) echo "menu.sh v${MENU_VERSION} (lib ${LIB_VERSION})"; LIB_QUIET_EXIT=1; exit "${EX_OK}" ;;
            v) OPT_VERBOSE=1; LOG_LEVEL="${LOG_DEBUG}"; export LOG_LEVEL ;;
            n) OPT_DRY_RUN=1 ;;
            r) OPT_RUN_KEY="${OPTARG}" ;;
            :) log_error "Option -${OPTARG} requires an argument."; usage >&2; LIB_QUIET_EXIT=1; exit "${EX_USAGE}" ;;
            \?) log_error "Unknown option: -${OPTARG}"; usage >&2; LIB_QUIET_EXIT=1; exit "${EX_USAGE}" ;;
        esac
    done
}

# -----------------------------------------------------------------------------
# ĐIỀU PHỐI: tìm mục theo phím, kiểm tra root, gọi handler, trả mã thoát của nó
# -----------------------------------------------------------------------------
dispatch() {
    local choice="${1,,}" item key label func root rc=0
    for item in "${MENU_ITEMS[@]}"; do
        IFS='|' read -r key label func root <<< "${item}"
        if [[ "${key}" == "${choice}" ]]; then
            if [[ "${root}" == "1" ]] && (( EUID != 0 )); then
                log_error "Option '${key}' (${label}) requires root. Re-run with sudo."
                pause
                return "${EX_PRECOND}"
            fi
            if declare -F "${func}" >/dev/null; then
                "${func}" || rc=$?
                return "${rc}"
            fi
            log_error "Handler not implemented: ${func}"
            pause
            return "${EX_ERR}"
        fi
    done
    log_warn "Invalid choice: '${1}'. Please try again."
    if [[ -t 0 ]]; then sleep 1; fi
    return "${EX_USAGE}"
}

# -----------------------------------------------------------------------------
# VÒNG LẶP CHÍNH
# -----------------------------------------------------------------------------
main() {
    trap 'lib_on_err "$?" "${LINENO}" "${BASH_COMMAND}"' ERR
    trap 'lib_on_exit "$?"' EXIT
    trap 'lib_on_signal INT 2' INT
    trap 'lib_on_signal TERM 15' TERM

    parse_args "$@"

    # Chế độ không tương tác: menu.sh -r 4
    if [[ -n "${OPT_RUN_KEY}" ]]; then
        local rc=0
        MENU_NONINTERACTIVE=1
        dispatch "${OPT_RUN_KEY}" || rc=$?
        exit "${rc}"
    fi

    local choice
    while true; do
        draw_menu
        choice=""
        if ! read -r choice; then          # Ctrl-D / hết dữ liệu vào
            echo
            log_info "End of input: leaving menu."
            break
        fi
        choice="${choice//[[:space:]]/}"
        if [[ -z "${choice}" ]]; then continue; fi
        dispatch "${choice}" || true       # lỗi của một mục không làm sập menu
    done
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
