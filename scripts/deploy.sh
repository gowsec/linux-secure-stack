#!/usr/bin/env bash
# =============================================================================
# deploy.sh - Triển khai ứng dụng labapp (test -> reload -> xác nhận -> rollback)
#
# Cách dùng:
#   sudo ./deploy.sh [OPTIONS]
#
# Luồng hoạt động (chuẩn hóa theo template.sh v2.0.0 & contract.md):
#   1. Tạo bản sao lưu dự phòng (rollback snapshot) vào /var/backups/labapp/
#   2. Kiểm tra trước khi reload (nginx -t, cú pháp Python, sự tồn tại service)
#   3. Reload/Restart dịch vụ an toàn (labapp.service và nginx)
#   4. Xác nhận trạng thái service và HTTP health endpoint (127.0.0.1:8000/health)
#   5. Tự động rollback về bản snapshot gần nhất nếu bước xác nhận thất bại
#
# Mã thoát: 0 thành công | 1 lỗi (đã rollback) | 2 sai tham số | 3 thiếu điều kiện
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
# THÔNG TIN SCRIPT
# -----------------------------------------------------------------------------
SCRIPT_NAME="$(basename "$0")"; readonly SCRIPT_NAME
readonly SCRIPT_VERSION="2.0.0"
readonly SCRIPT_DESC="Deploy labapp with automated test, reload, verification, and rollback"

# -----------------------------------------------------------------------------
# GIÁ TRỊ MẶC ĐỊNH
# -----------------------------------------------------------------------------
OPT_SKIP_TEST=0
VERIFY_TIMEOUT=15
POSITIONAL_ARGS=()

_ROLLBACK_DIR=""
_NEED_ROLLBACK=0

# -----------------------------------------------------------------------------
# TRỢ GIÚP
# -----------------------------------------------------------------------------
usage() {
    cat <<EOF
${SCRIPT_NAME} v${SCRIPT_VERSION} - ${SCRIPT_DESC}

USAGE
    sudo ${SCRIPT_NAME} [OPTIONS]

OPTIONS
    -h, --help            Show this help message and exit
    -V, --version         Print version and exit
    -v, --verbose         Verbose / debug output
    -q, --quiet           Only print errors on the console (log file unaffected)
    -n, --dry-run         Simulate deploy actions without making changes
    -f, --force           Skip confirmation prompt
    -s, --skip-test       Skip pre-flight test suite (not recommended)
    -c, --config FILE     Config file (default: ${CONFIG_FILE})

ENVIRONMENT
    LOG_LEVEL             0=silent 1=error 2=warn 3=info (default) 4=debug
    LOG_FILE              Log file (default: /var/log/ops-toolkit/deploy.log)
    LOG_NO_COLOR / NO_COLOR   Disable colours

EXAMPLES
    sudo ${SCRIPT_NAME}
    sudo ${SCRIPT_NAME} --dry-run -v
    sudo ${SCRIPT_NAME} --force

EXIT CODES
    0   Deploy succeeded
    1   Deploy failed (automatic rollback executed)
    2   Bad usage / invalid arguments
    3   Precondition failed (not root, missing app dir, lock held)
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
        help=h version=V verbose=v quiet=q dry-run=n force=f skip-test=s config=c: \
        -- "$@"; then
        usage >&2
        LIB_QUIET_EXIT=1
        exit "${EX_USAGE}"
    fi
    set -- "${EXPANDED_ARGS[@]}"

    local opt
    OPTIND=1
    while getopts ":hVvqnfs:c:" opt; do
        case "${opt}" in
            h) usage; LIB_QUIET_EXIT=1; exit "${EX_OK}" ;;
            V) echo "${SCRIPT_NAME} v${SCRIPT_VERSION} (lib ${LIB_VERSION})"; LIB_QUIET_EXIT=1; exit "${EX_OK}" ;;
            v) OPT_VERBOSE=1; LOG_LEVEL="${LOG_DEBUG}"; export LOG_LEVEL ;;
            q) LOG_LEVEL="${LOG_ERROR}"; export LOG_LEVEL ;;
            n) OPT_DRY_RUN=1 ;;
            f) OPT_FORCE=1 ;;
            s) OPT_SKIP_TEST=1 ;;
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
    require_root
    require_cmds systemctl curl cp mkdir rm
    acquire_lock "deploy"

    # Giá trị mặc định theo hợp đồng nếu chưa cấu hình trong ops.conf
    APP_DIR="${APP_DIR:-/opt/labapp}"
    APP_SERVICE="${APP_SERVICE:-labapp}"
    WEB_SERVICE="${WEB_SERVICE:-nginx}"
    BACKUP_DIR="${BACKUP_DIR:-/var/backups/labapp}"
    HEALTH_URL="${HEALTH_URL:-http://127.0.0.1:8000/health}"

    if [[ ! -d "${APP_DIR}" ]]; then
        die "${EX_PRECOND}" "App directory not found: ${APP_DIR} (ensure app setup is complete)"
    fi

    # Kiểm tra dung lượng đĩa trước khi tạo bản sao lưu snapshot
    check_disk_space "${BACKUP_DIR}" "${MIN_FREE_MB:-500}"
}

# -----------------------------------------------------------------------------
# ROLLBACK HOOK (Tự động kích hoạt khi có lỗi xảy ra qua exit hook của lib.sh)
# -----------------------------------------------------------------------------
do_rollback() {
    log_error "Deploy failed or interrupted! Initiating automatic rollback..."

    if [[ -z "${_ROLLBACK_DIR}" || ! -d "${_ROLLBACK_DIR}" ]]; then
        log_error "No rollback snapshot found at '${_ROLLBACK_DIR}'. Cannot restore automatically."
        log_error "Check systemd journal: journalctl -u ${APP_SERVICE} -n 50 --no-pager"
        return 1
    fi

    log_warn "Restoring app files from snapshot: ${_ROLLBACK_DIR}"
    if (( OPT_DRY_RUN == 0 )); then
        cp -a "${_ROLLBACK_DIR}/." "${APP_DIR}/"
        systemctl restart "${APP_SERVICE}" 2>/dev/null || true
        systemctl reload "${WEB_SERVICE}" 2>/dev/null || true
    fi

    sleep 2
    if service_is_active "${APP_SERVICE}"; then
        log_ok "Rollback completed. Service '${APP_SERVICE}' restored to previous state."
    else
        log_error "Rollback also failed! Manual recovery required."
        log_error "Inspect service logs: journalctl -u ${APP_SERVICE} -e"
    fi

    send_alert "[lab-web01] Deploy FAILED and rollback executed" \
        "Deploy failed on $(hostname -f 2>/dev/null || hostname).\nRollback snapshot restored from: ${_ROLLBACK_DIR}" \
        || true
}

deploy_rollback_hook() {
    if (( _NEED_ROLLBACK )); then
        do_rollback || true
    fi
}
on_exit_register deploy_rollback_hook

# -----------------------------------------------------------------------------
# BƯỚC 1: TẠO BẢN SAO LƯU ROLLBACK SNAPSHOT
# -----------------------------------------------------------------------------
step_snapshot() {
    log_step "Creating pre-deploy rollback snapshot..."
    local snap_dir="${BACKUP_DIR}/deploy_snap_${TIMESTAMP}"

    if (( OPT_DRY_RUN )); then
        log_warn "DRY-RUN: would snapshot ${APP_DIR} -> ${snap_dir}"
        _ROLLBACK_DIR="${snap_dir}"
        return 0
    fi

    mkdir -p "${snap_dir}"
    cp -a "${APP_DIR}/." "${snap_dir}/"
    _ROLLBACK_DIR="${snap_dir}"
    log_ok "Rollback snapshot saved: ${snap_dir}"
}

# -----------------------------------------------------------------------------
# BƯỚC 2: KIỂM TRA TRƯỚC KHI RELOAD (PRE-FLIGHT CHECKS)
# -----------------------------------------------------------------------------
step_test() {
    if (( OPT_SKIP_TEST )); then
        log_warn "Pre-flight checks skipped (--skip-test)."
        return 0
    fi

    log_step "Running pre-flight checks..."

    # 1. Kiểm tra cú pháp Nginx
    if command -v nginx &>/dev/null; then
        log_info "Testing Nginx configuration syntax (nginx -t)..."
        if ! nginx -t &>/dev/null; then
            die "${EX_ERROR}" "Nginx configuration syntax test failed. Aborting deploy."
        fi
        log_ok "Nginx syntax is valid."
    fi

    # 2. Kiểm tra unit systemd tồn tại
    log_info "Verifying service unit (${APP_SERVICE})..."
    if ! systemctl cat "${APP_SERVICE}" &>/dev/null; then
        die "${EX_PRECOND}" "Systemd unit '${APP_SERVICE}' not found on system."
    fi
    log_ok "Service unit '${APP_SERVICE}' verified."

    # 3. Kiểm tra cú pháp Python app nếu có venv
    local py_bin="${APP_DIR}/venv/bin/python3"
    if [[ ! -x "${py_bin}" ]]; then py_bin="$(command -v python3 || true)"; fi

    if [[ -n "${py_bin}" && -f "${APP_DIR}/app.py" ]]; then
        log_info "Verifying Python syntax in ${APP_DIR}..."
        if ! "${py_bin}" -m py_compile "${APP_DIR}/app.py" 2>/dev/null; then
            die "${EX_ERROR}" "Python syntax check failed on ${APP_DIR}/app.py. Aborting deploy."
        fi
        log_ok "Python application syntax verified."
    fi
}

# -----------------------------------------------------------------------------
# BƯỚC 3: RELOAD / RESTART DỊCH VỤ AN TOÀN
# -----------------------------------------------------------------------------
step_reload() {
    log_step "Reloading services..."
    # Bắt đầu bước can thiệp: kích hoạt cờ rollback tự động nếu thất bại
    _NEED_ROLLBACK=1

    log_info "Restarting ${APP_SERVICE}..."
    run_mut systemctl restart "${APP_SERVICE}"

    if command -v nginx &>/dev/null; then
        log_info "Reloading ${WEB_SERVICE}..."
        run_mut systemctl reload "${WEB_SERVICE}"
    fi
}

# -----------------------------------------------------------------------------
# BƯỚC 4: XÁC NHẬN SỨC KHỎE DỊCH VỤ VÀ HEALTH ENDPOINT
# -----------------------------------------------------------------------------
step_verify() {
    log_step "Verifying deployment health..."

    if (( OPT_DRY_RUN )); then
        log_warn "DRY-RUN: simulating verification."
        _NEED_ROLLBACK=0
        return 0
    fi

    # 1. Chờ service active (retry trong VERIFY_TIMEOUT giây)
    local i active=0
    for (( i=1; i<=VERIFY_TIMEOUT; i++ )); do
        if service_is_active "${APP_SERVICE}"; then
            active=1
            log_ok "Service '${APP_SERVICE}' is active (${i}s)."
            break
        fi
        sleep 1
    done

    if (( active == 0 )); then
        log_error "Service '${APP_SERVICE}' failed to become active within ${VERIFY_TIMEOUT}s."
        return 1
    fi

    # 2. Kiểm tra HTTP health endpoint
    if [[ -n "${HEALTH_URL}" ]]; then
        log_info "Checking health endpoint: ${HEALTH_URL}..."
        local code
        code="$(curl -sf -o /dev/null -w '%{http_code}' --max-time 5 "${HEALTH_URL}" 2>/dev/null || echo "000")"
        if [[ "${code}" == "200" ]]; then
            log_ok "HTTP health check passed (${HEALTH_URL} -> HTTP ${code})."
        else
            log_error "HTTP health check failed (${HEALTH_URL} -> HTTP ${code}, expected 200)."
            return 1
        fi
    fi

    # Triển khai và xác nhận thành công -> HỦY cờ rollback
    _NEED_ROLLBACK=0
    log_ok "Deploy verification succeeded."
}

# -----------------------------------------------------------------------------
# DỌN DẸP BẢN SNAPSHOT CŨ (Giữ lại tối đa 5 snapshot gần nhất)
# -----------------------------------------------------------------------------
prune_deploy_snapshots() {
    local max_keep=5
    local -a old_snaps=()
    mapfile -t old_snaps < <(find "${BACKUP_DIR}" -maxdepth 1 -type d -name "deploy_snap_*" 2>/dev/null | sort -r | tail -n "+$(( max_keep + 1 ))")

    if (( ${#old_snaps[@]} > 0 )); then
        log_debug "Pruning ${#old_snaps[@]} old deploy snapshot(s)..."
        local d
        for d in "${old_snaps[@]}"; do
            if [[ "${d}" == "${BACKUP_DIR}/deploy_snap_"* ]]; then
                rm -rf -- "${d}" 2>/dev/null || true
            fi
        done
    fi
}

# -----------------------------------------------------------------------------
# LOGIC CHÍNH
# -----------------------------------------------------------------------------
run() {
    log_section "Deploy - ${APP_SERVICE} ($(date '+%Y-%m-%d %H:%M:%S'))"

    if (( OPT_DRY_RUN )); then
        log_warn "DRY-RUN mode: no changes will be made to system services."
    fi

    if (( OPT_FORCE == 0 && OPT_DRY_RUN == 0 )); then
        if ! ask_yes_no "Proceed with deploying '${APP_SERVICE}'?" n; then
            log_info "Deployment cancelled by user."
            LIB_QUIET_EXIT=1
            exit "${EX_OK}"
        fi
    fi

    step_snapshot
    step_test
    step_reload
    if ! step_verify; then
        # Thất bại khi verify -> thoát mã lỗi 1; exit hook deploy_rollback_hook sẽ tự kích hoạt
        die "${EX_ERROR}" "Deploy verification failed! Rollback initiated."
    fi

    prune_deploy_snapshots
    log_section "Deploy completed successfully for ${APP_SERVICE} ✓"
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
