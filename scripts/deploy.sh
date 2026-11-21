#!/usr/bin/env bash
# =============================================================================
# deploy.sh — Deploy labapp: test → reload → verify → rollback on failure
#
# Flow:
#   1. Backup current app snapshot (rollback point)
#   2. Run app test suite / syntax check
#   3. Reload systemd service (labapp) + nginx
#   4. Verify service is healthy after reload
#   5. Auto-rollback if verify fails
#
# Prerequisites (fill after handoff):
#   V3 → confirm: service name, test command, app dir
#   V2 → confirm: nginx config path, reload command
#
# Exit codes: 0 success, 1 deploy failed + rolled back, 2 bad args, 3 missing prereq
# =============================================================================
set -euo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "${SCRIPT_DIR}/lib.sh"

SCRIPT_NAME="$(basename "$0")"; readonly SCRIPT_NAME
readonly SCRIPT_VERSION="0.1.0"

# -----------------------------------------------------------------------------
# CONFIG — fill these after V3/V2 handoff
# -----------------------------------------------------------------------------

# V3 handoff ↓
readonly APP_SERVICE="labapp.service"
readonly APP_DIR="/opt/labapp"
readonly APP_HEALTH_URL="http://127.0.0.1:8000/health"

# V2 handoff ↓
readonly NGINX_CONFIG="/etc/nginx/sites-available/app.lab.local"

# Backup dir for rollback
readonly BACKUP_DIR="/var/backups/labapp"

# How long to wait for service to come up after reload (seconds)
readonly VERIFY_TIMEOUT=15

LOG_FILE="${LOG_FILE:-/var/log/ops-toolkit/deploy.log}"
# shellcheck disable=SC2034
OPT_DRY_RUN=0
OPT_SKIP_TEST=0
OPT_FORCE=0

# -----------------------------------------------------------------------------
# USAGE
# -----------------------------------------------------------------------------
usage() {
    cat >&2 <<EOF
${C_BOLD}${SCRIPT_NAME}${C_RESET} v${SCRIPT_VERSION} — Deploy labapp (test → reload → verify → rollback)

${C_BOLD}USAGE${C_RESET}
    sudo ${SCRIPT_NAME} [OPTIONS]

${C_BOLD}OPTIONS${C_RESET}
    -h        Help
    -V        Version
    -v        Verbose
    -n        Dry-run (no actual reload/rollback)
    -f        Skip confirmation prompt
    -s        Skip test suite (dangerous)

${C_BOLD}EXIT CODES${C_RESET}
    0   Deploy succeeded
    1   Deploy failed — rollback executed
    2   Bad arguments
    3   Missing prerequisite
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
            --help)     args+=("-h") ;;
            --version)  args+=("-V") ;;
            --verbose)  args+=("-v") ;;
            --dry-run)  args+=("-n") ;;
            --force)    args+=("-f") ;;
            --skip-test) args+=("-s") ;;
            --*)        log_error "Unknown option: ${arg}"; usage; exit 2 ;;
            *)          args+=("${arg}") ;;
        esac
    done
    set -- "${args[@]}"

    while getopts ":hVvnfs" opt; do
        case "${opt}" in
            h) usage; exit 0 ;;
            V) echo "${SCRIPT_NAME} v${SCRIPT_VERSION}"; exit 0 ;;
            v) LOG_LEVEL="${LOG_DEBUG}"; export LOG_LEVEL ;;
            n) OPT_DRY_RUN=1 ;;
            f) OPT_FORCE=1 ;;
            s) OPT_SKIP_TEST=1 ;;
            :) log_error "-${OPTARG} requires an argument"; usage; exit 2 ;;
           \?) log_error "Unknown option: -${OPTARG}"; usage; exit 2 ;;
        esac
    done
}

# -----------------------------------------------------------------------------
# DRY-RUN WRAPPER
# -----------------------------------------------------------------------------
maybe() {
    if (( OPT_DRY_RUN )); then
        log_warn "DRY-RUN: $*"
    else
        "$@"
    fi
}

# -----------------------------------------------------------------------------
# VALIDATE
# -----------------------------------------------------------------------------
validate() {
    require_root
    require_cmds systemctl curl nginx

    if [[ ! -d "${APP_DIR}" ]]; then
        die "App directory not found: ${APP_DIR} — wait for V3 to set up VM first."
    fi

    if [[ ! -f "${NGINX_CONFIG}" ]]; then
        log_warn "Nginx config not found: ${NGINX_CONFIG} — BLOCKED: wait for V2 handoff."
        # Don't abort: nginx check is optional until V2 confirms path
    fi
}

# -----------------------------------------------------------------------------
# STEP 1 — BACKUP (rollback point)
# -----------------------------------------------------------------------------
BACKUP_PATH=""

do_backup() {
    log_step "Creating rollback snapshot"
    local snap="${BACKUP_DIR}/snap_${TIMESTAMP}"
    maybe mkdir -p "${snap}"
    maybe cp -a "${APP_DIR}/." "${snap}/"
    BACKUP_PATH="${snap}"
    log_ok "Snapshot: ${snap}"
}

# -----------------------------------------------------------------------------
# STEP 2 — TEST
# -----------------------------------------------------------------------------
do_test() {
    if (( OPT_SKIP_TEST )); then
        log_warn "Skipping config test (-s flag)."
        return 0
    fi

    log_step "Pre-flight checks"

    # Nginx config syntax
    log_info "nginx -t ..."
    if ! maybe nginx -t &>/dev/null; then
        die "Nginx config test FAILED. Aborting before reload."
    fi
    log_ok "Nginx config OK"

    # Service file exists
    if ! systemctl cat "${APP_SERVICE}" &>/dev/null; then
        die "${APP_SERVICE} unit not found on this system."
    fi
    log_ok "${APP_SERVICE} unit found"
}

# -----------------------------------------------------------------------------
# STEP 3 — RELOAD
# -----------------------------------------------------------------------------
do_reload() {
    log_step "Reloading services"

    log_info "Reloading ${APP_SERVICE} ..."
    maybe systemctl restart "${APP_SERVICE}"

    if [[ -f "${NGINX_CONFIG}" ]]; then
        log_info "Reloading nginx ..."
        maybe systemctl reload nginx
    fi
}

# -----------------------------------------------------------------------------
# STEP 4 — VERIFY
# -----------------------------------------------------------------------------
do_verify() {
    log_step "Verifying deploy (timeout: ${VERIFY_TIMEOUT}s)"

    local i
    for (( i=1; i<=VERIFY_TIMEOUT; i++ )); do
        if systemctl is-active --quiet "${APP_SERVICE}"; then
            log_debug "Service active after ${i}s"
            break
        fi
        sleep 1
    done

    if ! systemctl is-active --quiet "${APP_SERVICE}"; then
        log_error "Service ${APP_SERVICE} failed to start."
        return 1
    fi

    # HTTP health check
    local http_status
    if (( OPT_DRY_RUN )); then
        log_warn "DRY-RUN: skipping HTTP health check"
        return 0
    fi

    http_status="$(curl -sf -o /dev/null -w '%{http_code}' \
        --max-time 5 "${APP_HEALTH_URL}" 2>/dev/null || echo "000")"

    if [[ "${http_status}" == "200" ]]; then
        log_ok "Health check ${APP_HEALTH_URL} → HTTP ${http_status}"
    else
        log_error "Health check failed: HTTP ${http_status}"
        return 1
    fi
}

# -----------------------------------------------------------------------------
# STEP 5 — ROLLBACK
# -----------------------------------------------------------------------------
do_rollback() {
    log_error "Deploy failed — starting rollback"

    if [[ -z "${BACKUP_PATH}" || ! -d "${BACKUP_PATH}" ]]; then
        log_error "No backup snapshot found — cannot rollback automatically."
        log_error "Manual recovery: check journalctl -u ${APP_SERVICE}"
        return 1
    fi

    log_info "Restoring from: ${BACKUP_PATH}"
    maybe cp -a "${BACKUP_PATH}/." "${APP_DIR}/"
    maybe systemctl restart "${APP_SERVICE}"

    sleep 3
    if systemctl is-active --quiet "${APP_SERVICE}"; then
        log_ok "Rollback succeeded. Service is running on previous version."
    else
        log_error "Rollback ALSO failed. Manual intervention required."
        log_error "Check: journalctl -u ${APP_SERVICE} -n 50"
        exit 1
    fi
}

# -----------------------------------------------------------------------------
# TRAP
# -----------------------------------------------------------------------------
_START_TIME="${SECONDS}"
_DEPLOY_STARTED=0

cleanup() {
    local rc="$?"
    local secs=$(( SECONDS - _START_TIME ))
    if (( rc == 130 )); then
        echo >&2; log_warn "Interrupted by user."
    fi
    if (( rc != 0 && _DEPLOY_STARTED == 1 )); then
        do_rollback || true
    fi
    log_debug "Finished in $(elapsed "${secs}") (exit ${rc})"
}
trap 'cleanup' EXIT
trap 'exit 130' INT TERM

# -----------------------------------------------------------------------------
# MAIN
# -----------------------------------------------------------------------------
run() {
    log_section "Deploy — ${APP_SERVICE}  $(date '+%Y-%m-%d %H:%M:%S')"

    if (( OPT_DRY_RUN )); then
        log_warn "DRY-RUN mode: no changes will be made."
    fi

    if (( OPT_FORCE == 0 && OPT_DRY_RUN == 0 )); then
        ask_yes_no "Deploy to production?" n || { log_info "Aborted."; exit 0; }
    fi

    _DEPLOY_STARTED=1

    do_backup
    do_test
    do_reload
    if ! do_verify; then
        exit 1  # triggers cleanup → rollback via trap
    fi

    _DEPLOY_STARTED=0  # success — don't rollback on exit
    log_section "Deploy complete ✓"
}

main() {
    parse_args "$@"
    validate
    run
}

[[ "${BASH_SOURCE[0]}" == "$0" ]] && main "$@"
