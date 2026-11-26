#!/usr/bin/env bash
# =============================================================================
# deploy.sh - Triển khai mã nguồn và cấu hình cho linux-secure-stack
#
# Cách dùng:
#   sudo ./deploy.sh [OPTIONS]
#
# Quy trình chuẩn hóa (theo đề 5.1, contract.md và template.sh v2.0.0):
#   1. Tạo bản sao lưu dự phòng (rollback snapshot) bao phủ App, Nginx, Web, Systemd
#      vào /var/backups/ops-toolkit/deploy_snapshots/ (riêng biệt, phân quyền 700).
#   2. Cài đặt mã nguồn và cấu hình từ thư mục nguồn (--src DIR, mặc định repo root):
#      - app/             -> /opt/labapp/           (chown labapp:labapp, mode 750/640)
#      - webroot/status/  -> /var/www/status/       (chown www-data:www-data, mode 755/644)
#      - configs/nginx/   -> /etc/nginx/sites-available/ + symlink sites-enabled/
#      - configs/systemd/ -> /etc/systemd/system/
#   3. Pre-flight kiểm tra cấu hình MỚI trước khi reload:
#      - Cú pháp Nginx (nginx -t, không ẩn lỗi nếu thất bại)
#      - Cú pháp Python (AST parse, không tạo __pycache__ quyền root)
#      - Unit systemd tồn tại
#   4. Reload / Restart an toàn:
#      - systemctl daemon-reload
#      - systemctl restart labapp
#      - systemctl reload nginx
#   5. Xác nhận sức khỏe dịch vụ:
#      - Chờ service active (retry loop)
#      - Polling HTTP endpoint /health qua Nginx HTTPS và local direct
#   6. Tự động Rollback sạch sẽ khi có lỗi ở bất kỳ bước nào qua exit hook
#      (xóa file rác mới, phục hồi toàn bộ file cũ, khôi phục service và gửi alert)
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
readonly SCRIPT_VERSION="2.1.0"
readonly SCRIPT_DESC="Deploy labapp with automated copy, test, reload, verify, and rollback"

# -----------------------------------------------------------------------------
# GIÁ TRỊ MẶC ĐỊNH
# -----------------------------------------------------------------------------
OPT_SRC=""
OPT_SKIP_TEST=0
VERIFY_TIMEOUT=15
POSITIONAL_ARGS=()

# Phát hiện thư mục gốc của repository (mặc định kiểm tra thư mục cha hoặc /opt/linux-secure-stack)
_detected_repo="$(cd "${SCRIPT_DIR}/.." && pwd)"
if [[ ! -d "${_detected_repo}/app" && -d "/opt/linux-secure-stack/app" ]]; then
    _detected_repo="/opt/linux-secure-stack"
fi
readonly REPO_ROOT="${_detected_repo}"

# Thư mục snapshot dành riêng cho deploy (tránh nhầm với BACKUP_DIR của backup.sh)
readonly SNAPSHOT_BASE_DIR="/var/backups/ops-toolkit/deploy_snapshots"
_SNAPSHOT_DIR=""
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
    -s, --skip-test       Skip pre-flight syntax checks (not recommended)
    -S, --src DIR         Source code directory (default: repo root '${REPO_ROOT}')
    -c, --config FILE     Config file (default: ${CONFIG_FILE})

ENVIRONMENT
    LOG_LEVEL             0=silent 1=error 2=warn 3=info (default) 4=debug
    LOG_FILE              Log file (default: /var/log/ops-toolkit/deploy.log)
    LOG_NO_COLOR / NO_COLOR   Disable colours

EXAMPLES
    sudo ${SCRIPT_NAME}
    sudo ${SCRIPT_NAME} --dry-run -v
    sudo ${SCRIPT_NAME} --src /path/to/linux-secure-stack --force
    sudo ${SCRIPT_NAME} -c /etc/ops-toolkit/ops.conf

EXIT CODES
    0   Deploy succeeded
    1   Deploy failed (automatic rollback executed)
    2   Bad usage / invalid arguments
    3   Precondition failed (not root, missing source/app dir, lock held)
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
# PARSE THAM SỐ (s không có dấu : vì là cờ boolean; S: có dấu : vì nhận đối số)
# -----------------------------------------------------------------------------
parse_args() {
    if ! expand_long_opts \
        help=h version=V verbose=v quiet=q dry-run=n force=f skip-test=s src=S: config=c: \
        -- "$@"; then
        usage >&2
        LIB_QUIET_EXIT=1
        exit "${EX_USAGE}"
    fi
    set -- "${EXPANDED_ARGS[@]}"

    local opt
    OPTIND=1
    while getopts ":hVvqnfsS:c:" opt; do
        case "${opt}" in
            h) usage; LIB_QUIET_EXIT=1; exit "${EX_OK}" ;;
            V) echo "${SCRIPT_NAME} v${SCRIPT_VERSION} (lib ${LIB_VERSION})"; LIB_QUIET_EXIT=1; exit "${EX_OK}" ;;
            v) OPT_VERBOSE=1; LOG_LEVEL="${LOG_DEBUG}"; export LOG_LEVEL ;;
            q) LOG_LEVEL="${LOG_ERROR}"; export LOG_LEVEL ;;
            n) OPT_DRY_RUN=1 ;;
            f) OPT_FORCE=1 ;;
            s) OPT_SKIP_TEST=1 ;;
            S) OPT_SRC="${OPTARG}" ;;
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
# KIỂM TRA ĐIỀU KIỆN TRƯỚC KHI CHẠY (VALIDATE)
# -----------------------------------------------------------------------------
validate() {
    load_config "${CONFIG_FILE}" || die "${EX_PRECOND}" "Invalid configuration (${CONFIG_FILE})."
    require_root
    require_cmds systemctl curl cp mkdir rm chmod chown
    acquire_lock "labapp-data"

    # Giá trị mặc định theo contract.md
    APP_DIR="${APP_DIR:-/opt/labapp}"
    APP_SERVICE="${APP_SERVICE:-labapp}"
    WEB_SERVICE="${WEB_SERVICE:-nginx}"
    WEB_ROOT="${WEB_ROOT:-/var/www/status}"
    NGINX_SITES_DIR="${NGINX_SITES_DIR:-/etc/nginx/sites-available}"
    NGINX_ENABLED_DIR="/etc/nginx/sites-enabled"
    SYSTEMD_SYSTEM_DIR="/etc/systemd/system"
    HEALTH_URL="${HEALTH_URL:-http://127.0.0.1:8000/health}"

    APP_USER="${APP_USER:-labapp}"
    APP_GROUP="${APP_GROUP:-labapp}"
    WEB_USER="${WEB_USER:-www-data}"
    WEB_GROUP="${WEB_GROUP:-www-data}"

    APP_HOST="${APP_HOST:-app.lab.local}"
    HTTPS_PORT="${HTTPS_PORT:-443}"

    # Xác định thư mục nguồn (SRC_DIR)
    local raw_src="${OPT_SRC:-${REPO_ROOT}}"
    if [[ ! -d "${raw_src}" ]]; then
        die "${EX_PRECOND}" "Source directory not found: '${raw_src}'"
    fi
    SRC_DIR="$(cd "${raw_src}" && pwd)"

    # Đảm bảo thư mục snapshot tồn tại và bảo mật quyền 700 (trước khi kiểm tra đĩa)
    if (( OPT_DRY_RUN == 0 )); then
        mkdir -p "${SNAPSHOT_BASE_DIR}"
        chmod 700 "${SNAPSHOT_BASE_DIR}"
    fi

    # Kiểm tra dung lượng đĩa khả dụng
    check_disk_space "${SNAPSHOT_BASE_DIR}" "${MIN_FREE_MB:-500}"
}

# -----------------------------------------------------------------------------
# BƯỚC 1: TẠO BẢN SAO LƯU DỰ PHÒNG TOÀN DIỆN (ROLLBACK SNAPSHOT)
# -----------------------------------------------------------------------------
step_snapshot() {
    log_step "Creating pre-deploy rollback snapshot..."
    local snap_dir="${SNAPSHOT_BASE_DIR}/snap_${TIMESTAMP}"

    if (( OPT_DRY_RUN )); then
        log_warn "DRY-RUN: would create snapshot at ${snap_dir}"
        return 0
    fi

    mkdir -p "${snap_dir}/app" "${snap_dir}/webroot" "${snap_dir}/nginx/sites-available" "${snap_dir}/nginx/sites-enabled" "${snap_dir}/systemd"
    chmod 700 "${snap_dir}"

    # 1. Snapshot App (loại trừ venv, cache, db, log để tiết kiệm đĩa)
    if [[ -d "${APP_DIR}" ]]; then
        if command -v rsync &>/dev/null; then
            rsync -a --exclude 'venv/' --exclude '__pycache__/' --exclude '*.pyc' --exclude '*.db' --exclude '*.log' \
                "${APP_DIR}/" "${snap_dir}/app/"
        else
            cp -a "${APP_DIR}/." "${snap_dir}/app/"
            rm -rf "${snap_dir}/app/venv" "${snap_dir}/app/__pycache__" "${snap_dir}"/app/*.db "${snap_dir}"/app/*.log 2>/dev/null || true
        fi
        log_debug "Snapshot app saved."
    fi

    # 2. Snapshot Webroot
    if [[ -d "${WEB_ROOT}" ]]; then
        cp -a "${WEB_ROOT}/." "${snap_dir}/webroot/"
        log_debug "Snapshot webroot saved."
    fi

    # 3. Snapshot Nginx configs & symlinks
    # 3. Snapshot Nginx configs & symlinks
    if [[ -d "${NGINX_SITES_DIR}" ]]; then
        cp -a "${NGINX_SITES_DIR}/." "${snap_dir}/nginx/sites-available/"
    fi
    if [[ -d "${NGINX_ENABLED_DIR}" ]]; then
        cp -a "${NGINX_ENABLED_DIR}/." "${snap_dir}/nginx/sites-enabled/"
    fi

    # 4. Snapshot Systemd Unit
    local unit_file="${SYSTEMD_SYSTEM_DIR}/${APP_SERVICE}.service"
    if [[ -f "${unit_file}" ]]; then
        cp -a "${unit_file}" "${snap_dir}/systemd/"
    elif [[ -f "${SYSTEMD_SYSTEM_DIR}/labapp.service" ]]; then
        cp -a "${SYSTEMD_SYSTEM_DIR}/labapp.service" "${snap_dir}/systemd/"
    fi

    _SNAPSHOT_DIR="${snap_dir}"
    # Đặt cờ rollback ngay sau khi snapshot thành công
    _NEED_ROLLBACK=1
    log_ok "Rollback snapshot created at: ${_SNAPSHOT_DIR}"
}

# -----------------------------------------------------------------------------
# BƯỚC 2: CÀI ĐẶT FILE MỚI TỪ NGUỒN VÀ PHÂN QUYỀN
# -----------------------------------------------------------------------------
step_install() {
    log_step "Installing application, webroot, and configuration files from ${SRC_DIR}..."

    if (( OPT_DRY_RUN )); then
        log_warn "DRY-RUN: would copy app to ${APP_DIR}, webroot to ${WEB_ROOT}, nginx configs, and systemd units."
        return 0
    fi

    # 1. Cài đặt App (/opt/labapp)
    if [[ -d "${SRC_DIR}/app" ]]; then
        mkdir -p "${APP_DIR}"
        log_info "Deploying application code -> ${APP_DIR}..."
        if command -v rsync &>/dev/null; then
            rsync -a --exclude 'venv/' --exclude '__pycache__/' --exclude '*.pyc' --exclude '*.db' --exclude '.git*' \
                "${SRC_DIR}/app/" "${APP_DIR}/"
        else
            cp -a "${SRC_DIR}/app/." "${APP_DIR}/"
            rm -rf "${APP_DIR}/__pycache__" "${APP_DIR}"/*.pyc "${APP_DIR}/.git" 2>/dev/null || true
        fi

        # Thiết lập user/group và phân quyền cho app (chown labapp:labapp, dirs 755, files 640, giữ nguyên quyền thực thi của venv)
        if id "${APP_USER}" &>/dev/null; then
            chown -R "${APP_USER}:${APP_GROUP}" "${APP_DIR}"
        fi
        find "${APP_DIR}" -type d -exec chmod 755 {} + 2>/dev/null || true
        find "${APP_DIR}" -path "${APP_DIR}/venv" -prune -o -type f -exec chmod 640 {} + 2>/dev/null || true
        if [[ -d "${APP_DIR}/venv/bin" ]]; then
            chmod -R 755 "${APP_DIR}/venv/bin" 2>/dev/null || true
        fi
        log_ok "Application files deployed and permissions set (${APP_USER}:${APP_GROUP})."
    else
        log_warn "Source app directory not found at '${SRC_DIR}/app'. Skipping app code copy."
    fi

    # 2. Cài đặt Webroot (/var/www/status)
    local src_web="${SRC_DIR}/webroot/status"
    if [[ ! -d "${src_web}" && -d "${SRC_DIR}/webroot" ]]; then src_web="${SRC_DIR}/webroot"; fi
    if [[ -d "${src_web}" ]]; then
        mkdir -p "${WEB_ROOT}"
        log_info "Deploying webroot -> ${WEB_ROOT}..."
        cp -a "${src_web}/." "${WEB_ROOT}/"
        if id "${WEB_USER}" &>/dev/null; then
            chown -R "${WEB_USER}:${WEB_GROUP}" "${WEB_ROOT}"
        fi
        find "${WEB_ROOT}" -type d -exec chmod 755 {} + 2>/dev/null || true
        find "${WEB_ROOT}" -type f -exec chmod 644 {} + 2>/dev/null || true
        log_ok "Webroot files deployed and permissions set (${WEB_USER}:${WEB_GROUP})."
    fi

    # 3. Cài đặt Cấu hình Nginx
    if [[ -d "${SRC_DIR}/configs/nginx" ]]; then
        mkdir -p "${NGINX_SITES_DIR}" "${NGINX_ENABLED_DIR}"
        log_info "Deploying Nginx configurations -> ${NGINX_SITES_DIR}..."
        local cfg bname
        for cfg in "${SRC_DIR}/configs/nginx"/*.conf; do
            if [[ -f "${cfg}" ]]; then
                bname="$(basename "${cfg}")"
                cp -a "${cfg}" "${NGINX_SITES_DIR}/${bname}"
                chown root:root "${NGINX_SITES_DIR}/${bname}"
                chmod 644 "${NGINX_SITES_DIR}/${bname}"
                # Tạo symlink kích hoạt site
                ln -sf "${NGINX_SITES_DIR}/${bname}" "${NGINX_ENABLED_DIR}/${bname}"
                log_debug "Installed and enabled site: ${bname}"
            fi
        done
        log_ok "Nginx site configurations deployed."
    fi

    # 4. Cài đặt Systemd Service Unit
    local src_unit="${SRC_DIR}/configs/systemd/${APP_SERVICE}.service"
    if [[ ! -f "${src_unit}" && -f "${SRC_DIR}/configs/systemd/labapp.service" ]]; then
        src_unit="${SRC_DIR}/configs/systemd/labapp.service"
    fi
    if [[ -f "${src_unit}" ]]; then
        mkdir -p "${SYSTEMD_SYSTEM_DIR}"
        log_info "Deploying Systemd unit -> ${SYSTEMD_SYSTEM_DIR}/${APP_SERVICE}.service..."
        cp -a "${src_unit}" "${SYSTEMD_SYSTEM_DIR}/${APP_SERVICE}.service"
        chown root:root "${SYSTEMD_SYSTEM_DIR}/${APP_SERVICE}.service"
        chmod 644 "${SYSTEMD_SYSTEM_DIR}/${APP_SERVICE}.service"
        log_ok "Systemd unit installed."
    fi
}

# -----------------------------------------------------------------------------
# BƯỚC 3: PRE-FLIGHT TEST CẤU HÌNH MỚI TRƯỚC KHI RELOAD
# -----------------------------------------------------------------------------
step_test() {
    if (( OPT_SKIP_TEST )); then
        log_warn "Pre-flight checks skipped by user (--skip-test)."
        return 0
    fi

    log_step "Running pre-flight checks on newly deployed configuration..."

    # 1. Kiểm tra cú pháp Nginx (in chi tiết lỗi ra console nếu hỏng)
    if command -v nginx &>/dev/null; then
        log_info "Testing Nginx syntax (nginx -t)..."
        local nginx_err
        if ! nginx_err="$(nginx -t 2>&1)"; then
            echo "${nginx_err}" >&2
            die "${EX_ERR}" "Nginx configuration syntax test FAILED:"$'\n'"${nginx_err}"
        fi
        log_ok "Nginx syntax is valid."
    fi

    # 2. Kiểm tra cú pháp Python app qua AST parser (không sinh file __pycache__ quyền root)
    local py_bin="python3"
    if [[ -x "${APP_DIR}/venv/bin/python3" ]]; then py_bin="${APP_DIR}/venv/bin/python3"; fi

    if command -v "${py_bin}" &>/dev/null && compgen -G "${APP_DIR}/*.py" >/dev/null; then
        log_info "Verifying Python syntax with AST parser (${py_bin})..."
        local py_err
        if ! py_err="$("${py_bin}" -c 'import ast, sys; [ast.parse(open(f, "rb").read(), filename=f) for f in sys.argv[1:]]' "${APP_DIR}"/*.py 2>&1)"; then
            echo "${py_err}" >&2
            die "${EX_ERR}" "Python syntax verification FAILED on deployed code:"$'\n'"${py_err}"
        fi
        log_ok "Python application syntax verified."
    fi

    # 3. Kiểm tra Systemd Service Unit
    if ! systemctl cat "${APP_SERVICE}" &>/dev/null && ! systemctl cat labapp &>/dev/null; then
        die "${EX_PRECOND}" "Systemd unit '${APP_SERVICE}' not recognized by systemctl."
    fi
    log_ok "Pre-flight checks passed."
}

# -----------------------------------------------------------------------------
# BƯỚC 4: RELOAD / RESTART DỊCH VỤ AN TOÀN
# -----------------------------------------------------------------------------
step_reload() {
    log_step "Reloading systemd and restarting services..."

    log_info "Executing systemctl daemon-reload..."
    run_mut systemctl daemon-reload

    log_info "Restarting application service (${APP_SERVICE})..."
    run_mut systemctl restart "${APP_SERVICE}"

    if command -v nginx &>/dev/null; then
        log_info "Reloading web server (${WEB_SERVICE})..."
        run_mut systemctl reload "${WEB_SERVICE}"
    fi
}

# -----------------------------------------------------------------------------
# BƯỚC 5: XÁC NHẬN SỨC KHỎE DỊCH VỤ & ENDPOINT
# -----------------------------------------------------------------------------
step_verify() {
    log_step "Verifying deployment health (timeout: ${VERIFY_TIMEOUT}s)..."

    if (( OPT_DRY_RUN )); then
        log_warn "DRY-RUN: simulating successful health verification."
        _NEED_ROLLBACK=0
        return 0
    fi

    # 1. Chờ service active (retry loop)
    local active=0 i
    for (( i=1; i<=VERIFY_TIMEOUT; i++ )); do
        if service_is_active "${APP_SERVICE}"; then
            active=1
            log_ok "Service '${APP_SERVICE}' is active after ${i}s."
            break
        fi
        sleep 1
    done

    if (( active == 0 )); then
        log_error "Service '${APP_SERVICE}' failed to become active within ${VERIFY_TIMEOUT}s."
        return 1
    fi

    # 2. Polling HTTP Health endpoint (bắt buộc CẢ Nginx HTTPS và direct đều trả về 200)
    local nginx_code="000" direct_code="000" nginx_ok=0 direct_ok=0
    log_info "Probing health endpoint (both Nginx HTTPS and direct)..."

    for (( i=1; i<=VERIFY_TIMEOUT; i++ )); do
        nginx_code="$(curl -sS -k -o /dev/null -w "%{http_code}" --max-time 2 \
            --resolve "${APP_HOST}:${HTTPS_PORT}:127.0.0.1" \
            "https://${APP_HOST}:${HTTPS_PORT}/health" 2>/dev/null || true)"
        direct_code="$(curl -sS -o /dev/null -w "%{http_code}" --max-time 2 \
            "${HEALTH_URL}" 2>/dev/null || true)"

        if [[ "${nginx_code}" == "200" ]]; then nginx_ok=1; else nginx_ok=0; fi
        if [[ "${direct_code}" == "200" ]]; then direct_ok=1; else direct_ok=0; fi

        if (( nginx_ok == 1 && direct_ok == 1 )); then
            log_ok "Health check passed (Nginx=${nginx_code}, direct=${direct_code}) on attempt ${i}."
            break
        fi
        sleep 1
    done

    if (( nginx_ok == 0 || direct_ok == 0 )); then
        log_error "Health endpoint verification FAILED after ${VERIFY_TIMEOUT}s (Nginx=${nginx_code}, direct=${direct_code})."
        return 1
    fi

    # Tất cả kiểm tra đều thành công -> HỦY kích hoạt cờ rollback
    _NEED_ROLLBACK=0
    log_ok "Deployment verification completed successfully."
    return 0
}

# -----------------------------------------------------------------------------
# ROLLBACK TỰ ĐỘNG KHI CÓ LỖI (GỌI TỪ EXIT HOOK CỦA LIB.SH)
# -----------------------------------------------------------------------------
restore_dir_exact() {
    local backup_dir="$1" target_dir="$2"
    if [[ ! -d "${backup_dir}" ]]; then
        log_error "Rollback snapshot directory missing: ${backup_dir}"
        return 1
    fi
    mkdir -p "${target_dir}"
    find "${target_dir}" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +
    cp -a "${backup_dir}/." "${target_dir}/"
}

do_rollback() {
    log_error "DEPLOY FAILED OR INTERRUPTED! Starting automatic rollback..."

    if [[ -z "${_SNAPSHOT_DIR}" || ! -d "${_SNAPSHOT_DIR}" ]]; then
        log_error "No valid rollback snapshot found. Manual recovery required!"
        return 1
    fi

    log_warn "Restoring files from snapshot: ${_SNAPSHOT_DIR}"

    if (( OPT_DRY_RUN == 0 )); then
        # 1. Phục hồi App
        if [[ -d "${_SNAPSHOT_DIR}/app" && -d "${APP_DIR}" ]]; then
            if command -v rsync &>/dev/null; then
                rsync -a --delete --exclude 'venv/' --exclude '__pycache__/' --exclude '*.pyc' --exclude '*.db' --exclude '*.log' \
                    "${_SNAPSHOT_DIR}/app/" "${APP_DIR}/" || true
            else
                cp -a "${_SNAPSHOT_DIR}/app/." "${APP_DIR}/" || true
            fi
            if id "${APP_USER}" &>/dev/null; then chown -R "${APP_USER}:${APP_GROUP}" "${APP_DIR}" || true; fi
            if [[ -d "${APP_DIR}/venv/bin" ]]; then chmod -R 755 "${APP_DIR}/venv/bin" 2>/dev/null || true; fi
        fi

        # 2. Phục hồi Webroot (xóa sạch file mới phát sinh rồi chép lại snapshot)
        if [[ -d "${_SNAPSHOT_DIR}/webroot" ]]; then
            restore_dir_exact "${_SNAPSHOT_DIR}/webroot" "${WEB_ROOT}" || \
                log_error "Could not fully restore webroot."
            if id "${WEB_USER}" &>/dev/null; then chown -R "${WEB_USER}:${WEB_GROUP}" "${WEB_ROOT}" || true; fi
        fi

        # 3. Phục hồi Nginx (xóa sạch file/symlink hỏng mới thêm rồi nạp lại snapshot)
        restore_dir_exact "${_SNAPSHOT_DIR}/nginx/sites-available" "${NGINX_SITES_DIR}" || \
            log_error "Could not fully restore Nginx sites-available."
        restore_dir_exact "${_SNAPSHOT_DIR}/nginx/sites-enabled" "${NGINX_ENABLED_DIR}" || \
            log_error "Could not fully restore Nginx sites-enabled."   

        # 4. Phục hồi Systemd (xóa unit mới nếu trước deploy chưa từng tồn tại)
        if [[ -f "${_SNAPSHOT_DIR}/systemd/${APP_SERVICE}.service" ]]; then
            cp -a "${_SNAPSHOT_DIR}/systemd/${APP_SERVICE}.service" "${SYSTEMD_SYSTEM_DIR}/" || true
        else
            rm -f -- "${SYSTEMD_SYSTEM_DIR}/${APP_SERVICE}.service" 2>/dev/null || true
        fi

        # 5. Reload lại hệ thống về bản cũ
        systemctl daemon-reload 2>/dev/null || true
        systemctl restart "${APP_SERVICE}" 2>/dev/null || true
        systemctl reload "${WEB_SERVICE}" 2>/dev/null || true
    fi

    # 6. Kiểm tra lại xem sau rollback hệ thống đã sống lại chưa
    sleep 2
    local rb_ok=0
    if service_is_active "${APP_SERVICE}"; then
        rb_ok=1
        log_ok "Rollback executed: service '${APP_SERVICE}' is active again."
    else
        log_error "CRITICAL: Service '${APP_SERVICE}' remains inactive after rollback!"
    fi

    # 7. Gửi cảnh báo email qua msmtp
    local alert_body
    alert_body="$(printf 'Deploy failed on %s at %s.\nRollback snapshot restored from: %s\nPost-rollback service status: %s\nCheck journal logs: journalctl -u %s -n 50 --no-pager' \
        "$(hostname -f 2>/dev/null || hostname)" "$(date '+%Y-%m-%d %H:%M:%S')" "${_SNAPSHOT_DIR}" "$([[ ${rb_ok} -eq 1 ]] && echo "HEALTHY" || echo "UNHEALTHY")" "${APP_SERVICE}")"

    send_alert "Deploy FAILED and rollback executed" "${alert_body}" || true
}

deploy_rollback_hook() {
    if (( _NEED_ROLLBACK )); then
        do_rollback || true
    fi
}
on_exit_register deploy_rollback_hook

# -----------------------------------------------------------------------------
# DỌN DẸP BẢN SNAPSHOT CŨ (Giữ lại 5 bản gần nhất)
# -----------------------------------------------------------------------------
prune_deploy_snapshots() {
    [[ -d "${SNAPSHOT_BASE_DIR}" ]] || return 0
    local max_keep=5
    local -a old_snaps=()
    mapfile -t old_snaps < <(
        find "${SNAPSHOT_BASE_DIR}" -maxdepth 1 -type d -name "snap_*" 2>/dev/null \
            | sort -r \
            | tail -n "+$(( max_keep + 1 ))" \
            || true
    )

    if (( ${#old_snaps[@]} > 0 )); then
        log_debug "Pruning ${#old_snaps[@]} old snapshot(s) beyond retention..."
        local d
        for d in "${old_snaps[@]}"; do
            if [[ "${d}" == "${SNAPSHOT_BASE_DIR}/snap_"* ]]; then
                rm -rf -- "${d}" 2>/dev/null || true
            fi
        done
    fi
}

# -----------------------------------------------------------------------------
# LOGIC CHÍNH
# -----------------------------------------------------------------------------
run() {
    log_section "Deploying Application - ${APP_SERVICE} ($(date '+%Y-%m-%d %H:%M:%S'))"

    if (( OPT_DRY_RUN )); then
        log_warn "DRY-RUN mode: simulating deployment. No actual changes will be applied."
    fi

    if (( OPT_FORCE == 0 && OPT_DRY_RUN == 0 )); then
        if ! _is_interactive; then
            die "${EX_PRECOND}" "Non-interactive mode requires --force (-f) to deploy."
        fi
        if ! ask_yes_no "Proceed with deployment from '${SRC_DIR}'?" n; then
            die "${EX_PRECOND}" "Deployment cancelled by user."
        fi
    fi

    # Trình tự triển khai chuẩn hóa:
    step_snapshot
    step_install
    step_test
    step_reload
    if ! step_verify; then
        die "${EX_ERR}" "Deployment verification failed! Triggering automatic rollback."
    fi

    if (( OPT_DRY_RUN == 0 )); then
        prune_deploy_snapshots
    else
        log_info "DRY-RUN: skipping snapshot retention cleanup; no snapshots were changed."
    fi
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
