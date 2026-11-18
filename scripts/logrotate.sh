#!/usr/bin/env bash
# =============================================================================
# logrotate.sh — Log rotation for ops-toolkit logs
#
# Usage: logrotate.sh [-h] [-v] [-n] [-d DIR] [-k KEEP] [-z]
#
# Rotates logs in /var/log/ops-toolkit/ (or -d DIR) by renaming the current
# log file to <name>.YYYYMMDD_HHMMSS.log, then compressing old rotated files.
# Prunes files beyond the retention count.
#
# Exit codes: 0 success, 1 error, 2 bad args, 3 missing prereq.
# =============================================================================
set -euo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "${SCRIPT_DIR}/lib.sh"

SCRIPT_NAME="$(basename "$0")"; readonly SCRIPT_NAME
readonly SCRIPT_VERSION="0.1.0"

# -----------------------------------------------------------------------------
# DEFAULTS  (overridden by flags / ops.conf)
# -----------------------------------------------------------------------------
# shellcheck disable=SC2034
# shellcheck disable=SC2034
OPT_VERBOSE=0
OPT_DRY_RUN=0
OPT_COMPRESS=1       # gzip old logs by default
OPT_LOG_DIR="/var/log/ops-toolkit"
OPT_KEEP=14          # keep N rotated files per log name
OPT_MIN_SIZE=0       # rotate only if file > N bytes (0 = always rotate)
OPT_CONFIG="/etc/ops-toolkit/ops.conf"

LOG_FILE="/var/log/ops-toolkit/logrotate.log"; export LOG_FILE

# -----------------------------------------------------------------------------
# USAGE
# -----------------------------------------------------------------------------
usage() {
    cat >&2 <<EOF
${C_BOLD}${SCRIPT_NAME}${C_RESET} v${SCRIPT_VERSION} — Ops-toolkit log rotation

${C_BOLD}USAGE${C_RESET}
    ${SCRIPT_NAME} [OPTIONS]

${C_BOLD}OPTIONS${C_RESET}
    -h          Show this help and exit
    -V          Print version and exit
    -v          Verbose output
    -n          Dry-run: show what would be done, make no changes
    -d DIR      Log directory (default: /var/log/ops-toolkit)
    -k N        Keep N rotated files per log name (default: 14)
    -s BYTES    Only rotate if file size > BYTES (default: 0 = always)
    -z          Skip compression of old logs
    -c FILE     Config file (default: /etc/ops-toolkit/ops.conf)

${C_BOLD}EXAMPLES${C_RESET}
    sudo ${SCRIPT_NAME}                     # rotate /var/log/ops-toolkit/
    sudo ${SCRIPT_NAME} -n                  # dry-run
    sudo ${SCRIPT_NAME} -d /tmp/testlogs -k 3 -v
    sudo ${SCRIPT_NAME} -s 1024            # only rotate files > 1 KB

${C_BOLD}EXIT CODES${C_RESET}
    0  Success
    1  Error during rotation
    2  Bad arguments
    3  Missing prerequisite (directory not found, no permission)
EOF
}

# -----------------------------------------------------------------------------
# ARG PARSING
# -----------------------------------------------------------------------------
parse_args() {
    while getopts ":hVvnd:k:s:zc:" opt; do
        case "${opt}" in
            h) usage; exit 0 ;;
            V) echo "${SCRIPT_NAME} v${SCRIPT_VERSION}"; exit 0 ;;
            v) OPT_VERBOSE=1; LOG_LEVEL="${LOG_DEBUG}"; export LOG_LEVEL; export OPT_VERBOSE ;;
            n) OPT_DRY_RUN=1 ;;
            d) OPT_LOG_DIR="${OPTARG}" ;;
            k) OPT_KEEP="${OPTARG}" ;;
            s) OPT_MIN_SIZE="${OPTARG}" ;;
            z) OPT_COMPRESS=0 ;;
            c) OPT_CONFIG="${OPTARG}" ;;
            :) log_error "Option -${OPTARG} requires an argument."; usage; exit 2 ;;
           \?) log_error "Unknown option: -${OPTARG}"; usage; exit 2 ;;
        esac
    done

    if ! [[ "${OPT_KEEP}" =~ ^[0-9]+$ ]]; then
        log_error "-k must be a positive integer, got: '${OPT_KEEP}'"
        exit 2
    fi
}

# -----------------------------------------------------------------------------
# LOAD CONFIG
# -----------------------------------------------------------------------------
load_config() {
    [[ ! -f "${OPT_CONFIG}" ]] && return 0

    log_debug "Loading config: ${OPT_CONFIG}"
    local key value
    while IFS='=' read -r key value; do
        [[ -z "${key}" || "${key}" =~ ^[[:space:]]*# ]] && continue
        key="${key// /}"; value="${value// /}"
        case "${key}" in
            LOG_ROTATE_KEEP)    OPT_KEEP="${value}" ;;
            LOG_ROTATE_DIR)     OPT_LOG_DIR="${value}" ;;
            LOG_ROTATE_MIN_SIZE) OPT_MIN_SIZE="${value}" ;;
        esac
    done < "${OPT_CONFIG}"
}

# -----------------------------------------------------------------------------
# VALIDATE
# -----------------------------------------------------------------------------
validate() {
    if [[ ! -d "${OPT_LOG_DIR}" ]]; then
        log_error "Log directory not found: ${OPT_LOG_DIR}"
        log_warn  "(BLOCKED: VM not set up yet — will work once /var/log/ops-toolkit/ exists)"
        exit 3
    fi

    if [[ ! -w "${OPT_LOG_DIR}" ]]; then
        log_error "No write permission on: ${OPT_LOG_DIR} (try sudo)"
        exit 3
    fi

    if (( OPT_COMPRESS == 1 )); then
        require_cmds gzip
    fi
}

# -----------------------------------------------------------------------------
# ROTATION HELPERS
# -----------------------------------------------------------------------------

# dry_run_or CMD [ARGS...] — run command or just print it
dry_run_or() {
    if (( OPT_DRY_RUN )); then
        log_warn "DRY-RUN: $*"
    else
        "$@"
    fi
}

# rotate_file FILE — rename active log to timestamped copy
rotate_file() {
    local file="$1"
    local base; base="$(basename "${file}")"
    local dir;  dir="$(dirname "${file}")"
    local rotated="${dir}/${base%.log}.${TIMESTAMP}.log"

    # Size check
    if (( OPT_MIN_SIZE > 0 )); then
        local size
        size="$(stat -c%s "${file}" 2>/dev/null || echo 0)"
        if (( size < OPT_MIN_SIZE )); then
            log_debug "Skipping ${base} (${size} bytes < min ${OPT_MIN_SIZE})"
            return 0
        fi
    fi

    log_info "Rotating: ${base} → $(basename "${rotated}")"
    dry_run_or mv "${file}" "${rotated}"

    # Touch a fresh empty log so the service can keep writing
    dry_run_or touch "${file}"

    if (( OPT_DRY_RUN == 0 )); then
        # Preserve original permissions
        local mode; mode="$(stat -c%a "${rotated}" 2>/dev/null || echo 640)"
        chmod "${mode}" "${file}"
    fi

    # Compress the rotated file
    if (( OPT_COMPRESS == 1 )); then
        log_debug "Compressing: $(basename "${rotated}")"
        dry_run_or gzip -f "${rotated}"
    fi
}

# prune_old DIR BASENAME KEEP — delete oldest rotated files beyond KEEP count
prune_old() {
    local dir="$1" base="$2" keep="$3"

    # Collect rotated files (plain + gzipped) newest-first; prune beyond keep
    local -a old_files=()
    while IFS= read -r f; do
        old_files+=("${f}")
    done < <(
        {
            find "${dir}" -maxdepth 1 -name "${base%.log}.*.log"    2>/dev/null
            find "${dir}" -maxdepth 1 -name "${base%.log}.*.log.gz" 2>/dev/null
        } | xargs ls -t 2>/dev/null | tail -n "+$(( keep + 1 ))"
    )

    if (( ${#old_files[@]} == 0 )); then
        log_debug "No pruning needed for ${base} (≤ ${keep} rotated files)"
        return 0
    fi

    local f
    for f in "${old_files[@]}"; do
        log_info "Pruning old log: $(basename "${f}")"
        dry_run_or rm -f "${f}"
    done
}

# -----------------------------------------------------------------------------
# TRAP
# -----------------------------------------------------------------------------
_START_TIME="${SECONDS}"
cleanup() {
    local rc="$?"
    local secs=$(( SECONDS - _START_TIME ))
    if (( rc == 130 )); then echo >&2; log_warn "Interrupted."; fi
    log_debug "Finished in $(elapsed "${secs}") (exit ${rc})"
}
trap 'cleanup' EXIT
trap 'exit 130' INT TERM

# -----------------------------------------------------------------------------
# MAIN
# -----------------------------------------------------------------------------
run() {
    log_section "Log Rotation — ${OPT_LOG_DIR}  $(date '+%Y-%m-%d %H:%M:%S')"

    if (( OPT_DRY_RUN )); then
        log_warn "DRY-RUN mode: no files will be changed."
    fi

    load_config
    validate

    # Find all active (non-rotated) .log files in the target directory
    local -a log_files=()
    while IFS= read -r f; do
        log_files+=("${f}")
    done < <(find "${OPT_LOG_DIR}" -maxdepth 1 -name "*.log" \
                ! -name "*.*.log" \
                ! -name "*.*.log.gz" \
                -type f 2>/dev/null | sort)

    if (( ${#log_files[@]} == 0 )); then
        log_info "No active .log files found in ${OPT_LOG_DIR}"
        return 0
    fi

    log_step "Found ${#log_files[@]} log file(s) to process"

    local ROTATED_COUNT=0
    local f base

    for f in "${log_files[@]}"; do
        base="$(basename "${f}")"
        log_debug "Processing: ${base}"

        rotate_file "${f}"
        (( ROTATED_COUNT++ )) || true

        prune_old "${OPT_LOG_DIR}" "${base}" "${OPT_KEEP}"
    done

    log_section "Done — rotated ${ROTATED_COUNT} file(s), kept ≤ ${OPT_KEEP} backups each."
}

main() {
    parse_args "$@"
    run
}

[[ "${BASH_SOURCE[0]}" == "$0" ]] && main "$@"
