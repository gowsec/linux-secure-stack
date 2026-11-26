#!/usr/bin/env bash
# =============================================================================
# logrotate.sh - Xoay vòng, nén và dọn dẹp log cho linux-secure-stack
#
# Cách dùng:
#   sudo ./logrotate.sh [OPTIONS] [FILE...]
#
#   - Không truyền FILE: xoay toàn bộ *.log đang hoạt động trong /var/log/ops-toolkit
#     (hoặc thư mục chỉ định qua -d DIR).
#   - Có truyền FILE   : xoay đúng các file log được chỉ định (khớp lệnh gọi từ menu.sh
#     và yêu cầu xoay log bất kỳ trong contract.md).
#
# Mã thoát: 0 OK | 1 lỗi | 2 sai tham số | 3 thiếu điều kiện | 130/143 tín hiệu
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
# THÔNG TIN SCRIPT & GIÁ TRỊ MẶC ĐỊNH
# -----------------------------------------------------------------------------
SCRIPT_NAME="$(basename "$0")"; readonly SCRIPT_NAME
readonly SCRIPT_VERSION="2.0.0"
readonly SCRIPT_DESC="Rotate, compress, and prune log files for ops-toolkit"

OPT_LOG_DIR="/var/log/${TOOLKIT_NAME}"
OPT_KEEP=7                    # giữ N thế hệ đã xoay cho mỗi file log
OPT_MIN_SIZE=1                # bỏ qua file rỗng (0 byte) mặc định
OPT_COMPRESS=1                # 1 = nén gzip bản đã xoay, 0 = giữ nguyên
OPT_COPYTRUNCATE=0            # 1 = copy rồi truncate tại chỗ (giữ nguyên inode cho nginx/auditd)
OPT_POSTROTATE=""             # lệnh chạy sau khi xoay (vd: "systemctl reload nginx")

# -----------------------------------------------------------------------------
# TRỢ GIÚP
# -----------------------------------------------------------------------------
usage() {
    cat <<EOF
${SCRIPT_NAME} v${SCRIPT_VERSION} - ${SCRIPT_DESC}

USAGE
    ${SCRIPT_NAME} [OPTIONS] [FILE...]

OPTIONS
    -h, --help            Show this help message and exit
    -V, --version         Print version and exit
    -v, --verbose         Verbose / debug output
    -q, --quiet           Only print errors on the console (log file unaffected)
    -n, --dry-run         Simulate actions without making changes
    -d, --dir DIR         Target log directory when no FILE is given
                          (default: /var/log/${TOOLKIT_NAME})
    -k, --keep N          Number of rotated generations to keep per log (default: 7)
    -c, --config FILE     Config file (default: ${CONFIG_FILE})
    -s, --min-size BYTES  Only rotate files >= BYTES in size (default: 1)
    -z, --no-compress     Skip gzip compression of rotated logs
    -T, --copytruncate    Copy log file and truncate in place (keeps open inode)
    -P, --postrotate CMD  Run shell command after rotation before compressing

ARGUMENTS
    FILE...               Optional specific log file(s) to rotate. If omitted,
                          all active *.log files in DIR are rotated.

EXAMPLES
    sudo ${SCRIPT_NAME}
    sudo ${SCRIPT_NAME} -n -v
    sudo ${SCRIPT_NAME} -k 7 /var/log/ops-toolkit/menu.log
    sudo ${SCRIPT_NAME} -d /tmp/testlogs -k 3 -s 1024

EXIT CODES
    0   Success
    1   General error during rotation
    2   Bad usage / invalid arguments
    3   Precondition failed (missing directory/file, permission denied, lock held)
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
        help=h version=V verbose=v quiet=q dry-run=n \
        dir=d: keep=k: min-size=s: no-compress=z copytruncate=T postrotate=P: config=c: \
        -- "$@"; then
        usage >&2
        LIB_QUIET_EXIT=1
        exit "${EX_USAGE}"
    fi
    set -- "${EXPANDED_ARGS[@]}"

    local opt
    OPTIND=1
    while getopts ":hVvqnd:k:s:zTP:c:" opt; do
        case "${opt}" in
            h) usage; LIB_QUIET_EXIT=1; exit "${EX_OK}" ;;
            V) echo "${SCRIPT_NAME} v${SCRIPT_VERSION} (lib ${LIB_VERSION})"; LIB_QUIET_EXIT=1; exit "${EX_OK}" ;;
            v) OPT_VERBOSE=1; LOG_LEVEL="${LOG_DEBUG}"; export LOG_LEVEL ;;
            q) LOG_LEVEL="${LOG_ERROR}"; export LOG_LEVEL ;;
            n) OPT_DRY_RUN=1 ;;
            d) OPT_LOG_DIR="${OPTARG}" ;;
            k) OPT_KEEP="${OPTARG}" ;;
            s) OPT_MIN_SIZE="${OPTARG}" ;;
            z) OPT_COMPRESS=0 ;;
            c) CONFIG_FILE="${OPTARG}" ;;
            :) die_usage "Option -${OPTARG} requires an argument." ;;
            T) OPT_COPYTRUNCATE=1 ;;
            P) OPT_POSTROTATE="${OPTARG}" ;;
            \?) die_usage "Unknown option: -${OPTARG}" ;;
        esac
    done
    shift $(( OPTIND - 1 ))
    POSITIONAL_ARGS=("$@")

    if ! _is_uint "${OPT_KEEP}" || (( OPT_KEEP < 1 )); then
        die_usage "Option -k/--keep must be an integer >= 1 (got: '${OPT_KEEP}')."
    fi
    if ! _is_uint "${OPT_MIN_SIZE}"; then
        die_usage "Option -s/--min-size must be a non-negative integer (got: '${OPT_MIN_SIZE}')."
    fi
}

# -----------------------------------------------------------------------------
# KIỂM TRA ĐIỀU KIỆN TRƯỚC KHI CHẠY
# -----------------------------------------------------------------------------
validate() {
    load_config "${CONFIG_FILE}" || die "${EX_PRECOND}" "Invalid configuration (${CONFIG_FILE})."

    if (( OPT_COMPRESS == 1 )); then
        require_cmds gzip
    fi

    if (( ${#POSITIONAL_ARGS[@]} > 0 )); then
        local f parent
        for f in "${POSITIONAL_ARGS[@]}"; do
            if [[ ! -e "${f}" ]]; then
                die "${EX_PRECOND}" "Target log file not found: ${f}"
            fi
            if [[ ! -f "${f}" ]]; then
                die "${EX_PRECOND}" "Target path is not a regular file: ${f}"
            fi
            parent="$(dirname "${f}")"
            if [[ ! -w "${parent}" ]]; then
                die "${EX_PRECOND}" "No write permission on directory: ${parent} (try sudo)"
            fi
        done
    else
        if [[ ! -d "${OPT_LOG_DIR}" ]]; then
            die "${EX_PRECOND}" "Log directory not found: ${OPT_LOG_DIR}"
        fi
        if [[ ! -w "${OPT_LOG_DIR}" ]]; then
            die "${EX_PRECOND}" "No write permission on: ${OPT_LOG_DIR} (try sudo)"
        fi
    fi

    acquire_lock "logrotate"
}

# -----------------------------------------------------------------------------
# XOAY & DỌN DẸP LOG
# -----------------------------------------------------------------------------

# Tách phần tên gốc (bỏ đuôi .log nếu có) để đặt tên bản xoay nhất quán
_log_stem() {
    local base="$1"
    if [[ "${base}" == *.log ]]; then
        printf '%s' "${base%.log}"
    else
        printf '%s' "${base}"
    fi
}

# rotate_file FILE -> 0 nếu đã xoay, 1 nếu bỏ qua (do nhỏ hơn OPT_MIN_SIZE)
rotate_file() {
    local file="$1"
    local dir base stem rotated mode owner size seq=1
    dir="$(dirname "${file}")"
    base="$(basename "${file}")"
    stem="$(_log_stem "${base}")"

    if (( OPT_MIN_SIZE > 0 )); then
        size="$(stat -c '%s' -- "${file}" 2>/dev/null || echo 0)"
        if (( size < OPT_MIN_SIZE )); then
            log_debug "Skipping ${file} (${size} bytes < min ${OPT_MIN_SIZE} bytes)."
            return 1
        fi
    fi

    rotated="${dir}/${stem}.${TIMESTAMP}.log"
    while [[ -e "${rotated}" || -e "${rotated}.gz" ]]; do
        rotated="${dir}/${stem}.${TIMESTAMP}_${seq}.log"
        seq=$(( seq + 1 ))
    done

    mode="$(stat -c '%a' -- "${file}" 2>/dev/null || echo 640)"
    owner="$(stat -c '%u:%g' -- "${file}" 2>/dev/null || echo "0:0")"

    log_info "Rotating: ${file} -> $(basename "${rotated}")"
    if (( OPT_COPYTRUNCATE )); then
        run_mut cp -p -- "${file}" "${rotated}" || return 2
        run_mut truncate -s 0 -- "${file}" || return 2
    else
        run_mut mv -- "${file}" "${rotated}" || return 2
        run_mut touch -- "${file}" || return 2
        run_mut chmod "${mode}" -- "${file}" || return 2
        run_mut chown "${owner}" -- "${file}" || return 2
    fi

    if [[ -n "${OPT_POSTROTATE}" ]]; then
        log_debug "Running postrotate hook: ${OPT_POSTROTATE}"
        run_mut sh -c "${OPT_POSTROTATE}" || return 2
    fi

    if (( OPT_COMPRESS == 1 )); then
        log_debug "Compressing: $(basename "${rotated}")"
        run_mut gzip -f -- "${rotated}" || return 2
    fi
    return 0
}

# prune_old DIR STEM KEEP -> giữ KEEP bản mới nhất (theo mtime), xóa các bản cũ hơn
prune_old() {
    local dir="${1%/}" stem="$2" keep="$3"
    local -a old_files=()
    local f pruned=0

    # Nếu dir là "/" thì ${1%/} thành rỗng, khôi phục lại "/"
    if [[ -z "${dir}" ]]; then dir="/"; fi

    mapfile -t old_files < <(
        find "${dir}" -maxdepth 1 -type f \
            \( -name "${stem}.[0-9]*_[0-9]*.log" \
            -o -name "${stem}.[0-9]*_[0-9]*.log.gz" \
            -o -name "${stem}.[0-9]*_[0-9]*_*.log" \
            -o -name "${stem}.[0-9]*_[0-9]*_*.log.gz" \) \
            -printf '%T@ %p\n' 2>/dev/null \
            | LC_ALL=C sort -rn \
            | tail -n "+$(( keep + 1 ))" \
            | cut -d' ' -f2-
    )

    if (( ${#old_files[@]} == 0 )); then
        log_debug "No pruning needed for '${stem}' (<= ${keep} rotated file(s))."
        return 0
    fi

    for f in "${old_files[@]}"; do
        [[ -n "${f}" && "${f}" == "${dir}/"* ]] || continue   # chốt chặn: chỉ xóa bên trong đúng thư mục đích
        log_info "Pruning old log: $(basename "${f}")"
        run_mut rm -f -- "${f}"
        pruned=$(( pruned + 1 ))
    done
    log_debug "Pruned ${pruned} old log(s) for '${stem}'."
}

# -----------------------------------------------------------------------------
# LOGIC CHÍNH
# -----------------------------------------------------------------------------
run() {
    local -a targets=()
    local f dir base stem rotated_count=0 skipped_count=0 failed_count=0 rc=0

    if (( ${#POSITIONAL_ARGS[@]} > 0 )); then
        log_section "Log Rotation - ${#POSITIONAL_ARGS[@]} target file(s)"
        targets=("${POSITIONAL_ARGS[@]}")
    else
        log_section "Log Rotation - ${OPT_LOG_DIR}"
        while IFS= read -r f; do
            if [[ -n "${f}" ]]; then targets+=("${f}"); fi
        done < <(
            find "${OPT_LOG_DIR}" -maxdepth 1 -type f -name "*.log" \
                ! -name "*.[0-9]*_[0-9]*.log" \
                ! -name "*.[0-9]*_[0-9]*_*.log" \
                ! -name "*.[0-9]*_[0-9]*.log.gz" \
                ! -name "*.[0-9]*_[0-9]*_*.log.gz" \
                2>/dev/null | LC_ALL=C sort
        )
    fi

    if (( OPT_DRY_RUN )); then
        log_warn "DRY-RUN mode: no files will be modified."
    fi

    if (( ${#targets[@]} == 0 )); then
        log_info "No active .log files found to rotate."
        return 0
    fi

    log_step "Processing ${#targets[@]} log file(s) (keep=${OPT_KEEP}, compress=${OPT_COMPRESS})"

    for f in "${targets[@]}"; do
        dir="$(dirname "${f}")"
        base="$(basename "${f}")"
        stem="$(_log_stem "${base}")"

        rc=0
        rotate_file "${f}" || rc=$?
        if (( rc == 0 )); then
            rotated_count=$(( rotated_count + 1 ))
        elif (( rc == 1 )); then
            skipped_count=$(( skipped_count + 1 ))
        else
            failed_count=$(( failed_count + 1 ))
            log_error "Failed to rotate: ${f}"
        fi

        prune_old "${dir}" "${stem}" "${OPT_KEEP}"
    done

    log_step "Summary: rotated=${rotated_count}, skipped=${skipped_count}, failed=${failed_count}, keep<=${OPT_KEEP}"
    if (( failed_count > 0 )); then
        return "${EX_ERR}"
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
    validate
    run || exit $?
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi