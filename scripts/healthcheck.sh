#!/usr/bin/env bash
# =============================================================================
# healthcheck.sh — System & service health monitor for linux-secure-stack
#
# Usage: healthcheck.sh [-h] [-v] [-n] [-c CONFIG] [-m]
#
# Reads thresholds from /etc/ops-toolkit/ops.conf (or -c override).
# Exit codes: 0 healthy, 1 warning/degraded, 2 bad args, 3 missing prereq.
# =============================================================================
set -euo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "${SCRIPT_DIR}/lib.sh"

SCRIPT_NAME="$(basename "$0")"; readonly SCRIPT_NAME
readonly SCRIPT_VERSION="0.1.0"

# -----------------------------------------------------------------------------
# DEFAULTS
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

LOG_FILE="${LOG_FILE:-/var/log/ops-toolkit/healthcheck.log}"

# -----------------------------------------------------------------------------
# USAGE
# -----------------------------------------------------------------------------
usage() {
    cat >&2 <<EOF
${C_BOLD}${SCRIPT_NAME}${C_RESET} v${SCRIPT_VERSION} — System & service health monitor

${C_BOLD}USAGE${C_RESET}
    ${SCRIPT_NAME} [OPTIONS]

${C_BOLD}OPTIONS${C_RESET}
    -h            Show this help and exit
    -V            Print version and exit
    -v            Verbose output
    -n            Dry-run (check only, no mail)
    -c FILE       Config file (default: /etc/ops-toolkit/ops.conf)
    -m            Send alert email via msmtp on any failure

${C_BOLD}EXIT CODES${C_RESET}
    0   All checks passed
    1   One or more checks failed / degraded
    2   Bad arguments
    3   Missing prerequisite (config not found, etc.)
EOF
}

# -----------------------------------------------------------------------------
# ARG PARSING
# -----------------------------------------------------------------------------
parse_args() {
    # Expand long options → short
    local args=()
    for arg in "$@"; do
        case "${arg}" in
            --help)    args+=("-h") ;;
            --version) args+=("-V") ;;
            --verbose) args+=("-v") ;;
            --dry-run) args+=("-n") ;;
            --mail)    args+=("-m") ;;
            --config)  args+=("-c") ;;
            --*)       log_error "Unknown option: ${arg}"; usage; exit 2 ;;
            *)         args+=("${arg}") ;;
        esac
    done
    set -- "${args[@]}"

    while getopts ":hVvnc:m" opt; do
        case "${opt}" in
            h) usage; exit 0 ;;
            V) echo "${SCRIPT_NAME} v${SCRIPT_VERSION}"; exit 0 ;;
            v) OPT_VERBOSE=1; LOG_LEVEL="${LOG_DEBUG}"; export LOG_LEVEL; export OPT_VERBOSE ;;
            n) OPT_DRY_RUN=1 ;;
            c) OPT_CONFIG="${OPTARG}" ;;
            m) OPT_MAIL=1 ;;
            :) log_error "Option -${OPTARG} requires an argument."; usage; exit 2 ;;
           \?) log_error "Unknown option: -${OPTARG}"; usage; exit 2 ;;
        esac
    done
}

# -----------------------------------------------------------------------------
# LOAD CONFIG
# -----------------------------------------------------------------------------
load_config() {
    if [[ ! -f "${OPT_CONFIG}" ]]; then
        log_warn "Config not found: ${OPT_CONFIG} — using built-in defaults."
        log_warn "(BLOCKED: waiting for ops.conf from group)"
        return 0
    fi

    log_debug "Loading config: ${OPT_CONFIG}"

    local key value
    while IFS='=' read -r key value; do
        # Skip blank lines and comments
        [[ -z "${key}" || "${key}" =~ ^[[:space:]]*# ]] && continue
        key="${key// /}"
        value="${value// /}"
        case "${key}" in
            THRESHOLD_CPU)  THRESHOLD_CPU="${value}" ;;
            THRESHOLD_MEM)  THRESHOLD_MEM="${value}" ;;
            THRESHOLD_DISK) THRESHOLD_DISK="${value}" ;;
            ALERT_EMAIL)    ALERT_EMAIL="${value:-}" ;;
        esac
    done < "${OPT_CONFIG}"

    log_debug "Thresholds — CPU:${THRESHOLD_CPU}% MEM:${THRESHOLD_MEM}% DISK:${THRESHOLD_DISK}%"
}

# -----------------------------------------------------------------------------
# CHECK HELPERS — each returns 0=ok, 1=fail; prints its own status line
# -----------------------------------------------------------------------------
FAIL_COUNT=0
FAIL_MSGS=()

_pass() { log_ok  "  [PASS] $*"; }
_fail() { log_warn "  [FAIL] $*"; (( FAIL_COUNT++ )) || true; FAIL_MSGS+=("$*"); }

# CPU (1-min load vs nproc)
check_cpu() {
    local load nproc pct
    load="$(cut -d' ' -f1 /proc/loadavg)"
    nproc="$(nproc)"
    # bc-free integer math: multiply by 100, divide by nproc
    pct=$(( ${load%.*} * 100 / nproc ))

    if (( pct >= THRESHOLD_CPU )); then
        _fail "CPU load ${pct}% >= threshold ${THRESHOLD_CPU}% (load: ${load})"
    else
        _pass "CPU load ${pct}% < ${THRESHOLD_CPU}% (load: ${load})"
    fi
}

# Memory
check_mem() {
    local total used pct
    total="$(grep MemTotal /proc/meminfo | awk '{print $2}')"
    local available
    available="$(grep MemAvailable /proc/meminfo | awk '{print $2}')"
    used=$(( total - available ))
    pct=$(( used * 100 / total ))

    if (( pct >= THRESHOLD_MEM )); then
        _fail "Memory ${pct}% >= threshold ${THRESHOLD_MEM}% (${used}/${total} kB)"
    else
        _pass "Memory ${pct}% < ${THRESHOLD_MEM}%"
    fi
}

# Disk — check root by default, accept mount point arg
check_disk() {
    local mount="${1:-/}"
    local pct
    pct="$(df "${mount}" | awk 'NR==2 {gsub(/%/,"",$5); print $5}')"

    if (( pct >= THRESHOLD_DISK )); then
        _fail "Disk ${mount} ${pct}% >= threshold ${THRESHOLD_DISK}%"
    else
        _pass "Disk ${mount} ${pct}% < ${THRESHOLD_DISK}%"
    fi
}

# Systemd service active?
check_service() {
    local svc="$1"
    if systemctl is-active --quiet "${svc}" 2>/dev/null; then
        _pass "Service ${svc} is active"
    else
        _fail "Service ${svc} is NOT active"
    fi
}

# Port listening on expected address?
check_port() {
    local svc="$1" port="$2" bind="${3:-}"

    if [[ -z "${port}" ]]; then
        return 0  # no port check requested
    fi

    require_cmds ss

    local pattern
    if [[ -n "${bind}" ]]; then
        pattern="${bind}:${port}"
    else
        pattern=":${port}"
    fi

    if ss -lntp 2>/dev/null | grep -q "${pattern}"; then
        _pass "Port ${port} listening${bind:+ on ${bind}}"
    else
        _fail "Port ${port}${bind:+ on ${bind}} NOT listening (${svc} down?)"
    fi
}

# -----------------------------------------------------------------------------
# ALERT via msmtp
# -----------------------------------------------------------------------------
send_alert() {
    local subject="[lab-web01] healthcheck FAILED — ${FAIL_COUNT} issue(s)"
    local body
    body="$(printf '%s\n' "${FAIL_MSGS[@]}")"

    if [[ "${OPT_DRY_RUN}" -eq 1 ]]; then
        log_warn "DRY-RUN: would send alert email (${FAIL_COUNT} failures)"
        return 0
    fi

    local email="${ALERT_EMAIL:-}"
    if [[ -z "${email}" ]]; then
        log_warn "ALERT_EMAIL not set in ops.conf — skipping mail. (BLOCKED: waiting for group email config)"
        return 0
    fi

    if ! command -v msmtp &>/dev/null; then
        log_warn "msmtp not installed — skipping mail."
        return 0
    fi

    if msmtp "${email}" < <(printf 'To: %s\nSubject: %s\n\n%s\n' \
        "${email}" "${subject}" "${body}"); then
        log_ok "Alert email sent to ${email}"
    else
        log_error "Failed to send alert email"
    fi
}

# -----------------------------------------------------------------------------
# TRAP
# -----------------------------------------------------------------------------
_START_TIME="${SECONDS}"
cleanup() {
    local rc="$?"
    local secs=$(( SECONDS - _START_TIME ))
    if (( rc == 130 )); then
        echo >&2; log_warn "Interrupted."
    fi
    log_debug "Finished in $(elapsed "${secs}") (exit ${rc})"
}
trap 'cleanup' EXIT
trap 'exit 130' INT TERM

# -----------------------------------------------------------------------------
# MAIN
# -----------------------------------------------------------------------------
run() {
    log_section "Health Check — $(hostname -f 2>/dev/null || hostname)  $(date '+%Y-%m-%d %H:%M:%S')"
    load_config

    log_step "Resource thresholds"
    check_cpu
    check_mem
    check_disk "/"

    log_step "Services & ports"
    local svc port bind
    for entry in "${SERVICES[@]}"; do
        IFS=':' read -r svc port bind <<< "${entry}"
        check_service "${svc}"
        check_port    "${svc}" "${port}" "${bind:-}"
    done

    # Summary
    echo >&2
    if (( FAIL_COUNT == 0 )); then
        log_ok "All checks passed."
    else
        log_error "${FAIL_COUNT} check(s) failed:"
        for msg in "${FAIL_MSGS[@]}"; do
            log_error "  • ${msg}"
        done
        if (( OPT_MAIL == 1 )); then
            send_alert
        fi
        return 1
    fi
}

main() {
    parse_args "$@"
    run
}

[[ "${BASH_SOURCE[0]}" == "$0" ]] && main "$@"
