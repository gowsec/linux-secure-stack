#!/usr/bin/env bash
# =============================================================================
# backup.sh (Phase 1 Draft) - Sao lưu nháp CSDL PostgreSQL (dump + nén + timestamp)
#
# Cách dùng:
#   sudo ./backup.sh [OPTIONS]
#
# Phụ trách : V4 - Đỗ Quỳnh (CSDL & Sao lưu)
# Tuân thủ  : contract.md (Mục 9) & scripts/template.sh + lib.sh v2.0.0
# Phạm vi Giai đoạn 1:
#   - Dump cơ sở dữ liệu PostgreSQL (labdb)
#   - Đóng gói nén .tar.gz gắn nhãn thời gian (labapp_YYYYmmdd_HHMMSS.tar.gz)
#   - Hỗ trợ chỉ định thư mục tạm qua -d/--dir để kiểm thử cục bộ
#
# Kế hoạch mở rộng ở Giai đoạn 2:
#   - Kiểm tra dung lượng đĩa trống + cảnh báo email (msmtp) và thoát mã 3
#   - Gom thêm nội dung web (/var/www/status) và mã nguồn ứng dụng (/opt/labapp)
#   - Chính sách lưu giữ (retention 7 ngày) trên cả VM1 và VM2
#   - Đồng bộ rsync qua SSH key sang VM2 (lab-backup01)
#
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
# THÔNG TIN SCRIPT & GIÁ TRỊ MẶC ĐỊNH
# -----------------------------------------------------------------------------
SCRIPT_NAME="$(basename "$0")"; readonly SCRIPT_NAME
readonly SCRIPT_VERSION="1.0.0"
readonly SCRIPT_DESC="Phase 1 draft: dump PostgreSQL (labdb) and compress with timestamp"

OPT_BACKUP_DIR=""
POSITIONAL_ARGS=()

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
    -n, --dry-run         Simulate actions without creating backup files
    -d, --dir DIR         Output backup directory (useful for temp dir testing)
    -c, --config FILE     Config file (default: ${CONFIG_FILE})

ENVIRONMENT
    LOG_LEVEL             0=silent 1=error 2=warn 3=info (default) 4=debug
    LOG_FILE              Log file (default: /var/log/ops-toolkit/backup.log)

EXAMPLES
    sudo ${SCRIPT_NAME} -d /tmp/v4-backup-test
    sudo ${SCRIPT_NAME} --dry-run -v -d /tmp/v4-backup-test

EXIT CODES
    0   Success
    1   General error
    2   Bad usage / invalid arguments
    3   Precondition failed (not root, missing command, PostgreSQL not ready)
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
# PARSE THAM SỐ (Dùng expand_long_opts + getopts chuẩn template.sh v2.0.0)
# -----------------------------------------------------------------------------
parse_args() {
    if ! expand_long_opts \
        help=h version=V verbose=v quiet=q dry-run=n dir=d: config=c: \
        -- "$@"; then
        usage >&2
        LIB_QUIET_EXIT=1
        exit "${EX_USAGE}"
    fi
    set -- "${EXPANDED_ARGS[@]}"

    local opt
    OPTIND=1
    while getopts ":hVvqnd:c:" opt; do
        case "${opt}" in
            h) usage; LIB_QUIET_EXIT=1; exit "${EX_OK}" ;;
            V) echo "${SCRIPT_NAME} v${SCRIPT_VERSION} (lib ${LIB_VERSION})"; LIB_QUIET_EXIT=1; exit "${EX_OK}" ;;
            v) OPT_VERBOSE=1; LOG_LEVEL="${LOG_DEBUG}"; export LOG_LEVEL ;;
            q) LOG_LEVEL="${LOG_ERROR}"; export LOG_LEVEL ;;
            n) OPT_DRY_RUN=1 ;;
            d) OPT_BACKUP_DIR="${OPTARG}" ;;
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
# KIỂM TRA ĐIỀU KIỆN
# -----------------------------------------------------------------------------
validate() {
    load_config "${CONFIG_FILE}" || die "${EX_PRECOND}" "Invalid configuration (${CONFIG_FILE})."

    if [[ -n "${OPT_BACKUP_DIR}" ]]; then
        BACKUP_DIR="${OPT_BACKUP_DIR}"
    fi

    : "${DB_NAME:=labdb}" "${DB_PORT:=5432}" "${BACKUP_DIR:=/var/backups/labapp}"

    require_root
    require_cmds pg_dump tar sudo du

    # Kiểm tra PostgreSQL sẵn sàng trước khi dump
    if command -v pg_isready &>/dev/null; then
        if ! pg_isready -h 127.0.0.1 -p "${DB_PORT}" -q; then
            die "${EX_PRECOND}" "PostgreSQL at 127.0.0.1:${DB_PORT} is not ready."
        fi
    fi

    if (( ! OPT_DRY_RUN )); then
        ensure_dir "${BACKUP_DIR}" "700" "root:root"
    fi
}

# -----------------------------------------------------------------------------
# LOGIC CHÍNH (Phase 1: Dump DB + Đóng gói nén gắn Timestamp)
# -----------------------------------------------------------------------------
run() {
    local host_label archive_name archive_path work_dir db_size archive_size
    host_label="$(hostname -f 2>/dev/null || hostname)"
    archive_name="labapp_${TIMESTAMP}.tar.gz"
    archive_path="${BACKUP_DIR%/}/${archive_name}"

    log_section "Backup Draft (Phase 1) - ${host_label} (${TIMESTAMP})"

    if (( OPT_DRY_RUN )); then
        log_warn "DRY-RUN mode: no files will be created."
        log_step "[DRY-RUN] Would dump PostgreSQL DB '${DB_NAME}' -> labdb.sql"
        log_step "[DRY-RUN] Would compress archive to: ${archive_path}"
        return 0
    fi

    # Tạo thư mục staging tạm (lib.sh tự động xóa khi script thoát)
    make_temp_dir work_dir

    # Bước 1: Dump CSDL PostgreSQL
    log_step "Dumping PostgreSQL database '${DB_NAME}'..."
    (cd /tmp && sudo -u postgres pg_dump --clean --if-exists --no-owner --no-privileges "${DB_NAME}") \
        > "${work_dir}/labdb.sql"

    if [[ ! -s "${work_dir}/labdb.sql" ]]; then
        die "${EX_ERR}" "Database dump file (labdb.sql) is empty."
    fi
    db_size="$(du -h "${work_dir}/labdb.sql" | awk '{print $1}')"
    log_ok "Database '${DB_NAME}' dumped successfully (${db_size})."

    # Ghi thông tin metadata cơ bản kèm theo bản dump
    {
        printf 'TIMESTAMP=%s\n' "${TIMESTAMP}"
        printf 'HOSTNAME=%s\n' "${host_label}"
        printf 'DB_NAME=%s\n' "${DB_NAME}"
        printf 'STAGE=phase1-draft\n'
    } > "${work_dir}/backup_info.txt"

    # Bước 2: Đóng gói nén .tar.gz gắn nhãn thời gian và kiểm tra tính toàn vẹn
    log_step "Compressing backup archive to ${archive_path}..."
    tar -czf "${archive_path}" -C "${work_dir}" .
    chmod 600 -- "${archive_path}"

    # Xác nhận file nén không bị hỏng
    tar -tzf "${archive_path}" >/dev/null
    archive_size="$(du -h "${archive_path}" | awk '{print $1}')"
    log_ok "Backup archive created and verified: ${archive_name} (${archive_size})."

    # TODO (Phase 2): kiểm tra dung lượng đĩa + alert, gom nội dung web, retention 7 ngày, rsync VM2
}

# -----------------------------------------------------------------------------
# HÀM MAIN (ĐIỂM VÀO)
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