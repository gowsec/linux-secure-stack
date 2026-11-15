#!/usr/bin/env bash
# =============================================================================
# template.sh — Boilerplate script for linux-secure-stack
#
# Usage: template.sh [OPTIONS] [ARGS...]
#
# Description:
#   Copy this file and fill in the blanks. Every production script in this
#   repo should start from this template.
# =============================================================================
set -euo pipefail
IFS=$'\n\t'

# -----------------------------------------------------------------------------
# SOURCE LIBRARY
# -----------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
# shellcheck source=lib.sh
source "${SCRIPT_DIR}/lib.sh"

# -----------------------------------------------------------------------------
# SCRIPT METADATA  (edit these)
# -----------------------------------------------------------------------------
SCRIPT_NAME="$(basename "$0")"; readonly SCRIPT_NAME
readonly SCRIPT_VERSION="0.1.0"
readonly SCRIPT_DESC="Short one-line description of what this script does."

# Optional: redirect all logs to a file as well
# LOG_FILE="${LOG_DIR}/${SCRIPT_NAME%.sh}_${TIMESTAMP}.log"

# -----------------------------------------------------------------------------
# DEFAULTS  (overridden by flags / env vars)
# -----------------------------------------------------------------------------
# shellcheck disable=SC2034  # Template: these vars are used in scripts derived from this file
OPT_VERBOSE=0
OPT_DRY_RUN=0
OPT_FORCE=0
OPT_OUTPUT=""    # example string option

# -----------------------------------------------------------------------------
# USAGE / HELP
# -----------------------------------------------------------------------------
usage() {
    cat >&2 <<EOF
${C_BOLD}${SCRIPT_NAME}${C_RESET} v${SCRIPT_VERSION} — ${SCRIPT_DESC}

${C_BOLD}USAGE${C_RESET}
    ${SCRIPT_NAME} [OPTIONS] [ARGS...]

${C_BOLD}OPTIONS${C_RESET}
    -h, --help          Show this help message and exit
    -V, --version       Print version and exit
    -v, --verbose       Enable verbose / debug output
    -n, --dry-run       Simulate actions without making changes
    -f, --force         Skip confirmation prompts
    -o, --output FILE   Write output to FILE  (default: stdout)

${C_BOLD}ENVIRONMENT${C_RESET}
    LOG_LEVEL           0=silent 1=error 2=warn 3=info(default) 4=debug
    LOG_FILE            Append logs to this file path
    LOG_NO_COLOR        Set to any value to disable colour output

${C_BOLD}EXAMPLES${C_RESET}
    ${SCRIPT_NAME} -v
    ${SCRIPT_NAME} --dry-run --output /tmp/out.txt
    sudo ${SCRIPT_NAME} --force

${C_BOLD}EXIT CODES${C_RESET}
    0   Success
    1   General error
    2   Bad usage / invalid arguments
    130 Interrupted (Ctrl-C)

EOF
}

# -----------------------------------------------------------------------------
# ARGUMENT PARSING  (getopts for short flags; manual loop for long flags)
# -----------------------------------------------------------------------------
parse_args() {
    # Expand long options into short ones before getopts
    local args=()
    for arg in "$@"; do
        case "${arg}" in
            --help)      args+=("-h") ;;
            --version)   args+=("-V") ;;
            --verbose)   args+=("-v") ;;
            --dry-run)   args+=("-n") ;;
            --force)     args+=("-f") ;;
            --output)    args+=("-o") ;;
            --*)
                log_error "Unknown option: ${arg}"
                usage; exit 2 ;;
            *)           args+=("${arg}") ;;
        esac
    done
    set -- "${args[@]}"

    while getopts ":hVvnfo:" opt; do
        # shellcheck disable=SC2034  # Template: OPT_* are used in scripts derived from this file
        case "${opt}" in
            h) usage; exit 0 ;;
            V) echo "${SCRIPT_NAME} v${SCRIPT_VERSION}"; exit 0 ;;
            v) OPT_VERBOSE=1; LOG_LEVEL="${LOG_DEBUG}"; export LOG_LEVEL ;;
            n) OPT_DRY_RUN=1 ;;
            f) OPT_FORCE=1 ;;
            o) OPT_OUTPUT="${OPTARG}" ;;
            :) log_error "Option -${OPTARG} requires an argument."; usage; exit 2 ;;
            \?) log_error "Unknown option: -${OPTARG}"; usage; exit 2 ;;
        esac
    done
    shift $(( OPTIND - 1 ))

    # Remaining positional arguments
    # shellcheck disable=SC2034  # Template placeholder: used in derived scripts
    POSITIONAL_ARGS=("$@")
}

# -----------------------------------------------------------------------------
# TRAP — cleanup on exit / signal
# -----------------------------------------------------------------------------
_START_TIME="${SECONDS}"

cleanup() {
    local rc="$?"
    local elapsed_secs=$(( SECONDS - _START_TIME ))

    spinner_stop 2>/dev/null || true   # stop any dangling spinner

    if (( rc == 0 )); then
        log_ok "Done. ($(elapsed "${elapsed_secs}"))"
    elif (( rc == 130 )); then
        echo >&2
        log_warn "Interrupted by user."
    else
        log_error "Script failed with exit code ${rc}. ($(elapsed "${elapsed_secs}"))"
    fi
}

trap 'cleanup' EXIT
trap 'exit 130' INT TERM

# -----------------------------------------------------------------------------
# VALIDATION
# -----------------------------------------------------------------------------
validate() {
    # Add pre-flight checks here, e.g.:
    # require_root
    # require_cmds curl jq systemctl
    # require_var MY_ENV_VAR
    :
}

# -----------------------------------------------------------------------------
# CORE LOGIC  (replace with your implementation)
# -----------------------------------------------------------------------------
run() {
    log_section "Starting ${SCRIPT_NAME} v${SCRIPT_VERSION}"

    if (( OPT_DRY_RUN )); then
        log_warn "DRY-RUN mode: no changes will be made."
    fi

    log_step "Doing the first thing..."
    # TODO: implement step 1
    log_ok  "Step 1 complete."

    log_step "Doing the second thing..."
    # TODO: implement step 2
    log_ok  "Step 2 complete."

    log_section "All steps completed successfully."
}

# -----------------------------------------------------------------------------
# ENTRY POINT
# -----------------------------------------------------------------------------
main() {
    parse_args "$@"
    validate
    run
}

# Only execute when run directly (not sourced)
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
