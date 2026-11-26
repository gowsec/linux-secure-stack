#!/usr/bin/env bash
# =============================================================================
# restore.sh - Khôi phục CSDL PostgreSQL (labdb) và nội dung web từ bản sao lưu
#
# Cách dùng : sudo ./restore.sh [OPTIONS] [FILE]
# Phụ trách : V4 - Đỗ Quỳnh (CSDL & Sao lưu)
# Tuân thủ  : contract.md (Mục 5, 6, 9) & scripts/template.sh + lib.sh v2.0.0
# Mã thoát  : 0 OK | 1 lỗi chung | 2 sai tham số | 3 thiếu điều kiện | 130/143 tín hiệu
# =============================================================================
set -Eeuo pipefail
IFS=$'\n\t'

# -----------------------------------------------------------------------------
# NẠP THƯ VIỆN DÙNG CHUNG (lib.sh v2.0.0)
# -----------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
# shellcheck source=lib.sh
source "${SCRIPT_DIR}/lib.sh"

# -----------------------------------------------------------------------------
# THÔNG TIN SCRIPT & BIẾN TÙY CHỌN
# -----------------------------------------------------------------------------
SCRIPT_NAME="$(basename "$0")"; readonly SCRIPT_NAME
readonly SCRIPT_VERSION="2.0.0"
readonly SCRIPT_DESC="Restore PostgreSQL (labdb) and web content from a backup archive"

OPT_BACKUP_FILE=""      # đường dẫn file .tar.gz cần khôi phục (rỗng = tự chọn bản mới nhất)
OPT_FROM_REMOTE=0       # 1 = kéo bản sao lưu từ VM2 về trước khi khôi phục
OPT_LIST_ONLY=0         # 1 = chỉ liệt kê các bản sao lưu hiện có rồi thoát
OPT_DB_ONLY=0           # 1 = chỉ khôi phục CSDL, không ghi đè file web/app
POSITIONAL_ARGS=()

TARGET_ARCHIVE=""       # đường dẫn file .tar.gz thực tế sau khi xác định
_APP_STOPPED=0          # theo dõi trạng thái labapp.service để tự bật lại nếu gặp lỗi

# -----------------------------------------------------------------------------
# TRỢ GIÚP (-h / --help)
# -----------------------------------------------------------------------------
usage() {
    cat <<EOF
${SCRIPT_NAME} v${SCRIPT_VERSION} - ${SCRIPT_DESC}

USAGE
    sudo ${SCRIPT_NAME} [OPTIONS] [BACKUP_FILE]

OPTIONS
    -h, --help            Show this help message and exit
    -V, --version         Print version and exit
    -v, --verbose         Verbose / debug output
    -q, --quiet           Only print errors on the console (log file unaffected)
    -n, --dry-run         Simulate restore without modifying database or web files
    -f, --force           Skip interactive confirmation prompt
    -b, --backup FILE     Path to a specific labapp_*.tar.gz backup archive
    -R, --from-remote     Fetch backup archives from VM2 (lab-backup01) before restoring
    -l, --list            List available local backup archives and exit
        --db-only         Restore PostgreSQL database only (skip web/app files)
    -c, --config FILE     Config file (default: ${CONFIG_FILE})

ARGUMENTS
    BACKUP_FILE           Optional path to backup archive. If omitted, the newest
                          archive in BACKUP_DIR is selected automatically.

EXAMPLES
    sudo ${SCRIPT_NAME} --list
    sudo ${SCRIPT_NAME} --dry-run
    sudo ${SCRIPT_NAME} --force
    sudo ${SCRIPT_NAME} -b /var/backups/labapp/labapp_20261124_020000.tar.gz
    sudo ${SCRIPT_NAME} --from-remote --force

EXIT CODES
    0   Success
    1   General error during extraction or restore
    2   Bad usage / invalid arguments
    3   Precondition failed (not root, missing archive/tool, invalid archive)
    130 Interrupted (Ctrl-C)
    143 Terminated (SIGTERM)
EOF
}

# In thông báo lỗi tham số kèm usage ra stderr và thoát mã 2.
# Params: $* (string) - Thông báo lỗi.
die_usage() {
    log_error "$*"
    usage >&2
    LIB_QUIET_EXIT=1
    exit "${EX_USAGE}"
}

# Hook an toàn khi thoát: bật lại labapp.service nếu script đã dừng nó trước khi gặp lỗi.
restore_on_exit() {
    if (( _APP_STOPPED && ! OPT_DRY_RUN )); then
        log_warn "Đang khởi động lại dịch vụ ${APP_SERVICE} sau khi thoát..."
        systemctl start "${APP_SERVICE}" 2>/dev/null || true
        _APP_STOPPED=0
    fi
}

# -----------------------------------------------------------------------------
# PARSE THAM SỐ (expand_long_opts + getopts chuẩn template.sh v2.0.0)
# -----------------------------------------------------------------------------
parse_args() {
    if ! expand_long_opts \
        help=h version=V verbose=v quiet=q dry-run=n force=f \
        backup=b: from-remote=R list=l db-only=D config=c: \
        -- "$@"; then
        usage >&2
        LIB_QUIET_EXIT=1
        exit "${EX_USAGE}"
    fi
    set -- "${EXPANDED_ARGS[@]}"

    local opt
    OPTIND=1
    while getopts ":hVvqnfb:RlDc:" opt; do
        case "${opt}" in
            h) usage; LIB_QUIET_EXIT=1; exit "${EX_OK}" ;;
            V) echo "${SCRIPT_NAME} v${SCRIPT_VERSION} (lib ${LIB_VERSION})"; LIB_QUIET_EXIT=1; exit "${EX_OK}" ;;
            v) OPT_VERBOSE=1; LOG_LEVEL="${LOG_DEBUG}"; export LOG_LEVEL ;;
            q) LOG_LEVEL="${LOG_ERROR}"; export LOG_LEVEL ;;
            n) OPT_DRY_RUN=1 ;;
            f) OPT_FORCE=1 ;;
            b) OPT_BACKUP_FILE="${OPTARG}" ;;
            R) OPT_FROM_REMOTE=1 ;;
            l) OPT_LIST_ONLY=1 ;;
            D) OPT_DB_ONLY=1 ;;
            c) CONFIG_FILE="${OPTARG}" ;;
            :) die_usage "Option -${OPTARG} requires an argument." ;;
            \?) die_usage "Unknown option: -${OPTARG}" ;;
        esac
    done
    shift $(( OPTIND - 1 ))
    POSITIONAL_ARGS=("$@")

    if (( ${#POSITIONAL_ARGS[@]} > 1 )); then
        die_usage "Too many positional arguments (expected at most 1 backup file)."
    fi
    if (( ${#POSITIONAL_ARGS[@]} == 1 )); then
        if [[ -n "${OPT_BACKUP_FILE}" ]]; then
            die_usage "Do not specify both -b/--backup and a positional BACKUP_FILE."
        fi
        OPT_BACKUP_FILE="${POSITIONAL_ARGS[0]}"
    fi
}

# -----------------------------------------------------------------------------
# KIỂM TRA ĐIỀU KIỆN TIÊN QUYẾT
# -----------------------------------------------------------------------------
validate() {
    load_config "${CONFIG_FILE}" || die "${EX_PRECOND}" "Invalid configuration (${CONFIG_FILE})."

    : "${DB_NAME:=labdb}" "${DB_USER:=labapp}" "${DB_PORT:=5432}"
    : "${APP_SERVICE:=labapp}" "${APP_DIR:=/opt/labapp}" "${WEB_ROOT:=/var/www/status}"
    : "${BACKUP_DIR:=/var/backups/labapp}" "${HEALTH_URL:=http://127.0.0.1:8000/health}"
    : "${HEALTH_URL_HOST:=}"
    : "${REMOTE_HOST:=}" "${REMOTE_USER:=backupuser}"
    : "${REMOTE_DIR:=/srv/backup/lab-web01}" "${SSH_KEY:=/root/.ssh/backup_ed25519}"

    require_root
    require_cmds psql tar find awk du sha256sum systemctl sudo

    if (( OPT_FROM_REMOTE )); then
        require_cmds rsync ssh
    fi

    if (( ! OPT_LIST_ONLY )); then
        acquire_lock "restore"
        if command -v pg_isready &>/dev/null; then
            if ! pg_isready -h 127.0.0.1 -p "${DB_PORT}" -q; then
                die "${EX_PRECOND}" "PostgreSQL tại 127.0.0.1:${DB_PORT} không phản hồi. Không thể khôi phục."
            fi
        fi
    fi
}

# -----------------------------------------------------------------------------
# CÁC HÀM CHỨC NĂNG (Liệt kê, Kéo từ VM2, Xác minh SHA256, Nạp DB, Khôi phục Web)
# -----------------------------------------------------------------------------

# Liệt kê các bản sao lưu hiện có trong BACKUP_DIR (mới nhất lên đầu).
list_local_backups() {
    local -a files=()
    local f
    if [[ ! -d "${BACKUP_DIR}" ]]; then
        log_warn "Thư mục sao lưu không tồn tại: ${BACKUP_DIR}"
        return 0
    fi

    mapfile -t files < <(
        find "${BACKUP_DIR}" -maxdepth 1 -type f -name 'labapp_*.tar.gz' \
            -printf '%T@ %p\n' 2>/dev/null | LC_ALL=C sort -rn | cut -d' ' -f2-
    )

    if (( ${#files[@]} == 0 )); then
        log_warn "Không tìm thấy bản sao lưu nào trong ${BACKUP_DIR}."
        return 0
    fi

    log_section "Danh sách bản sao lưu tại ${BACKUP_DIR}"
    for f in "${files[@]}"; do
        printf '  %s  (%s)\n' "${f}" "$(du -h "${f}" | awk '{print $1}')"
    done
}

# Kéo các bản sao lưu từ VM2 về BACKUP_DIR khi dùng cờ --from-remote.
fetch_from_vm2() {
    if [[ -z "${REMOTE_HOST}" || "${REMOTE_HOST}" == "100.x.x.x" ]]; then
        die "${EX_PRECOND}" "REMOTE_HOST chưa được cấu hình IP VM2 trong ${CONFIG_FILE}."
    fi
    if [[ ! -r "${SSH_KEY}" ]]; then
        die "${EX_PRECOND}" "Không đọc được khóa SSH: ${SSH_KEY}"
    fi

    local ssh_cmd="ssh -i ${SSH_KEY} -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new"
    local src="${REMOTE_USER}@${REMOTE_HOST}:${REMOTE_DIR%/}/"
    local dst="${BACKUP_DIR%/}/"

    log_step "Đang đồng bộ bản sao lưu từ VM2 (${src}) về VM1..."
    if (( ! OPT_DRY_RUN )); then
        ensure_dir "${BACKUP_DIR}" "700" "root:root"
    fi
    run_mut rsync -az --include='labapp_*.tar.gz' --exclude='*' -e "${ssh_cmd}" "${src}" "${dst}"
    log_ok "Kéo bản sao lưu từ VM2 thành công."
}

# Tìm file sao lưu mục tiêu: dùng OPT_BACKUP_FILE hoặc tự lấy bản mới nhất trong BACKUP_DIR.
# Outputs: Ghi đường dẫn tìm được vào biến toàn cục TARGET_ARCHIVE.
resolve_target_archive() {
    if [[ -n "${OPT_BACKUP_FILE}" ]]; then
        TARGET_ARCHIVE="${OPT_BACKUP_FILE}"
    else
        local -a archives=()
        mapfile -t archives < <(
            find "${BACKUP_DIR}" -maxdepth 1 -type f -name 'labapp_*.tar.gz' \
                -printf '%T@ %p\n' 2>/dev/null | LC_ALL=C sort -rn | cut -d' ' -f2-
        )
        TARGET_ARCHIVE="${archives[0]:-}"
    fi

    if [[ -z "${TARGET_ARCHIVE}" || ! -f "${TARGET_ARCHIVE}" ]]; then
        die "${EX_PRECOND}" "Không tìm thấy file sao lưu hợp lệ để khôi phục (đường dẫn: '${TARGET_ARCHIVE:-trống}')."
    fi
}

# Kiểm tra tính toàn vẹn SHA256 của labdb.sql dựa trên backup_info.txt (nếu có).
# Params: $1 (string) - Thư mục đã giải nén bản sao lưu.
verify_dump_checksum() {
    local work_dir="$1"
    local info_file="${work_dir}/backup_info.txt"
    local expected_sha="" actual_sha=""

    if [[ ! -f "${info_file}" ]]; then
        log_debug "Không có backup_info.txt, bỏ qua bước đối chiếu SHA256."
        return 0
    fi

    expected_sha="$(awk -F'=' '$1=="DB_DUMP_SHA256"{print $2; exit}' "${info_file}")"
    if [[ -z "${expected_sha}" ]]; then
        log_debug "Bản sao lưu Phase 1 chưa có trường DB_DUMP_SHA256, bỏ qua đối chiếu."
        return 0
    fi

    actual_sha="$(sha256sum "${work_dir}/labdb.sql" | awk '{print $1}')"
    if [[ "${actual_sha}" != "${expected_sha}" ]]; then
        die "${EX_PRECOND}" "Checksum SHA256 không khớp! File dump có thể bị hỏng (mong đợi: ${expected_sha}, thực tế: ${actual_sha})."
    fi
    log_ok "Kiểm chứng toàn vẹn SHA256 cho labdb.sql khớp 100%."
}

# Nạp lại labdb.sql vào PostgreSQL và cấp lại quyền đặc quyền tối thiểu cho role labapp.
# Params: $1 (string) - Đường dẫn tới file labdb.sql đã giải nén.
restore_database() {
    local dump_file="$1"

    log_step "Đang nạp lại dữ liệu CSDL '${DB_NAME}' từ labdb.sql..."
    (cd /tmp && sudo -u postgres psql -v ON_ERROR_STOP=1 -d "${DB_NAME}") < "${dump_file}" >/dev/null
    log_ok "Nạp lại CSDL '${DB_NAME}' thành công."

    # Cấp lại quyền đặc quyền tối thiểu (vì pg_dump --clean đã DROP & CREATE lại bảng notes)
    log_step "Đang cấp lại quyền đặc quyền tối thiểu (SELECT, INSERT) cho role '${DB_USER}'..."
    (
        cd /tmp && sudo -u postgres psql -v ON_ERROR_STOP=1 -d "${DB_NAME}" >/dev/null <<EOF
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
GRANT CONNECT ON DATABASE ${DB_NAME} TO ${DB_USER};
GRANT USAGE ON SCHEMA public TO ${DB_USER};
GRANT SELECT, INSERT ON TABLE notes TO ${DB_USER};
GRANT USAGE, SELECT ON SEQUENCE notes_id_seq TO ${DB_USER};
EOF
    )
    log_ok "Đã khôi phục đầy đủ quyền đặc quyền tối thiểu cho role '${DB_USER}'."
}

# Khôi phục nội dung web tĩnh (/var/www/status) và mã nguồn app (/opt/labapp),
# đồng bộ phân quyền giống hệt deploy.sh của V5 và giữ nguyên môi trường ảo venv.
# Params: $1 (string) - Thư mục đã giải nén bản sao lưu.
restore_web_content() {
    local work_dir="$1"

    if (( OPT_DB_ONLY )); then
        log_info "Đang bật --db-only: bỏ qua bước khôi phục file web và ứng dụng."
        return 0
    fi

    log_step "Đang khôi phục nội dung web tĩnh và mã nguồn ứng dụng..."
    if [[ -d "${work_dir}/web/status" ]]; then
        ensure_dir "${WEB_ROOT}" "755"
        cp -a -- "${work_dir}/web/status/." "${WEB_ROOT}/"
        if id "www-data" &>/dev/null; then
            chown -R www-data:www-data "${WEB_ROOT}"
        fi
        find "${WEB_ROOT}" -type d -exec chmod 755 {} + 2>/dev/null || true
        find "${WEB_ROOT}" -type f -exec chmod 644 {} + 2>/dev/null || true
        log_ok "Đã khôi phục trang trạng thái tĩnh vào ${WEB_ROOT} (www-data:www-data)."
    else
        log_warn "Bản sao lưu không chứa thư mục web/status, bỏ qua."
    fi

    if [[ -d "${work_dir}/web/labapp" ]]; then
        ensure_dir "${APP_DIR}" "755"
        cp -a -- "${work_dir}/web/labapp/." "${APP_DIR}/"
        if id "${DB_USER}" &>/dev/null; then
            chown -R "${DB_USER}:${DB_USER}" "${APP_DIR}"
        fi
        find "${APP_DIR}" -type d -exec chmod 755 {} + 2>/dev/null || true
        find "${APP_DIR}" -path "${APP_DIR}/venv" -prune -o -type f -exec chmod 640 {} + 2>/dev/null || true
        if [[ -d "${APP_DIR}/venv/bin" ]]; then
            chmod -R 755 "${APP_DIR}/venv/bin" 2>/dev/null || true
        fi
        log_ok "Đã khôi phục mã nguồn ứng dụng vào ${APP_DIR} (${DB_USER}:${DB_USER}, giữ nguyên venv)."
    else
        log_warn "Bản sao lưu không chứa thư mục web/labapp, bỏ qua."
    fi
}

# -----------------------------------------------------------------------------
# LOGIC CHÍNH
# -----------------------------------------------------------------------------
run() {
    if (( OPT_LIST_ONLY )); then
        list_local_backups
        LIB_QUIET_EXIT=1
        return 0
    fi

    log_section "Restore System - $(hostname -f 2>/dev/null || hostname)"

    if (( OPT_FROM_REMOTE )); then
        fetch_from_vm2
    fi

    resolve_target_archive
    log_info "Bản sao lưu được chọn: ${TARGET_ARCHIVE}"

    if (( OPT_DRY_RUN )); then
        log_warn "DRY-RUN mode: chỉ kiểm tra file nén, không ghi đè dữ liệu thật."
        tar -tzf "${TARGET_ARCHIVE}" >/dev/null
        log_ok "[DRY-RUN] File nén hợp lệ. Sẽ khôi phục DB '${DB_NAME}' và nội dung web từ $(basename "${TARGET_ARCHIVE}")."
        return 0
    fi

    # Xác nhận an toàn trước thao tác ghi đè dữ liệu (tự bỏ qua khi truyền -f/--force)
    if ! ask_confirm_word "CẢNH BÁO: Khôi phục sẽ ghi đè dữ liệu hiện tại của '${DB_NAME}'" "RESTORE"; then
        log_warn "Người dùng đã hủy thao tác khôi phục."
        return 0
    fi

    # Giải nén bản sao lưu vào thư mục tạm (lib.sh tự động xóa khi thoát)
    local work_dir=""
    make_temp_dir work_dir
    log_step "Đang giải nén $(basename "${TARGET_ARCHIVE}")..."
    tar -xzf "${TARGET_ARCHIVE}" -C "${work_dir}"

    if [[ ! -s "${work_dir}/labdb.sql" ]]; then
        die "${EX_PRECOND}" "Bản sao lưu không hợp lệ: thiếu hoặc rỗng file labdb.sql!"
    fi
    verify_dump_checksum "${work_dir}"

    # Tạm dừng ứng dụng labapp để tránh khóa kết nối khi DROP/CREATE bảng
    if service_is_active "${APP_SERVICE}"; then
        log_step "Tạm dừng dịch vụ ${APP_SERVICE} để khôi phục an toàn..."
        systemctl stop "${APP_SERVICE}"
        _APP_STOPPED=1
    fi

    restore_database "${work_dir}/labdb.sql"
    restore_web_content "${work_dir}"

    # Khởi động lại ứng dụng nếu trước đó đang chạy
    if (( _APP_STOPPED )); then
        log_step "Khởi động lại dịch vụ ${APP_SERVICE}..."
        systemctl start "${APP_SERVICE}"
        _APP_STOPPED=0
        sleep 2
    fi

    # Xác minh sau khôi phục: đếm số bản ghi trong bảng notes và gọi /health
    local row_count="" hrc=0
    row_count="$(cd /tmp && sudo -u postgres psql -t -A -d "${DB_NAME}" -c "SELECT COUNT(*) FROM notes;")"
    log_ok "Khôi phục CSDL hoàn tất! Tổng số bản ghi trong bảng 'notes': ${row_count}."

    if [[ -n "${HEALTH_URL}" ]]; then
        http_check "${HEALTH_URL}" 200 "${HEALTH_URL_HOST}" || hrc=$?
        if (( hrc == 0 )); then
            log_ok "Kiểm tra ứng dụng ${HEALTH_URL} trả về HTTP 200 OK."
        elif (( hrc != 2 )); then
            log_warn "Ứng dụng ${HEALTH_URL} chưa trả HTTP 200 (kiểm tra journalctl -u ${APP_SERVICE})."
        fi
    fi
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
    on_exit_register restore_on_exit
    validate
    run
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi