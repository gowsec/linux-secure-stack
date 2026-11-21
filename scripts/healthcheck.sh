#!/usr/bin/env bash
# =============================================================================
# healthcheck.sh - Giám sát tài nguyên, dịch vụ và cổng cho linux-secure-stack
#
# Cách dùng:
#   sudo ./healthcheck.sh [OPTIONS]
#
# Đọc ngưỡng và danh sách dịch vụ từ /etc/ops-toolkit/ops.conf (hoặc -c FILE).
# Mặc định gửi cảnh báo qua msmtp (dự phòng mail) nếu phát hiện bất thường;
# dùng --no-alert để chỉ kiểm tra và ghi log mà không gửi email.
#
# Mã thoát: 0 khỏe | 1 có cảnh báo/lỗi | 2 sai tham số | 3 thiếu điều kiện | 130/143 tín hiệu
# =============================================================================
set -Eeuo pipefail
IFS=$'\n\t'

# -----------------------------------------------------------------------------
# NẠP THƯ VIỆN
# -----------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
# shellcheck source=lib.sh
source "${SCRIPT_DIR}/lib.sh"

# -----------------------------------------------------------------------------
# THÔNG TIN SCRIPT & GIÁ TRỊ MẶC ĐỊNH
# -----------------------------------------------------------------------------
# shellcheck disable=SC2034
# shellcheck disable=SC2034
OPT_VERBOSE=0
OPT_MAIL=0
OPT_DRY_RUN=0
OPT_CONFIG="/etc/ops-toolkit/ops.conf"

# Built-in fallbacks (overridden by ops.conf) — from contract.md §9
THRESHOLD_CPU=90
THRESHOLD_MEM=85
THRESHOLD_DISK=80

# Services and ports to check — from contract.md §9
# Format: "service_name:port:bind_addr"  — port/bind empty = skip port check
SERVICES=(
    "sshd:22:"
    "nginx:80:"
    "nginx:443:"
    "labapp:8000:127.0.0.1"
    "postgresql:5432:127.0.0.1"
)
SCRIPT_NAME="$(basename "$0")"; readonly SCRIPT_NAME
readonly SCRIPT_VERSION="2.0.0"
readonly SCRIPT_DESC="Monitor CPU, RAM, disk, services, ports, and HTTP health"

OPT_NO_ALERT=0
POSITIONAL_ARGS=()

# -----------------------------------------------------------------------------
# TRỢ GIÚP
# -----------------------------------------------------------------------------
usage() {
    cat <<EOF
${SCRIPT_NAME} v${SCRIPT_VERSION} - ${SCRIPT_DESC}

USAGE
    ${SCRIPT_NAME} [OPTIONS]

OPTIONS
    -h, --help            Show this help message and exit
    -V, --version         Print version and exit
    -v, --verbose         Verbose / debug output
    -q, --quiet           Only print errors on the console (log file unaffected)
    -n, --dry-run         Simulate checks without sending alert emails
    -m, --mail            Explicitly enable alert email on failure (default: enabled)
        --no-alert        Do not send alert email even if checks fail
    -c, --config FILE     Config file (default: ${CONFIG_FILE})

ENVIRONMENT
    LOG_LEVEL             0=silent 1=error 2=warn 3=info (default) 4=debug
    LOG_FILE              Log file (default: /var/log/ops-toolkit/healthcheck.log)
    LOG_NO_COLOR / NO_COLOR   Disable colours

EXAMPLES
    sudo ${SCRIPT_NAME}
    sudo ${SCRIPT_NAME} --no-alert -v
    sudo ${SCRIPT_NAME} --dry-run
    sudo ${SCRIPT_NAME} -c /etc/ops-toolkit/ops.conf

EXIT CODES
    0   All checks passed (healthy)
    1   One or more checks failed (degraded / unhealthy)
    2   Bad usage / invalid arguments
    3   Precondition failed (missing required command, invalid config, lock held)
    130 Interrupted (Ctrl-C)
    143 Terminated (SIGTERM)
EOF
}

die_usage() {
    log_error "$*"
    usage >&2
    LIB_QUIET_EXIT=1
    exit "${EX_USAGE}"
}

# -----------------------------------------------------------------------------
# PARSE THAM SỐ
# -----------------------------------------------------------------------------
parse_args() {
    if ! expand_long_opts \
        help=h version=V verbose=v quiet=q dry-run=n mail=m no-alert=A config=c: \
        -- "$@"; then
        usage >&2
        LIB_QUIET_EXIT=1
        exit "${EX_USAGE}"
    fi
    set -- "${EXPANDED_ARGS[@]}"

    local opt
    OPTIND=1
    while getopts ":hVvqnmAc:" opt; do
        case "${opt}" in
            h) usage; LIB_QUIET_EXIT=1; exit "${EX_OK}" ;;
            V) echo "${SCRIPT_NAME} v${SCRIPT_VERSION} (lib ${LIB_VERSION})"; LIB_QUIET_EXIT=1; exit "${EX_OK}" ;;
            v) OPT_VERBOSE=1; LOG_LEVEL="${LOG_DEBUG}"; export LOG_LEVEL ;;
            q) LOG_LEVEL="${LOG_ERROR}"; export LOG_LEVEL ;;
            n) OPT_DRY_RUN=1 ;;
            m) OPT_NO_ALERT=0 ;;
            A) OPT_NO_ALERT=1 ;;
            c) CONFIG_FILE="${OPTARG}" ;;
            :) die_usage "Option -${OPTARG} requires an argument." ;;
            \?) die_usage "Unknown option: -${OPTARG}" ;;
        esac
    done
    shift $(( OPTIND - 1 ))
    POSITIONAL_ARGS=("$@")

    if (( ${#POSITIONAL_ARGS[@]} > 0 )); then
        die_usage "Unexpected positional argument: '${POSITIONAL_ARGS[0]}'"
    fi
}

# -----------------------------------------------------------------------------
# KIỂM TRA ĐIỀU KIỆN TRƯỚC KHI CHẠY
# -----------------------------------------------------------------------------
validate() {
    load_config || die "${EX_PRECOND}" "Invalid configuration (${CONFIG_FILE})."
    require_cmds awk df ss systemctl
    acquire_lock "healthcheck"
}

# -----------------------------------------------------------------------------
# LOGIC CHÍNH
# -----------------------------------------------------------------------------
run() {
    local host_label rc=0
    host_label="$(hostname -f 2>/dev/null || hostname)"

    log_section "Health Check - ${host_label} ($(date '+%Y-%m-%d %H:%M:%S'))"

    if (( OPT_DRY_RUN )); then
        log_warn "DRY-RUN mode: alert emails will be simulated only."
    fi

    log_debug "Thresholds: CPU=${CPU_THRESHOLD}%, RAM=${RAM_THRESHOLD}%, Disk=${DISK_THRESHOLD}%"
    log_debug "Targets: services=[${CHECK_SERVICES}], ports=[${CHECK_PORTS}], url=[${HEALTH_URL}]"

    # Dùng hàm health_run dùng chung trong lib.sh (đo CPU/RAM/Disk, check service/port/HTTP,
    # in bảng kết quả và tự gọi send_alert khi có lỗi). Bọc `|| rc=$?` để trạng thái degraded
    # trả về exit code 1 sạch sẽ mà không kích hoạt nhầm trap ERR.
    if (( OPT_NO_ALERT )); then
        health_run --no-alert || rc=$?
    else
        health_run || rc=$?
    fi

    return "${rc}"
}

# -----------------------------------------------------------------------------
# ĐIỂM VÀO
# -----------------------------------------------------------------------------
main() {
    trap 'lib_on_err "$?" "${LINENO}" "${BASH_COMMAND}"' ERR
    trap 'lib_on_exit "$?"' EXIT
    trap 'lib_on_signal INT 2' INT
    trap 'lib_on_signal TERM 15' TERM

    parse_args "$@"
    validate
    run
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi