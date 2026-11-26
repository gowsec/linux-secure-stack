#!/usr/bin/env bash
# =============================================================================
# template.sh - Khung chuẩn cho mọi script của linux-secure-stack
#
# Cách dùng: sao chép file này thành scripts/<tên-tool>.sh rồi sửa các phần
# đánh dấu [EDIT]. Mỗi tool (deploy, backup, restore, healthcheck, logrotate)
# phải xuất phát từ template này để đạt yêu cầu đề (mục 2.4 và 5.1):
#   - set -Eeuo pipefail (chữ E giúp trap ERR chạy cả bên trong hàm)
#   - trap ERR / EXIT / INT / TERM
#   - getopts (kèm tham số dài) và --help
#   - ghi log rõ ràng vào /var/log/ops-toolkit/<tên-tool>.log
#   - mã thoát: 0 OK | 1 lỗi | 2 sai tham số | 3 thiếu điều kiện | 130/143 tín hiệu
# =============================================================================
set -Eeuo pipefail
IFS=$'\n\t'

# -----------------------------------------------------------------------------
# NẠP THƯ VIỆN  (readlink -f: chạy được cả khi gọi qua symlink)
# -----------------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
# shellcheck source=lib.sh
source "${SCRIPT_DIR}/lib.sh"

# -----------------------------------------------------------------------------
# THÔNG TIN SCRIPT  [EDIT]
# -----------------------------------------------------------------------------
SCRIPT_NAME="$(basename "$0")"; readonly SCRIPT_NAME
readonly SCRIPT_VERSION="2.0.0"
readonly SCRIPT_DESC="Short one-line description of what this script does."

# -----------------------------------------------------------------------------
# GIÁ TRỊ MẶC ĐỊNH  (OPT_DRY_RUN / OPT_FORCE / OPT_VERBOSE đã được lib.sh khai báo)
# -----------------------------------------------------------------------------
OPT_OUTPUT=""                 # ví dụ tùy chọn có giá trị  [EDIT]
POSITIONAL_ARGS=()

# -----------------------------------------------------------------------------
# TRỢ GIÚP
# -----------------------------------------------------------------------------
usage() {
    cat <<EOF
${SCRIPT_NAME} v${SCRIPT_VERSION} - ${SCRIPT_DESC}

USAGE
    ${SCRIPT_NAME} [OPTIONS] [ARGS...]

OPTIONS
    -h, --help            Show this help message and exit
    -V, --version         Print version and exit
    -v, --verbose         Verbose / debug output
    -q, --quiet           Only print errors on the console (log file unaffected)
    -n, --dry-run         Simulate actions without making changes
    -f, --force           Skip confirmation prompts
    -o, --output FILE     Write output to FILE (default: stdout)
    -c, --config FILE     Config file (default: ${CONFIG_FILE})

ENVIRONMENT
    LOG_LEVEL             0=silent 1=error 2=warn 3=info (default) 4=debug
    LOG_FILE              Log file (default: /var/log/ops-toolkit/${SCRIPT_NAME%.sh}.log)
    LOG_NO_COLOR / NO_COLOR   Disable colours

EXAMPLES
    ${SCRIPT_NAME} -v
    ${SCRIPT_NAME} --dry-run --output=/tmp/out.txt
    sudo ${SCRIPT_NAME} --force

EXIT CODES
    0   Success
    1   General error
    2   Bad usage / invalid arguments
    3   Precondition failed (not root, disk full, missing command, bad config)
    130 Interrupted (Ctrl-C)
    143 Terminated (SIGTERM)
EOF
}

# Lỗi tham số: in thông báo + usage ra stderr, thoát mã 2
die_usage() {
    log_error "$*"
    usage >&2
    LIB_QUIET_EXIT=1
    exit "${EX_USAGE}"
}

# -----------------------------------------------------------------------------
# PARSE THAM SỐ  (getopts cho tham số ngắn; expand_long_opts đổi --long thành -s)
# -----------------------------------------------------------------------------
parse_args() {
    if ! expand_long_opts help=h version=V verbose=v quiet=q dry-run=n force=f output=o: config=c: -- "$@"; then
        usage >&2
        LIB_QUIET_EXIT=1
        exit "${EX_USAGE}"
    fi
    set -- "${EXPANDED_ARGS[@]}"
    local opt
    OPTIND=1
    while getopts ":hVvqnfo:c:" opt; do
        # shellcheck disable=SC2034  # Boilerplate defaults: used in derived scripts
        case "${opt}" in
            h) usage; LIB_QUIET_EXIT=1; exit "${EX_OK}" ;;
            V) echo "${SCRIPT_NAME} v${SCRIPT_VERSION} (lib ${LIB_VERSION})"; LIB_QUIET_EXIT=1; exit "${EX_OK}" ;;
            v) OPT_VERBOSE=1; LOG_LEVEL="${LOG_DEBUG}"; export LOG_LEVEL ;;
            q) LOG_LEVEL="${LOG_ERROR}"; export LOG_LEVEL ;;
            n) OPT_DRY_RUN=1 ;;
            f) OPT_FORCE=1 ;;
            o) OPT_OUTPUT="${OPTARG}" ;;
            c) CONFIG_FILE="${OPTARG}" ;;
            :) die_usage "Option -${OPTARG} requires an argument." ;;
            \?) die_usage "Unknown option: -${OPTARG}" ;;
        esac
    done
    shift $(( OPTIND - 1 ))
    # shellcheck disable=SC2034  # Boilerplate placeholder: used in derived scripts
    POSITIONAL_ARGS=("$@")
}

# -----------------------------------------------------------------------------
# KIỂM TRA ĐIỀU KIỆN TRƯỚC KHI LÀM VIỆC  [EDIT]
# -----------------------------------------------------------------------------
validate() {
    load_config "${CONFIG_FILE}" || die "${EX_PRECOND}" "Invalid configuration (${CONFIG_FILE})."
    # require_root
    # require_cmds curl systemctl
    # acquire_lock                       # chặn chạy trùng khi dùng timer
    # check_disk_space "${BACKUP_DIR}"   # thoát mã 3 nếu thiếu chỗ
}

# -----------------------------------------------------------------------------
# LOGIC CHÍNH  [EDIT]
#   - Lệnh làm thay đổi hệ thống: dùng run_mut (tự bỏ qua khi --dry-run)
#   - Dọn dẹp riêng: on_exit_register tên_hàm ;  file tạm: make_temp_file biến
# -----------------------------------------------------------------------------
run() {
    log_section "Starting ${SCRIPT_NAME} v${SCRIPT_VERSION}"

    if (( OPT_DRY_RUN )); then
        log_warn "DRY-RUN mode: no changes will be made."
    fi

    log_step "Doing the first thing..."
    # TODO: bước 1
    log_ok "Step 1 complete."

    log_step "Doing the second thing..."
    # TODO: bước 2
    log_ok "Step 2 complete."

    log_section "All steps completed successfully."
}

# -----------------------------------------------------------------------------
# ĐIỂM VÀO
#   Trap được cài ở đây (không phải ở đầu file) để khi file bị `source` trong
#   lúc kiểm thử thì shell của người kiểm thử không bị chiếm trap.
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

# Chỉ chạy khi thực thi trực tiếp (không chạy khi bị source)
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi