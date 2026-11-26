#!/usr/bin/env bash
# =============================================================================
# backup.sh - Sao lưu tự động CSDL PostgreSQL + nội dung web, retention & rsync
#
# Cách dùng : sudo ./backup.sh [OPTIONS]
# Phụ trách : V4 - Đỗ Quỳnh (CSDL & Sao lưu)
# Tuân thủ  : contract.md (Mục 6, 7, 9) & scripts/template.sh + lib.sh v2.0.0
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
readonly SCRIPT_DESC="Dump PostgreSQL + web content, apply 7-day retention, and rsync to VM2"

OPT_LOCAL_ONLY=0       # 1 = chỉ sao lưu cục bộ trên VM1, bỏ qua rsync
OPT_NO_ALERT=0         # 1 = tắt gửi email cảnh báo khi gặp lỗi
OPT_BACKUP_DIR=""      # ghi đè BACKUP_DIR qua cờ -d
OPT_RETENTION=""       # ghi đè RETENTION_DAYS qua cờ -r
POSITIONAL_ARGS=()

_BACKUP_OK=0           # đánh dấu hoàn tất để hook thoát biết khi nào cần gửi alert
_ALERT_SENT=0          # tránh gửi trùng nhiều email cho cùng một sự cố

# -----------------------------------------------------------------------------
# TRỢ GIÚP (-h / --help)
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
    -n, --dry-run         Simulate backup steps without modifying files or syncing
    -l, --local-only      Run local backup on VM1 only (skip rsync to VM2)
        --no-alert        Do not send email alerts on failure
    -d, --dir DIR         Override local backup directory (default from ops.conf)
    -r, --retention DAYS  Override retention days (default: 7)
    -c, --config FILE     Config file (default: ${CONFIG_FILE})

ENVIRONMENT
    LOG_LEVEL             0=silent 1=error 2=warn 3=info (default) 4=debug
    LOG_FILE              Log file (default: /var/log/ops-toolkit/backup.log)
    DISK_THRESHOLD / MIN_FREE_MB   Override disk thresholds for testing

EXAMPLES
    sudo ${SCRIPT_NAME}
    sudo ${SCRIPT_NAME} --dry-run -v
    sudo ${SCRIPT_NAME} --local-only
    sudo env DISK_THRESHOLD=1 ${SCRIPT_NAME}

EXIT CODES
    0   Success
    1   General error during dump, archive, or rsync
    2   Bad usage / invalid arguments
    3   Precondition failed (not root, disk full, missing tool/key, lock held)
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

# Gửi email cảnh báo sự cố một lần duy nhất (tôn trọng cờ --no-alert).
# Params: $1 (string) - Tiêu đề; $2 (string) - Nội dung cảnh báo.
notify_failure() {
    local subject="$1" body="$2"
    if (( OPT_NO_ALERT || _ALERT_SENT )); then return 0; fi
    _ALERT_SENT=1
    send_alert "${subject}" "${body}" || true
}

# Hook chạy khi script thoát: gửi cảnh báo nếu gặp lỗi đột ngột chưa được thông báo.
backup_on_exit() {
    if (( ! _BACKUP_OK && ! LIB_QUIET_EXIT && ! _ALERT_SENT )) && [[ -z "${_SIGNAL_NAME:-}" ]]; then
        notify_failure \
            "Backup failed on $(hostname)" \
            "Script ${SCRIPT_NAME} thất bại lúc $(date '+%Y-%m-%d %H:%M:%S'). Xem log: ${LOG_FILE}"
    fi
}

# -----------------------------------------------------------------------------
# PARSE THAM SỐ (expand_long_opts + getopts chuẩn template.sh v2.0.0)
# -----------------------------------------------------------------------------
parse_args() {
    if ! expand_long_opts \
        help=h version=V verbose=v quiet=q dry-run=n \
        local-only=l no-alert=A dir=d: retention=r: config=c: \
        -- "$@"; then
        usage >&2
        LIB_QUIET_EXIT=1
        exit "${EX_USAGE}"
    fi
    set -- "${EXPANDED_ARGS[@]}"

    local opt
    OPTIND=1
    while getopts ":hVvqnlAd:r:c:" opt; do
        case "${opt}" in
            h) usage; LIB_QUIET_EXIT=1; exit "${EX_OK}" ;;
            V) echo "${SCRIPT_NAME} v${SCRIPT_VERSION} (lib ${LIB_VERSION})"; LIB_QUIET_EXIT=1; exit "${EX_OK}" ;;
            v) OPT_VERBOSE=1; LOG_LEVEL="${LOG_DEBUG}"; export LOG_LEVEL ;;
            q) LOG_LEVEL="${LOG_ERROR}"; export LOG_LEVEL ;;
            n) OPT_DRY_RUN=1 ;;
            l) OPT_LOCAL_ONLY=1 ;;
            A) OPT_NO_ALERT=1 ;;
            d) OPT_BACKUP_DIR="${OPTARG}" ;;
            r) OPT_RETENTION="${OPTARG}" ;;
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
    if [[ -n "${OPT_RETENTION}" ]] && { ! _is_uint "${OPT_RETENTION}" || (( OPT_RETENTION < 1 )); }; then
        die_usage "Option -r/--retention must be an integer >= 1 (got: '${OPT_RETENTION}')."
    fi
}

# -----------------------------------------------------------------------------
# KIỂM TRA ĐIỀU KIỆN TIÊN QUYẾT (Quyền, công cụ, PostgreSQL, khóa lock, ổ đĩa)
# -----------------------------------------------------------------------------
validate() {
    load_config "${CONFIG_FILE}" || die "${EX_PRECOND}" "Invalid configuration (${CONFIG_FILE})."

    if [[ -n "${OPT_BACKUP_DIR}" ]]; then BACKUP_DIR="${OPT_BACKUP_DIR}"; fi
    if [[ -n "${OPT_RETENTION}" ]]; then RETENTION_DAYS="${OPT_RETENTION}"; fi

    : "${DB_NAME:=labdb}" "${DB_PORT:=5432}"
    : "${APP_DIR:=/opt/labapp}" "${WEB_ROOT:=/var/www/status}"
    : "${BACKUP_DIR:=/var/backups/labapp}" "${RETENTION_DAYS:=7}"
    : "${DISK_THRESHOLD:=80}" "${MIN_FREE_MB:=500}"
    : "${REMOTE_HOST:=}" "${REMOTE_USER:=backupuser}"
    : "${REMOTE_DIR:=/srv/backup/lab-web01}" "${SSH_KEY:=/root/.ssh/backup_ed25519}"

    require_root
    require_cmds pg_dump pg_restore tar find df awk du sha256sum sudo
    if (( ! OPT_LOCAL_ONLY )); then require_cmds rsync ssh; fi

    # Chặn chạy trùng khi systemd timer và quản trị viên chạy cùng lúc
    acquire_lock "labapp-data"
    on_exit_register backup_on_exit

    # Kiểm tra cụm PostgreSQL sẵn sàng trước khi dump
    if command -v pg_isready &>/dev/null; then
        if ! pg_isready -h 127.0.0.1 -p "${DB_PORT}" -q; then
            local pg_msg="PostgreSQL tại 127.0.0.1:${DB_PORT} không phản hồi. Hủy sao lưu."
            notify_failure "Backup aborted - PostgreSQL down" "${pg_msg}"
            die "${EX_PRECOND}" "${pg_msg}"
        fi
    fi

    if [[ -e "${BACKUP_DIR}" ]]; then
        [[ -d "${BACKUP_DIR}" ]] || die "${EX_PRECOND}" "Đường dẫn '${BACKUP_DIR}' không phải là thư mục."
        local dir_uid dir_mode
        dir_uid="$(stat -c '%u' -- "${BACKUP_DIR}")"
        dir_mode="$(stat -c '%a' -- "${BACKUP_DIR}")"
        if (( dir_uid != 0 )) || (( (8#${dir_mode} & 8#022) != 0 )); then
            die "${EX_PRECOND}" "Thư mục '${BACKUP_DIR}' phải thuộc root và không cho phép group/others ghi (hiện tại: ${dir_mode}, uid=${dir_uid})."
        fi
    elif (( ! OPT_DRY_RUN )); then
        ensure_dir "${BACKUP_DIR}" "700" "root:root"
    fi

    # Kiểm tra dung lượng đĩa (% đã dùng và MB trống) -> thiếu thì báo động + thoát mã 3
    local used_pct free_mb
    used_pct="$(disk_usage_pct "${BACKUP_DIR}")"
    free_mb="$(disk_free_mb "${BACKUP_DIR}")"
    log_info "Kiểm tra ổ đĩa (${BACKUP_DIR}): đã dùng ${used_pct}% (ngưỡng <${DISK_THRESHOLD}%), trống ${free_mb}MB (tối thiểu ${MIN_FREE_MB}MB)."

    if (( free_mb < MIN_FREE_MB )) || (( DISK_THRESHOLD > 0 && DISK_THRESHOLD < 100 && used_pct >= DISK_THRESHOLD )); then
        local disk_msg="Không đủ dung lượng đĩa tại ${BACKUP_DIR}: đã dùng ${used_pct}% (ngưỡng ${DISK_THRESHOLD}%), trống ${free_mb}MB (tối thiểu ${MIN_FREE_MB}MB)."
        notify_failure "Backup aborted - Low disk space" "${disk_msg}"
        die "${EX_PRECOND}" "${disk_msg}"
    fi
}

# -----------------------------------------------------------------------------
# CÁC HÀM CHỨC NĂNG (Dump DB, Gom Web, Retention, Rsync VM2)
# -----------------------------------------------------------------------------

# Dump CSDL PostgreSQL vào thư mục tạm và kiểm tra file khác rỗng.
# Params: $1 (string) - Thư mục staging tạm.
dump_database() {
    local work_dir="$1"
    local dump_file="${work_dir}/labdb.dump"
    local db_size=""

    log_step "Đang dump cơ sở dữ liệu PostgreSQL '${DB_NAME}' (định dạng custom -Fc)..."
    (cd /tmp && sudo -u postgres pg_dump -Fc --no-owner --no-privileges "${DB_NAME}") \
        > "${dump_file}"

    if [[ ! -s "${dump_file}" ]]; then
        die "${EX_ERR}" "File dump CSDL labdb.dump bị rỗng!"
    fi
    db_size="$(du -h "${dump_file}" | awk '{print $1}')"
    log_ok "Dump CSDL '${DB_NAME}' thành công (${db_size})."
}

# Gom nội dung trang trạng thái tĩnh, mã nguồn ứng dụng và ghi metadata SHA256.
# Params: $1 (string) - Thư mục staging tạm; $2 (string) - Hostname máy chủ.
collect_web_and_metadata() {
    local work_dir="$1" host_label="$2"
    local dump_sha=""

    log_step "Đang thu thập nội dung web (${WEB_ROOT}) và mã nguồn app (${APP_DIR})..."
    mkdir -p "${work_dir}/web"

    if [[ -d "${WEB_ROOT}" ]]; then
        cp -a -- "${WEB_ROOT}" "${work_dir}/web/status"
        log_debug "Đã sao chép webroot tĩnh từ ${WEB_ROOT}."
    else
        log_warn "Không tìm thấy ${WEB_ROOT}, bỏ qua phần web tĩnh."
    fi

    if [[ -d "${APP_DIR}" ]]; then
        mkdir -p "${work_dir}/web/labapp"
        # Bỏ qua venv, cache Python và dev.db cũ để bản sao lưu gọn nhẹ
        tar --exclude='venv' --exclude='__pycache__' --exclude='*.pyc' --exclude='dev.db' \
            -cf - -C "${APP_DIR}" . | tar -xf - -C "${work_dir}/web/labapp"
        log_debug "Đã sao chép mã nguồn app từ ${APP_DIR}."
    else
        log_warn "Không tìm thấy ${APP_DIR}, bỏ qua mã nguồn app."
    fi

    local dump_sha="" notes_rows=""
    dump_sha="$(sha256sum "${work_dir}/labdb.dump" | awk '{print $1}')"
    notes_rows="$(pg_restore -f - -t notes --data-only "${work_dir}/labdb.dump" \
        | awk '/^COPY public\.notes /{flag=1; next} /^\\\.$/{flag=0} flag{c++} END{print c+0}')"
    if ! _is_uint "${notes_rows}"; then
        die "${EX_ERR}" "Không thể đếm số dòng bảng notes từ labdb.dump (kết quả: '${notes_rows}')."
    fi

    {
        printf 'TIMESTAMP=%s\n' "${TIMESTAMP}"
        printf 'HOSTNAME=%s\n' "${host_label}"
        printf 'DB_NAME=%s\n' "${DB_NAME}"
        printf 'DB_DUMP_SHA256=%s\n' "${dump_sha}"
        printf 'NOTES_ROWS=%s\n' "${notes_rows}"
    } > "${work_dir}/backup_info.txt"
    log_ok "Thu thập nội dung web, checksum SHA256 và NOTES_ROWS=${notes_rows} hoàn tất."
}

# Xóa các bản sao lưu cũ hơn RETENTION_DAYS ngày trên VM1.
prune_local_backups() {
    local dir="${BACKUP_DIR%/}"
    local -a expired=()
    local f pruned=0

    if [[ ! -d "${dir}" ]]; then
        log_debug "Thư mục ${dir} chưa tồn tại (dry-run), bỏ qua retention."
        return 0
    fi

    mapfile -t expired < <(
        find "${dir}" -maxdepth 1 -type f -name 'labapp_*.tar.gz' \
            -mtime +"${RETENTION_DAYS}" 2>/dev/null | LC_ALL=C sort
    )

    if (( ${#expired[@]} == 0 )); then
        log_info "Retention (VM1): không có bản sao lưu nào cũ hơn ${RETENTION_DAYS} ngày."
        return 0
    fi

    for f in "${expired[@]}"; do
        [[ -n "${f}" && "${f}" == "${dir}/"* ]] || continue
        log_info "Xóa bản sao lưu quá hạn (> ${RETENTION_DAYS} ngày): $(basename "${f}")"
        run_mut rm -f -- "${f}" "${dir}/.checksums/$(basename "${f}").sha256"
        pruned=$(( pruned + 1 ))
    done
    log_ok "Retention (VM1): đã xử lý xóa ${pruned} bản sao lưu quá hạn."
}

# Đồng bộ thư mục backup cục bộ sang VM2 qua rsync + SSH key (kèm --delete cho retention VM2).
sync_to_vm2() {
    if (( OPT_LOCAL_ONLY )); then
        log_info "Bật --local-only (-l): bỏ qua bước rsync sang VM2."
        return 0
    fi

    if [[ -z "${REMOTE_HOST}" || "${REMOTE_HOST}" == "100.x.x.x" ]]; then
        local host_msg="Biến REMOTE_HOST chưa được cấu hình IP thật của VM2 trong ${CONFIG_FILE}."
        notify_failure "Backup rsync failed - Missing REMOTE_HOST" "${host_msg}"
        die "${EX_PRECOND}" "${host_msg}"
    fi

    if [[ -d "${BACKUP_DIR%/}/.checksums" ]]; then
        run_mut ssh "${ssh_args[@]}" "${REMOTE_USER}@${REMOTE_HOST}" "mkdir -p -- '${REMOTE_DIR%/}/.checksums' && chmod 700 -- '${REMOTE_DIR%/}/.checksums'"
        run_mut rsync -az -e "${ssh_cmd}" "${BACKUP_DIR%/}/.checksums/" "${REMOTE_USER}@${REMOTE_HOST}:${REMOTE_DIR%/}/.checksums/"
    fi

    if [[ ! -r "${SSH_KEY}" ]]; then
        local key_msg="Không tìm thấy hoặc không đọc được khóa SSH: ${SSH_KEY}"
        notify_failure "Backup rsync failed - Missing SSH_KEY" "${key_msg}"
        die "${EX_PRECOND}" "${key_msg}"
    fi

    local -a ssh_args=(
        -i "${SSH_KEY}"
        -o BatchMode=yes
        -o ConnectTimeout=10
        -o StrictHostKeyChecking=accept-new
    )
    local ssh_cmd="ssh -i ${SSH_KEY} -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new"
    local src="${BACKUP_DIR%/}/"
    local dst="${REMOTE_USER}@${REMOTE_HOST}:${REMOTE_DIR%/}/"

    run_mut ssh "${ssh_args[@]}" "${REMOTE_USER}@${REMOTE_HOST}" "mkdir -p -- '${REMOTE_DIR%/}'"
    run_mut rsync -a \
        --include='labapp_*.tar.gz' \
        --exclude='*' \
        -e "${ssh_cmd}" \
        "${src}" "${dst}"

    if [[ -d "${BACKUP_DIR%/}/.checksums" ]]; then
        run_mut ssh "${ssh_args[@]}" "${REMOTE_USER}@${REMOTE_HOST}" \
            "mkdir -p -- '${REMOTE_DIR%/}/.checksums' && chmod 700 -- '${REMOTE_DIR%/}/.checksums'"
        run_mut rsync -a -e "${ssh_cmd}" \
            "${BACKUP_DIR%/}/.checksums/" "${REMOTE_USER}@${REMOTE_HOST}:${REMOTE_DIR%/}/.checksums/"
    fi

    log_info "Đang áp dụng chính sách lưu giữ (> ${RETENTION_DAYS} ngày) trên VM2..."
    run_mut ssh "${ssh_args[@]}" "${REMOTE_USER}@${REMOTE_HOST}" \
        "find '${REMOTE_DIR%/}' -maxdepth 1 -type f -name 'labapp_*.tar.gz' -mtime +${RETENTION_DAYS} -delete && \
        if [ -d '${REMOTE_DIR%/}/.checksums' ]; then \
        for s in '${REMOTE_DIR%/}/.checksums'/*.sha256; do \
            [ -e \"\$s\" ] || continue; \
            pkg=\"${REMOTE_DIR%/}/\$(basename \"\$s\" .sha256)\"; \
            [ -f \"\$pkg\" ] || rm -f -- \"\$s\"; \
        done; \
        fi"
    log_ok "Đồng bộ rsync và retention trên VM2 (${dst}) hoàn tất."
}

# -----------------------------------------------------------------------------
# LOGIC CHÍNH
# -----------------------------------------------------------------------------
run() {
    local host_label archive_name archive_path archive_size="" work_dir=""
    host_label="$(hostname -f 2>/dev/null || hostname)"
    archive_name="labapp_${TIMESTAMP}.tar.gz"
    archive_path="${BACKUP_DIR%/}/${archive_name}"

    log_section "Backup System - ${host_label} (${TIMESTAMP})"

    if (( OPT_DRY_RUN )); then
        log_warn "DRY-RUN mode: chỉ mô phỏng, không ghi hay xóa dữ liệu thật."
        log_step "[DRY-RUN] Sẽ dump DB '${DB_NAME}' + gom ${WEB_ROOT}, ${APP_DIR} -> ${archive_path}"
        log_step "[DRY-RUN] Kiểm tra retention (> ${RETENTION_DAYS} ngày)..."
        prune_local_backups
        log_step "[DRY-RUN] Kiểm tra đồng bộ rsync sang VM2..."
        sync_to_vm2
        _BACKUP_OK=1
        return 0
    fi

    work_dir="$(mktemp -d "${BACKUP_DIR%/}/.staging.XXXXXX")" \
        || die "${EX_ERR}" "Không thể tạo thư mục tạm trong ${BACKUP_DIR}."
    chmod 700 -- "${work_dir}"
    _TEMP_PATHS+=("${work_dir}")
    dump_database "${work_dir}"
    collect_web_and_metadata "${work_dir}" "${host_label}"

    local partial_path="${archive_path}.partial"
    _TEMP_PATHS+=("${partial_path}")

    log_step "Đang nén bản sao lưu thành ${archive_path}..."
    tar -czf "${partial_path}" -C "${work_dir}" .
    chmod 600 -- "${partial_path}"
    tar -tzf "${partial_path}" >/dev/null
    mv -f -- "${partial_path}" "${archive_path}"

    mkdir -p "${BACKUP_DIR%/}/.checksums" && chmod 700 "${BACKUP_DIR%/}/.checksums"
    sha256sum "${archive_path}" > "${BACKUP_DIR%/}/.checksums/${archive_name}.sha256"
    chmod 600 "${BACKUP_DIR%/}/.checksums/${archive_name}.sha256"

    archive_size="$(du -h "${archive_path}" | awk '{print $1}')"
    log_ok "Tạo và kiểm tra toàn vẹn file nén thành công: ${archive_name} (${archive_size})."

    log_step "Đang áp dụng chính sách lưu giữ (${RETENTION_DAYS} ngày) trên VM1..."
    prune_local_backups

    log_step "Đang đồng bộ bản sao lưu sang VM2..."
    sync_to_vm2

    _BACKUP_OK=1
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