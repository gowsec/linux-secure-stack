#!/usr/bin/env bash
# =============================================================================
# lib.sh — Shared library for linux-secure-stack scripts
# Source this file: source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# =============================================================================
# shellcheck disable=SC2034

# Guard against double-sourcing
[[ -n "${_LIB_SH_LOADED:-}" ]] && return 0
readonly _LIB_SH_LOADED=1

# -----------------------------------------------------------------------------
# CONSTANTS & GLOBALS
# -----------------------------------------------------------------------------
readonly LIB_VERSION="1.0.0"
# SC2155: declare and assign separately
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; readonly SCRIPT_DIR
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)";               readonly REPO_ROOT
readonly LOG_DIR="${REPO_ROOT}/logs"
TIMESTAMP="$(date +%Y%m%d_%H%M%S)";                        readonly TIMESTAMP

# Log level constants (numeric, higher = more verbose)
readonly LOG_SILENT=0
readonly LOG_ERROR=1
readonly LOG_WARN=2
readonly LOG_INFO=3
readonly LOG_DEBUG=4

# Default log level (can be overridden by caller before sourcing or after)
LOG_LEVEL="${LOG_LEVEL:-${LOG_INFO}}"
LOG_FILE="${LOG_FILE:-}"          # Empty = console only
LOG_NO_COLOR="${LOG_NO_COLOR:-}"  # Non-empty = disable colors

# -----------------------------------------------------------------------------
# COLOR CODES
# -----------------------------------------------------------------------------
_lib_colors() {
    if [[ -z "${LOG_NO_COLOR}" ]] && [[ -t 2 ]]; then
        C_RESET=$'\e[0m'
        C_BOLD=$'\e[1m'
        C_DIM=$'\e[2m'
        C_RED=$'\e[0;31m'
        C_RED_B=$'\e[1;31m'
        C_YELLOW=$'\e[0;33m'
        C_GREEN=$'\e[0;32m'
        C_CYAN=$'\e[0;36m'
        C_BLUE=$'\e[0;34m'
        C_MAGENTA=$'\e[0;35m'
        C_WHITE=$'\e[1;37m'
    else
        C_RESET="" C_BOLD="" C_DIM="" C_RED="" C_RED_B=""
        C_YELLOW="" C_GREEN="" C_CYAN="" C_BLUE="" C_MAGENTA="" C_WHITE=""
    fi
}
_lib_colors

# -----------------------------------------------------------------------------
# LOGGING
# -----------------------------------------------------------------------------

# _log_write LEVEL TAG COLOR MESSAGE
_log_write() {
    local level="$1" tag="$2" color="$3"
    shift 3
    local msg="$*"
    local ts; ts="$(date '+%Y-%m-%d %H:%M:%S')"
    local caller_info=""

    # Include caller info at DEBUG level
    if (( LOG_LEVEL >= LOG_DEBUG )); then
        caller_info=" [${BASH_SOURCE[2]##*/}:${BASH_LINENO[1]}]"
    fi

    local formatted="${color}${C_BOLD}[${tag}]${C_RESET} ${C_DIM}${ts}${caller_info}${C_RESET} ${msg}"
    local plain="[${tag}] ${ts}${caller_info} ${msg}"

    # Write to stderr (console)
    if (( level <= LOG_LEVEL )); then
        echo -e "${formatted}" >&2
    fi

    # Write to log file (no color)
    if [[ -n "${LOG_FILE}" ]]; then
        mkdir -p "$(dirname "${LOG_FILE}")"
        echo "${plain}" >> "${LOG_FILE}"
    fi
}

log_debug() { _log_write "${LOG_DEBUG}" "DEBUG" "${C_DIM}"     "$@"; }
log_info()  { _log_write "${LOG_INFO}"  "INFO " "${C_CYAN}"    "$@"; }
log_ok()    { _log_write "${LOG_INFO}"  "OK   " "${C_GREEN}"   "$@"; }
log_warn()  { _log_write "${LOG_WARN}"  "WARN " "${C_YELLOW}"  "$@"; }
log_error() { _log_write "${LOG_ERROR}" "ERROR" "${C_RED_B}"   "$@"; }

# Convenience aliases
log()      { log_info  "$@"; }
warn()     { log_warn  "$@"; }
error()    { log_error "$@"; }
die()      { log_error "$@"; exit 1; }

# Section banner
log_section() {
    local title="$*"
    local line; line="$(printf '%0.s─' {1..60})"
    echo -e "\n${C_BOLD}${C_BLUE}${line}${C_RESET}" >&2
    echo -e "${C_BOLD}${C_WHITE}  ▶  ${title}${C_RESET}" >&2
    echo -e "${C_BOLD}${C_BLUE}${line}${C_RESET}\n" >&2
}

# Step indicator (for sequential steps)
_STEP_COUNTER=0
log_step() {
    (( _STEP_COUNTER++ )) || true
    echo -e "${C_MAGENTA}${C_BOLD}[Step ${_STEP_COUNTER}]${C_RESET} $*" >&2
}

# -----------------------------------------------------------------------------
# ASSERTION & GUARD HELPERS
# -----------------------------------------------------------------------------

# Abort if not running as root
require_root() {
    if [[ "${EUID}" -ne 0 ]]; then
        die "This script must be run as root (use sudo)."
    fi
}

# Abort if running as root (safety check for destructive ops)
require_non_root() {
    if [[ "${EUID}" -eq 0 ]]; then
        die "Do NOT run this script as root."
    fi
}

# Check required binaries exist
require_cmds() {
    local missing=()
    for cmd in "$@"; do
        command -v "${cmd}" &>/dev/null || missing+=("${cmd}")
    done
    if (( ${#missing[@]} > 0 )); then
        die "Missing required commands: ${missing[*]}"
    fi
}

# Check a variable is non-empty
require_var() {
    local var_name="$1"
    local var_val="${!var_name:-}"
    if [[ -z "${var_val}" ]]; then
        die "Required variable \$${var_name} is not set or empty."
    fi
}

# -----------------------------------------------------------------------------
# USER INTERACTION
# -----------------------------------------------------------------------------

# ask_yes_no PROMPT [default: y|n]  → returns 0 for yes, 1 for no
ask_yes_no() {
    local prompt="$1"
    local default="${2:-y}"
    local hint
    if [[ "${default,,}" == "y" ]]; then
        hint="[Y/n]"
    else
        hint="[y/N]"
    fi

    local answer
    read -r -p "${C_BOLD}${prompt} ${hint}: ${C_RESET}" answer
    answer="${answer:-${default}}"
    [[ "${answer,,}" == "y" ]]
}

# ask_input PROMPT VAR_NAME [default]
ask_input() {
    local prompt="$1"
    local var_name="$2"
    local default="${3:-}"
    local hint=""
    [[ -n "${default}" ]] && hint=" (default: ${default})"

    local answer
    read -r -p "${C_BOLD}${prompt}${hint}: ${C_RESET}" answer
    answer="${answer:-${default}}"
    printf -v "${var_name}" '%s' "${answer}"
}

# ask_secret PROMPT VAR_NAME  (no echo)
ask_secret() {
    local prompt="$1"
    local var_name="$2"
    local answer
    read -r -s -p "${C_BOLD}${prompt}: ${C_RESET}" answer
    echo >&2
    printf -v "${var_name}" '%s' "${answer}"
}

# -----------------------------------------------------------------------------
# OS / SYSTEM DETECTION
# -----------------------------------------------------------------------------
detect_os() {
    if [[ -f /etc/os-release ]]; then
        # shellcheck source=/dev/null
        source /etc/os-release
        OS_ID="${ID:-unknown}"
        OS_VERSION="${VERSION_ID:-unknown}"
        OS_NAME="${NAME:-unknown}"
    else
        OS_ID="unknown"; OS_VERSION="unknown"; OS_NAME="unknown"
    fi
}

is_ubuntu()  { [[ "${OS_ID:-}" == "ubuntu" ]]; }
is_debian()  { [[ "${OS_ID:-}" == "debian" ]]; }
is_centos()  { [[ "${OS_ID:-}" == "centos" ]]; }

# -----------------------------------------------------------------------------
# FILESYSTEM HELPERS
# -----------------------------------------------------------------------------

# Backup a file before modifying it
backup_file() {
    local file="$1"
    local backup="${file}.bak.${TIMESTAMP}"
    if [[ -f "${file}" ]]; then
        cp -a "${file}" "${backup}"
        log_info "Backed up: ${file} → ${backup}"
    fi
}

# Ensure a directory exists and optionally set owner/perms
ensure_dir() {
    local dir="$1"
    local mode="${2:-755}"
    local owner="${3:-}"
    mkdir -p "${dir}"
    chmod "${mode}" "${dir}"
    [[ -n "${owner}" ]] && chown "${owner}" "${dir}"
}

# Append a line to a file only if it doesn't already exist
append_once() {
    local line="$1"
    local file="$2"
    grep -qxF "${line}" "${file}" 2>/dev/null || echo "${line}" >> "${file}"
}

# Replace/insert a config key=value in a file (KEY=VALUE or KEY VALUE)
set_config_value() {
    local key="$1"
    local value="$2"
    local file="$3"
    local sep="${4:- }"   # default separator is space; use "=" for key=value

    if grep -qE "^${key}${sep}" "${file}" 2>/dev/null; then
        sed -i "s|^${key}${sep}.*|${key}${sep}${value}|" "${file}"
    else
        echo "${key}${sep}${value}" >> "${file}"
    fi
}

# -----------------------------------------------------------------------------
# PROCESS / SYSTEMD HELPERS
# -----------------------------------------------------------------------------
service_enable_start() {
    local svc="$1"
    systemctl enable --now "${svc}" && log_ok "Service enabled & started: ${svc}"
}

service_restart() {
    local svc="$1"
    systemctl restart "${svc}" && log_ok "Service restarted: ${svc}"
}

service_is_active() {
    systemctl is-active --quiet "$1"
}

# -----------------------------------------------------------------------------
# NETWORK HELPERS
# -----------------------------------------------------------------------------
wait_for_network() {
    local retries="${1:-12}"
    local interval="${2:-5}"
    local host="${3:-8.8.8.8}"
    log_info "Waiting for network connectivity..."
    local i
    for (( i=0; i<retries; i++ )); do
        ping -c1 -W2 "${host}" &>/dev/null && { log_ok "Network is up."; return 0; }
        sleep "${interval}"
    done
    die "No network after $((retries * interval))s."
}

# -----------------------------------------------------------------------------
# MISC UTILITIES
# -----------------------------------------------------------------------------

# Run a command and log success/failure
run_cmd() {
    log_debug "Running: $*"
    if "$@"; then
        log_debug "OK: $*"
    else
        local rc=$?
        log_error "Command failed (rc=${rc}): $*"
        return "${rc}"
    fi
}

# Spinner for long-running background jobs
# Usage: spinner_start "Installing..." & SPINNER_PID=$!  ... ; spinner_stop
spinner_start() {
    local msg="${1:-Working...}"
    local frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
    echo -n "${C_CYAN}${msg} ${C_RESET}" >&2
    while true; do
        for f in "${frames[@]}"; do
            printf '\r%s%s %s%s' "${C_CYAN}" "${msg}" "${f}" "${C_RESET}" >&2
            sleep 0.1
        done
    done
}

spinner_stop() {
    kill "${SPINNER_PID:-0}" 2>/dev/null || true
    wait "${SPINNER_PID:-0}" 2>/dev/null || true
    printf '\r%s\n' "                                        " >&2
}

# Human-readable elapsed time
elapsed() {
    local secs="$1"
    printf '%dm%02ds' $(( secs / 60 )) $(( secs % 60 ))
}

# Print a simple horizontal rule
hr() {
    local char="${1:--}"
    local width="${2:-60}"
    printf '%*s\n' "${width}" '' | tr ' ' "${char}" >&2
}
