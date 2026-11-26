#!/usr/bin/env bash
# =============================================================================
# lib.sh - Thư viện dùng chung cho bộ công cụ linux-secure-stack (ops-toolkit)
#
# Cách dùng trong mỗi script (đặt SAU dòng `set -Eeuo pipefail`):
#     SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
#     source "${SCRIPT_DIR}/lib.sh"
#
# Quy ước chung (theo contract.md):
#   - Log mặc định : /var/log/ops-toolkit/<tên-script>.log
#                    (không ghi được thì tự chuyển sang ~/.local/state/ops-toolkit)
#   - Cấu hình     : /etc/ops-toolkit/ops.conf  (dạng KEY=VALUE, xem ops.conf.example)
#   - Mã thoát     : 0 OK | 1 lỗi chung | 2 sai tham số | 3 thiếu điều kiện
#                    130 Ctrl-C | 143 SIGTERM
#   - Mọi script phải bật `set -Eeuo pipefail` (chữ E để trap ERR hoạt động
#     bên trong hàm) và cài trap bằng lib_on_err / lib_on_exit / lib_on_signal.
# =============================================================================
# shellcheck disable=SC2034
# Lý do tắt SC2034: nhiều biến/hằng ở file này là API của thư viện và chỉ được
# dùng ở các script khác (OPT_*, C_*, EX_*, HEALTH_*...), nên ShellCheck không
# thấy chỗ dùng trong chính file này.

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    echo "lib.sh là thư viện: hãy 'source' nó, đừng chạy trực tiếp." >&2
    exit 2
fi

# Tránh nạp hai lần
[[ -n "${_LIB_SH_LOADED:-}" ]] && return 0

if (( BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 4) )); then
    echo "lib.sh cần bash >= 4.4 (đang dùng: ${BASH_VERSION})." >&2
    return 1
fi
readonly _LIB_SH_LOADED=1

# -----------------------------------------------------------------------------
# HẰNG SỐ & BIẾN TOÀN CỤC
# -----------------------------------------------------------------------------
readonly LIB_VERSION="2.1.0"
readonly TOOLKIT_NAME="ops-toolkit"
readonly _LIB_SELF="${BASH_SOURCE[0]}"          # đường dẫn lib.sh như bash thấy
readonly _ROOT_PID="${BASHPID}"
TIMESTAMP="$(date +%Y%m%d_%H%M%S)"; readonly TIMESTAMP

# Tên script gọi lib (đáy của BASH_SOURCE), dùng đặt tên file log và lock
_CALLER_FILE="${BASH_SOURCE[-1]}"
_CALLER_NAME="${_CALLER_FILE##*/}"

# Mã thoát chuẩn
readonly EX_OK=0
readonly EX_ERR=1
readonly EX_USAGE=2
readonly EX_PRECOND=3
readonly EX_SIGINT=130
readonly EX_SIGTERM=143

# Mức log (số càng lớn càng chi tiết)
readonly LOG_SILENT=0
readonly LOG_ERROR=1
readonly LOG_WARN=2
readonly LOG_INFO=3
readonly LOG_DEBUG=4

LOG_LEVEL="${LOG_LEVEL:-${LOG_INFO}}"
if [[ ! "${LOG_LEVEL}" =~ ^[0-4]$ ]]; then LOG_LEVEL="${LOG_INFO}"; fi
LOG_DIR="${LOG_DIR:-/var/log/${TOOLKIT_NAME}}"
LOG_FILE="${LOG_FILE:-}"                         # rỗng = tự đặt theo tên script
LOG_NO_COLOR="${LOG_NO_COLOR:-${NO_COLOR:-}}"
CONFIG_FILE="${CONFIG_FILE:-/etc/${TOOLKIT_NAME}/ops.conf}"

# Cờ dùng chung cho mọi script (template.sh gán lại khi parse tham số)
OPT_VERBOSE="${OPT_VERBOSE:-0}"
OPT_DRY_RUN="${OPT_DRY_RUN:-0}"
OPT_FORCE="${OPT_FORCE:-0}"
LIB_QUIET_EXIT="${LIB_QUIET_EXIT:-0}"            # 1 = không in dòng Done/Failed khi thoát

_LOG_READY=0
_STEP_COUNTER=0
_START_SECONDS="${SECONDS}"
_ERR_REPORTED=0
_SIGNAL_NAME=""
_STACK_STR=""
_LOCK_FD=""
SPINNER_PID=""
declare -a _EXIT_HOOKS=()
declare -a _TEMP_PATHS=()
declare -a HEALTH_LINES=()
declare -a HEALTH_ISSUES=()
declare -a EXPANDED_ARGS=()

# -----------------------------------------------------------------------------
# MÀU SẮC (tự tắt khi stderr không phải terminal, hoặc có NO_COLOR/LOG_NO_COLOR)
# -----------------------------------------------------------------------------
_lib_colors() {
    if [[ -z "${LOG_NO_COLOR}" ]] && [[ -t 2 ]]; then
        C_RESET=$'\e[0m';   C_BOLD=$'\e[1m';    C_DIM=$'\e[2m'
        C_RED=$'\e[0;31m';  C_RED_B=$'\e[1;31m'
        C_YELLOW=$'\e[0;33m'; C_GREEN=$'\e[0;32m'; C_CYAN=$'\e[0;36m'
        C_BLUE=$'\e[0;34m'; C_MAGENTA=$'\e[0;35m'; C_WHITE=$'\e[1;37m'
    else
        C_RESET="" C_BOLD="" C_DIM="" C_RED="" C_RED_B=""
        C_YELLOW="" C_GREEN="" C_CYAN="" C_BLUE="" C_MAGENTA="" C_WHITE=""
    fi
}
_lib_colors

# -----------------------------------------------------------------------------
# LOGGING
# -----------------------------------------------------------------------------

# Chọn file log ở lần ghi đầu tiên (nên chạy --help không tạo thư mục log)
_lib_init_logfile() {
    _LOG_READY=1
    if [[ -n "${LOG_FILE}" ]]; then
        mkdir -p "$(dirname "${LOG_FILE}")" 2>/dev/null || true
        if [[ ! -e "${LOG_FILE}" ]]; then
            (umask 027 && : > "${LOG_FILE}") 2>/dev/null || true
        fi
        return 0
    fi
    local dir="${LOG_DIR}"
    if ! { mkdir -p "${dir}" 2>/dev/null && [[ -w "${dir}" ]]; }; then
        dir="${XDG_STATE_HOME:-${HOME:-/tmp}/.local/state}/${TOOLKIT_NAME}"
        if ! mkdir -p "${dir}" 2>/dev/null; then
            dir="${TMPDIR:-/tmp}/${TOOLKIT_NAME}-$(id -u)"
            mkdir -p "${dir}" 2>/dev/null || dir=""
        fi
    fi
    if [[ -n "${dir}" ]]; then
        chmod 750 "${dir}" 2>/dev/null || true
        LOG_DIR="${dir}"
        LOG_FILE="${dir}/${_CALLER_NAME%.sh}.log"
        if [[ ! -e "${LOG_FILE}" ]]; then
            (umask 027 && : > "${LOG_FILE}") 2>/dev/null || true
        fi
    fi
}

# Ghi một dòng (không màu) vào file log: TAG MESSAGE
_file_append() {
    if (( ! _LOG_READY )); then _lib_init_logfile; fi
    if [[ -n "${LOG_FILE}" ]]; then
        local ts
        printf -v ts '%(%Y-%m-%d %H:%M:%S)T' -1
        printf '%s [%s] [%s] %s\n' "${ts}" "$1" "${_CALLER_NAME%.sh}" "$2" \
            2>/dev/null >> "${LOG_FILE}" || true
    fi
}

# Vị trí (file:dòng) của lệnh gọi log trong code người dùng, bỏ qua frame của lib
_log_caller() {
    local i n="${#FUNCNAME[@]}"
    for (( i = 0; i < n - 1; i++ )); do
        if [[ "${BASH_SOURCE[i+1]}" != "${_LIB_SELF}" ]]; then
            printf '%s:%s' "${BASH_SOURCE[i+1]##*/}" "${BASH_LINENO[i]}"
            return 0
        fi
    done
    printf '?'
}

# _log_write LEVEL TAG COLOR MESSAGE...
_log_write() {
    local IFS=' '                  # IFS toàn cục của script là $'\n\t' -> "$*" phải nối bằng dấu cách
    local level="$1" tag="$2" color="$3"
    shift 3
    local msg="$*" ts where=""
    printf -v ts '%(%Y-%m-%d %H:%M:%S)T' -1
    if (( LOG_LEVEL >= LOG_DEBUG )); then where=" [$(_log_caller)]"; fi

    # Console (stderr): theo LOG_LEVEL
    if (( level <= LOG_LEVEL )); then
        printf '%s%s[%s]%s %s%s%s%s %s\n' \
            "${color}" "${C_BOLD}" "${tag}" "${C_RESET}" \
            "${C_DIM}" "${ts}" "${where}" "${C_RESET}" "${msg}" >&2
    fi
    # File log: luôn ghi từ INFO trở lên (kể cả khi console im lặng)
    local file_level="${LOG_LEVEL}"
    if (( file_level < LOG_INFO )); then file_level="${LOG_INFO}"; fi
    if (( level <= file_level )); then _file_append "${tag}" "${msg}"; fi
    return 0
}

log_debug() { _log_write "${LOG_DEBUG}" "DEBUG" "${C_DIM}"    "$@"; }
log_info()  { _log_write "${LOG_INFO}"  "INFO " "${C_CYAN}"   "$@"; }
log_ok()    { _log_write "${LOG_INFO}"  "OK   " "${C_GREEN}"  "$@"; }
log_warn()  { _log_write "${LOG_WARN}"  "WARN " "${C_YELLOW}" "$@"; }
log_error() { _log_write "${LOG_ERROR}" "ERROR" "${C_RED_B}"  "$@"; }

# Bí danh tiện dụng
log()   { log_info  "$@"; }
warn()  { log_warn  "$@"; }
error() { log_error "$@"; }

# die [MÃ_THOÁT] THÔNG_BÁO...   (mặc định mã 1; ví dụ: die 3 "Disk full")
die() {
    local IFS=' '
    local rc="${EX_ERR}"
    if [[ "${1:-}" =~ ^[0-9]+$ ]]; then rc="$1"; shift; fi
    log_error "$*"
    exit "${rc}"
}

# Banner cho một phần lớn của script
log_section() {
    local title="$*" line
    printf -v line '%*s' 60 ''
    line="${line// /─}"
    if (( LOG_LEVEL >= LOG_INFO )); then
        printf '\n%s%s%s%s\n'   "${C_BOLD}" "${C_BLUE}" "${line}" "${C_RESET}" >&2
        printf '%s%s  ▶  %s%s\n' "${C_BOLD}" "${C_WHITE}" "${title}" "${C_RESET}" >&2
        printf '%s%s%s%s\n\n'   "${C_BOLD}" "${C_BLUE}" "${line}" "${C_RESET}" >&2
    fi
    _file_append "INFO " "== ${title} =="
}

# Đánh số các bước tuần tự
log_step() {
    _STEP_COUNTER=$(( _STEP_COUNTER + 1 ))
    if (( LOG_LEVEL >= LOG_INFO )); then
        printf '%s%s[Step %d]%s %s\n' "${C_MAGENTA}" "${C_BOLD}" "${_STEP_COUNTER}" "${C_RESET}" "$*" >&2
    fi
    _file_append "STEP " "[${_STEP_COUNTER}] $*"
}

# -----------------------------------------------------------------------------
# TRAP HANDLERS  (cài trong main() của mỗi script, xem template.sh)
#   trap 'lib_on_err "$?" "${LINENO}" "${BASH_COMMAND}"' ERR
#   trap 'lib_on_exit "$?"' EXIT
#   trap 'lib_on_signal INT 2' INT
#   trap 'lib_on_signal TERM 15' TERM
# -----------------------------------------------------------------------------

# Dựng chuỗi call-stack (bỏ frame của lib và frame top-level 'main' mặc định của Bash)
_lib_stack() {
    local i n="${#FUNCNAME[@]}" out="" count=0
    for (( i = 1; i < n && count < 8; i++ )); do
        if [[ "${BASH_SOURCE[i]}" == "${_LIB_SELF}" ]]; then continue; fi
        if (( i == n - 1 )) && [[ "${FUNCNAME[i]}" == "main" ]]; then continue; fi
        out+="${FUNCNAME[i]}() <- "
        count=$(( count + 1 ))
    done
    _STACK_STR="${out% <- }"
}

# ERR: báo lỗi kèm file:dòng, lệnh và call-stack (chỉ báo một lần ở shell gốc)
lib_on_err() {
    local rc="$1" line="$2" cmd="$3"
    local src="${BASH_SOURCE[1]##*/}"
    if [[ "${BASHPID}" != "${_ROOT_PID}" ]]; then return 0; fi
    if (( _ERR_REPORTED )); then return 0; fi
    _ERR_REPORTED=1
    log_error "Command failed (rc=${rc}) at ${src}:${line}: ${cmd}"
    _lib_stack
    if [[ -n "${_STACK_STR}" ]]; then log_error "Call stack: ${_STACK_STR}"; fi
    return 0
}

# INT/TERM: ghi nhớ tín hiệu rồi exit (EXIT trap sẽ dọn dẹp và báo cáo)
lib_on_signal() {
    local name="$1" num="$2"
    trap - INT TERM
    _SIGNAL_NAME="${name}"
    if [[ "${name}" == "INT" ]]; then echo >&2; fi
    exit $(( 128 + num ))
}

# Đăng ký hàm dọn dẹp chạy khi script thoát: on_exit_register tên_hàm
on_exit_register() { _EXIT_HOOKS+=("$1"); }

_run_exit_hooks() {
    local hook
    if (( ${#_EXIT_HOOKS[@]} > 0 )); then
        for hook in "${_EXIT_HOOKS[@]}"; do
            "${hook}" || log_warn "Exit hook failed: ${hook}"
        done
    fi
}

_cleanup_temp() {
    local p
    if (( ${#_TEMP_PATHS[@]} > 0 )); then
        for p in "${_TEMP_PATHS[@]}"; do
            if [[ -n "${p}" ]]; then rm -rf -- "${p}" 2>/dev/null || true; fi
        done
    fi
}

# EXIT: dừng spinner, chạy hook, xóa file tạm, in tổng kết (rc là mã thoát gốc)
lib_on_exit() {
    local rc="${1:-0}"
    trap - ERR
    trap '' INT TERM
    set +e
    local el=$(( SECONDS - _START_SECONDS ))
    spinner_stop
    _run_exit_hooks
    _cleanup_temp
    if (( LIB_QUIET_EXIT )); then return 0; fi
    case "${rc}" in
        0)   log_ok    "Done. ($(elapsed "${el}"))" ;;
        130) log_warn  "Interrupted by SIG${_SIGNAL_NAME:-INT}. ($(elapsed "${el}"))" ;;
        143) log_warn  "Terminated by SIG${_SIGNAL_NAME:-TERM}. ($(elapsed "${el}"))" ;;
        *)   log_error "Failed with exit code ${rc}. ($(elapsed "${el}"))" ;;
    esac
    return 0
}

# -----------------------------------------------------------------------------
# KIỂM TRA ĐIỀU KIỆN (GUARDS)
# -----------------------------------------------------------------------------
require_root() {
    if (( EUID != 0 )); then die "${EX_PRECOND}" "This script must be run as root (use sudo)."; fi
}

require_non_root() {
    if (( EUID == 0 )); then die "${EX_PRECOND}" "Do NOT run this script as root."; fi
}

require_cmds() {
    local IFS=' '
    local cmd missing=()
    for cmd in "$@"; do
        if ! command -v "${cmd}" &>/dev/null; then missing+=("${cmd}"); fi
    done
    if (( ${#missing[@]} > 0 )); then
        die "${EX_PRECOND}" "Missing required commands: ${missing[*]}"
    fi
}

require_var() {
    local var_name="$1"
    if [[ -z "${!var_name:-}" ]]; then
        die "${EX_PRECOND}" "Required variable \$${var_name} is not set or empty."
    fi
}

require_file() {
    if [[ ! -r "$1" ]]; then die "${EX_PRECOND}" "Required file not readable: $1"; fi
}

require_dir() {
    if [[ ! -d "$1" ]]; then die "${EX_PRECOND}" "Required directory not found: $1"; fi
}

# -----------------------------------------------------------------------------
# TƯƠNG TÁC NGƯỜI DÙNG
# -----------------------------------------------------------------------------
_is_interactive() { [[ -t 0 && -t 2 ]]; }

# ask_yes_no PROMPT [y|n]  -> 0 = yes, 1 = no
#   --force (OPT_FORCE=1) tự trả lời yes; không có terminal thì dùng giá trị mặc định
ask_yes_no() {
    local prompt="$1" default="${2:-y}" hint answer=""
    if [[ "${default,,}" == "y" ]]; then hint="[Y/n]"; else hint="[y/N]"; fi
    if (( OPT_FORCE )); then
        log_debug "--force: auto-yes for: ${prompt}"
        return 0
    fi
    if ! _is_interactive; then
        log_warn "No terminal: using default '${default}' for: ${prompt}"
        if [[ "${default,,}" == "y" ]]; then return 0; fi
        return 1
    fi
    printf '%s%s %s: %s' "${C_BOLD}" "${prompt}" "${hint}" "${C_RESET}" >&2
    if ! read -r answer; then echo >&2; return 1; fi
    answer="${answer:-${default}}"
    if [[ "${answer,,}" == y* ]]; then return 0; fi
    return 1
}

# ask_confirm_word PROMPT TỪ  -> bắt gõ đúng TỪ (dùng cho thao tác phá hủy như restore)
ask_confirm_word() {
    local prompt="$1" word="$2" answer=""
    if (( OPT_FORCE )); then return 0; fi
    if ! _is_interactive; then return 1; fi
    printf '%s%s (gõ "%s" để xác nhận): %s' "${C_BOLD}" "${prompt}" "${word}" "${C_RESET}" >&2
    if ! read -r answer; then echo >&2; return 1; fi
    if [[ "${answer}" == "${word}" ]]; then return 0; fi
    return 1
}

# ask_input PROMPT TÊN_BIẾN [mặc định]
ask_input() {
    local prompt="$1" var_name="$2" default="${3:-}" hint="" answer=""
    if [[ ! "${var_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
        die "${EX_ERR}" "ask_input: invalid variable name '${var_name}'"
    fi
    if [[ -n "${default}" ]]; then hint=" [${default}]"; fi
    if ! _is_interactive; then
        if [[ -n "${default}" ]]; then printf -v "${var_name}" '%s' "${default}"; return 0; fi
        log_error "Input required but no terminal available: ${prompt}"
        return 1
    fi
    printf '%s%s%s: %s' "${C_BOLD}" "${prompt}" "${hint}" "${C_RESET}" >&2
    if ! read -r answer; then echo >&2; return 1; fi
    answer="${answer:-${default}}"
    printf -v "${var_name}" '%s' "${answer}"
}

# ask_secret PROMPT TÊN_BIẾN  (không hiện ký tự gõ)
ask_secret() {
    local prompt="$1" var_name="$2" answer=""
    if [[ ! "${var_name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
        die "${EX_ERR}" "ask_secret: invalid variable name '${var_name}'"
    fi
    if ! _is_interactive; then log_error "Secret required but no terminal available."; return 1; fi
    printf '%s%s: %s' "${C_BOLD}" "${prompt}" "${C_RESET}" >&2
    if ! read -r -s answer; then echo >&2; return 1; fi
    echo >&2
    printf -v "${var_name}" '%s' "${answer}"
}

# -----------------------------------------------------------------------------
# PHÁT HIỆN HỆ ĐIỀU HÀNH
# -----------------------------------------------------------------------------
detect_os() {
    OS_ID="unknown"; OS_VERSION="unknown"; OS_NAME="unknown"
    if [[ -r /etc/os-release ]]; then
        # Đọc trong subshell để không làm bẩn biến của script (NAME, ID, VERSION...)
        IFS='|' read -r OS_ID OS_VERSION OS_NAME < <(
            # shellcheck source=/dev/null
            . /etc/os-release
            printf '%s|%s|%s\n' "${ID:-unknown}" "${VERSION_ID:-unknown}" "${NAME:-unknown}"
        )
    fi
}

is_ubuntu() { [[ "${OS_ID:-}" == "ubuntu" ]]; }
is_debian() { [[ "${OS_ID:-}" == "debian" ]]; }
is_centos() { [[ "${OS_ID:-}" == "centos" ]]; }

# -----------------------------------------------------------------------------
# FILE & THƯ MỤC
# -----------------------------------------------------------------------------

# Sao lưu file trước khi sửa: file -> file.bak.<timestamp>
backup_file() {
    local file="$1" backup="${1}.bak.${TIMESTAMP}"
    if [[ -f "${file}" ]]; then
        cp -a -- "${file}" "${backup}"
        log_info "Backed up: ${file} -> ${backup}"
    fi
}

# ensure_dir THƯ_MỤC [mode=755] [owner[:group]]
ensure_dir() {
    local dir="$1" mode="${2:-755}" owner="${3:-}"
    mkdir -p -- "${dir}"
    chmod "${mode}" -- "${dir}"
    if [[ -n "${owner}" ]]; then chown "${owner}" -- "${dir}"; fi
}

# Thêm dòng vào file nếu chưa có
append_once() {
    local line="$1" file="$2"
    if ! grep -qxF -- "${line}" "${file}" 2>/dev/null; then
        printf '%s\n' "${line}" >> "${file}"
    fi
}

# Tạo file/thư mục tạm, tự xóa khi script thoát. Gán đường dẫn vào biến TÊN_BIẾN
#   make_temp_file tmp ; make_temp_dir workdir
make_temp_file() {
    local __var="$1" __path
    __path="$(mktemp "${TMPDIR:-/tmp}/${TOOLKIT_NAME}.XXXXXX")" \
        || die "${EX_ERR}" "mktemp failed"
    _TEMP_PATHS+=("${__path}")
    printf -v "${__var}" '%s' "${__path}"
}

make_temp_dir() {
    local __var="$1" __path
    __path="$(mktemp -d "${TMPDIR:-/tmp}/${TOOLKIT_NAME}.XXXXXX")" \
        || die "${EX_ERR}" "mktemp -d failed"
    _TEMP_PATHS+=("${__path}")
    printf -v "${__var}" '%s' "${__path}"
}

# set_config_value KEY VALUE FILE [sep=" "]
#   Thay (hoặc thêm) dòng "KEY<sep>VALUE". Chỉ sửa dòng đang hoạt động (không
#   đụng dòng comment) và không dùng sed nên không lo ký tự đặc biệt trong VALUE.
#   Với sshd: nên ghi vào file drop-in /etc/ssh/sshd_config.d/01-hardening.conf
#   (file trong sshd_config.d được nạp trước và "giá trị đầu tiên thắng").
set_config_value() {
    local key="$1" value="$2" file="$3" sep="${4:- }"
    local line trimmed found=0 tmp
    if (( OPT_DRY_RUN )); then
        log_warn "DRY-RUN: would set '${key}${sep}${value}' in ${file}"
        return 0
    fi
    mkdir -p -- "$(dirname "${file}")"
    if [[ ! -e "${file}" ]]; then : > "${file}"; fi
    make_temp_file tmp
    while IFS= read -r line || [[ -n "${line}" ]]; do
        trimmed="${line#"${line%%[![:space:]]*}"}"
        if [[ "${trimmed}" == "${key}${sep}"* ]]; then
            printf '%s%s%s\n' "${key}" "${sep}" "${value}" >> "${tmp}"
            found=1
        else
            printf '%s\n' "${line}" >> "${tmp}"
        fi
    done < "${file}"
    if (( ! found )); then printf '%s%s%s\n' "${key}" "${sep}" "${value}" >> "${tmp}"; fi
    cat -- "${tmp}" > "${file}"     # ghi đè nội dung, giữ nguyên quyền/chủ sở hữu
    log_debug "Config set: ${key}${sep}${value} (${file})"
}

# -----------------------------------------------------------------------------
# CHẠY LỆNH
# -----------------------------------------------------------------------------

# run_cmd LỆNH...  : luôn chạy, ghi log, trả mã lỗi gốc (KHÔNG tự exit)
run_cmd() {
    local IFS=' '
    local rc=0
    log_debug "Running: $*"
    "$@" || rc=$?
    if (( rc != 0 )); then log_error "Command failed (rc=${rc}): $*"; fi
    return "${rc}"
}

# run_mut LỆNH...  : như run_cmd nhưng tôn trọng --dry-run (dùng cho lệnh làm thay đổi hệ thống)
run_mut() {
    local IFS=' '
    if (( OPT_DRY_RUN )); then
        log_warn "DRY-RUN: would run: $*"
        return 0
    fi
    run_cmd "$@"
}

# -----------------------------------------------------------------------------
# SYSTEMD, CỔNG, HTTP
# -----------------------------------------------------------------------------
service_is_active()  { systemctl is-active --quiet "$1" 2>/dev/null; }
service_is_enabled() { systemctl is-enabled --quiet "$1" 2>/dev/null; }

service_enable_start() {
    local svc="$1"
    run_mut systemctl enable --now "${svc}" && log_ok "Service enabled & started: ${svc}"
}

service_restart() {
    local svc="$1"
    run_mut systemctl restart "${svc}" && log_ok "Service restarted: ${svc}"
}

service_reload() {
    local svc="$1"
    run_mut systemctl reload "${svc}" && log_ok "Service reloaded: ${svc}"
}

# Cổng TCP có đang lắng nghe không; nếu truyền BIND (vd 127.0.0.1) thì khớp chính xác BIND:PORT
port_is_listening() {
    local port="$1" bind="${2:-}"
    command -v ss &>/dev/null || return 1
    ss -tlnH 2>/dev/null | awk -v port="${port}" -v bind="${bind}" '
        bind != "" { if ($4 == bind ":" port) f = 1; next }
        { n = split($4, a, ":"); if (a[n] == port) f = 1 }
        END { exit !f }'
}

# wait_for_port CỔNG [timeout=30] [interval=1]
wait_for_port() {
    local port="$1" timeout="${2:-30}" interval="${3:-1}" waited=0
    while (( waited < timeout )); do
        if port_is_listening "${port}"; then return 0; fi
        sleep "${interval}"
        waited=$(( waited + interval ))
    done
    return 1
}

# http_check URL [mã mong đợi=200] [Host header]  -> 0 đúng, 1 sai, 2 không có curl
http_check() {
    local url="$1" expect="${2:-200}" host="${3:-}" code=""
    command -v curl &>/dev/null || return 2
    local -a args=(-ksS -o /dev/null -w '%{http_code}' --max-time 10)
    if [[ -n "${host}" ]]; then args+=(-H "Host: ${host}"); fi
    code="$(curl "${args[@]}" "${url}" 2>/dev/null || true)"
    if [[ "${code}" == "${expect}" ]]; then return 0; fi
    return 1
}

wait_for_network() {
    local retries="${1:-12}" interval="${2:-5}" host="${3:-8.8.8.8}" i
    log_info "Waiting for network connectivity..."
    for (( i = 0; i < retries; i++ )); do
        if ping -c1 -W2 "${host}" &>/dev/null; then log_ok "Network is up."; return 0; fi
        sleep "${interval}"
    done
    die "${EX_PRECOND}" "No network after $(( retries * interval ))s."
}

# -----------------------------------------------------------------------------
# CẤU HÌNH  (/etc/ops-toolkit/ops.conf)
#   Thứ tự ưu tiên: biến môi trường  >  file ops.conf  >  giá trị mặc định (theo contract)
#   File được PARSE (không `source`) và chỉ nhận các khóa trong CONFIG_KEYS,
#   nên một file cấu hình sai/độc hại không thể chạy lệnh hay ghi đè PATH.
# -----------------------------------------------------------------------------
readonly -a CONFIG_KEYS=(
    CPU_THRESHOLD RAM_THRESHOLD DISK_THRESHOLD MIN_FREE_MB
    ALERT_EMAIL ALERT_FROM ALERT_COOLDOWN
    WEB_SERVICE APP_SERVICE DB_SERVICE CHECK_SERVICES CHECK_PORTS
    APP_PORT DB_PORT HEALTH_URL HEALTH_URL_HOST
    APP_DIR WEB_ROOT NGINX_SITES_DIR DB_NAME DB_USER
    APP_USER APP_GROUP APP_HOST HTTPS_PORT ENV_FILE
    BACKUP_DIR RETENTION_DAYS REMOTE_HOST REMOTE_USER REMOTE_DIR SSH_KEY
)
_CONFIG_LOADED_FROM=""

_is_uint() { [[ "${1:-}" =~ ^[0-9]+$ ]]; }

# File cấu hình phải thuộc root (hoặc người đang chạy) và không ai khác được ghi
_config_perms_ok() {
    local f="$1" uid mode
    uid="$(stat -c '%u' -- "${f}")"
    mode="$(stat -c '%a' -- "${f}")"
    if (( uid != 0 && uid != EUID )); then return 1; fi
    if (( (8#${mode} & 8#022) != 0 )); then return 1; fi
    return 0
}

# _config_parse FILE NAMEREF_TẬP_KHÓA_ĐÃ_CÓ_TRONG_ENV
_config_parse() {
    local f="$1"
    local -n _env_ref="$2"
    local line key val k known lineno=0 rc=0
    local re_kv='^[[:space:]]*([A-Z][A-Z0-9_]*)[[:space:]]*=[[:space:]]*(.*)$'
    local re_dq='^"(.*)"$' re_sq="^'(.*)'\$"
    while IFS= read -r line || [[ -n "${line}" ]]; do
        lineno=$(( lineno + 1 ))
        line="${line%$'\r'}"
        if [[ "${line}" =~ ^[[:space:]]*(#|$) ]]; then continue; fi
        if [[ "${line}" =~ ${re_kv} ]]; then
            key="${BASH_REMATCH[1]}"
            val="${BASH_REMATCH[2]}"
            val="${val%"${val##*[![:space:]]}"}"
            if [[ "${val}" =~ ${re_dq} ]] || [[ "${val}" =~ ${re_sq} ]]; then val="${BASH_REMATCH[1]}"; fi
            known=0
            for k in "${CONFIG_KEYS[@]}"; do
                if [[ "${k}" == "${key}" ]]; then known=1; break; fi
            done
            if (( ! known )); then
                log_warn "${f}:${lineno}: unknown key '${key}' ignored."
            elif [[ -z "${_env_ref[${key}]+x}" ]]; then
                printf -v "${key}" '%s' "${val}"
            fi
        else
            log_warn "${f}:${lineno}: malformed line ignored."
            rc=1
        fi
    done < "${f}"
    return "${rc}"
}

# load_config [file]  -> 0 OK, 1 cấu hình lỗi (đã log; caller quyết định có thoát không)
#   Mặc định theo contract: CPU 90%, RAM 85%, DISK 80%, retention 7 ngày...
load_config() {
    local cfg="${1:-${CONFIG_FILE}}" rc=0 key
    if [[ "${_CONFIG_LOADED_FROM}" == "${cfg}" ]]; then return 0; fi

    local -A from_env=()
    for key in "${CONFIG_KEYS[@]}"; do
        if [[ -n "${!key+x}" ]]; then from_env["${key}"]=1; fi
    done

    if [[ -f "${cfg}" ]]; then
        if _config_perms_ok "${cfg}"; then
            _config_parse "${cfg}" from_env || rc=1
            log_debug "Loaded config: ${cfg}"
        else
            log_error "Refusing to load ${cfg}: must be owned by root (or you) and not group/world-writable (chmod 644)."
            rc=1
        fi
    else
        log_warn "Config file not found (${cfg}); using built-in defaults."
    fi

    local -A defaults=(
        [CPU_THRESHOLD]=90 [RAM_THRESHOLD]=85 [DISK_THRESHOLD]=80 [MIN_FREE_MB]=500
        [ALERT_EMAIL]="" [ALERT_FROM]="" [ALERT_COOLDOWN]=3600
        [WEB_SERVICE]="nginx" [APP_SERVICE]="labapp" [DB_SERVICE]="postgresql"
        [APP_PORT]=8000 [DB_PORT]=5432 [HEALTH_URL_HOST]=""
        [APP_DIR]="/opt/labapp" [WEB_ROOT]="/var/www/status"
        [NGINX_SITES_DIR]="/etc/nginx/sites-available"
        [DB_NAME]="labdb" [DB_USER]="labapp"
        [APP_USER]="labapp" [APP_GROUP]="labapp"
        [APP_HOST]="app.lab.local" [HTTPS_PORT]=443 [ENV_FILE]="/etc/labapp/labapp.env"
        [BACKUP_DIR]="/var/backups/labapp" [RETENTION_DAYS]=7
        [REMOTE_HOST]="" [REMOTE_USER]="backupuser"
        [REMOTE_DIR]="/srv/backup/lab-web01" [SSH_KEY]="/root/.ssh/backup_ed25519"
    )
    for key in "${!defaults[@]}"; do
        if [[ -z "${!key+x}" ]]; then printf -v "${key}" '%s' "${defaults[${key}]}"; fi
    done
    # Giá trị suy ra từ các khóa khác
    if [[ -z "${CHECK_SERVICES+x}" ]]; then CHECK_SERVICES="${WEB_SERVICE} ${APP_SERVICE} ${DB_SERVICE}"; fi
    # shellcheck disable=SC2153
    if [[ -z "${CHECK_PORTS+x}" ]];    then CHECK_PORTS="80 443 ${APP_PORT} ${DB_PORT}"; fi
    if [[ -z "${HEALTH_URL+x}" ]];     then HEALTH_URL="http://127.0.0.1:${APP_PORT}/health"; fi

    # Kiểm tra giá trị số
    for key in CPU_THRESHOLD RAM_THRESHOLD DISK_THRESHOLD; do
        if ! _is_uint "${!key}" || (( ${!key} < 1 || ${!key} > 100 )); then
            log_error "Config ${key}='${!key}' must be an integer 1-100."; rc=1
        fi
    done
    for key in MIN_FREE_MB RETENTION_DAYS; do
        if ! _is_uint "${!key}" || (( ${!key} < 1 )); then
            log_error "Config ${key}='${!key}' must be a positive integer."; rc=1
        fi
    done
    for key in APP_PORT DB_PORT; do
        if ! _is_uint "${!key}" || (( ${!key} < 1 || ${!key} > 65535 )); then
            log_error "Config ${key}='${!key}' must be a port number 1-65535."; rc=1
        fi
    done

    _CONFIG_LOADED_FROM="${cfg}"
    return "${rc}"
}

# -----------------------------------------------------------------------------
# SỐ LIỆU HỆ THỐNG & KIỂM TRA ĐĨA
# -----------------------------------------------------------------------------

# % CPU đang dùng, lấy mẫu /proc/stat trong [interval=1] giây
cpu_usage_pct() {
    local interval="${1:-1}"
    local IFS=' '
    local -a a b
    read -r -a a < <(head -n 1 /proc/stat)
    sleep "${interval}"
    read -r -a b < <(head -n 1 /proc/stat)
    local i t1=0 t2=0
    for (( i = 1; i <= 8; i++ )); do
        t1=$(( t1 + ${a[i]:-0} ))
        t2=$(( t2 + ${b[i]:-0} ))
    done
    local idle1=$(( ${a[4]:-0} + ${a[5]:-0} )) idle2=$(( ${b[4]:-0} + ${b[5]:-0} ))
    local dt=$(( t2 - t1 )) di=$(( idle2 - idle1 ))
    if (( dt <= 0 )); then printf '0\n'; return 0; fi
    printf '%d\n' $(( (100 * (dt - di)) / dt ))
}

# % RAM đang dùng (không tính cache)
ram_usage_pct() {
    awk '
        /^MemTotal:/     { t = $2 }
        /^MemAvailable:/ { a = $2; have = 1 }
        /^MemFree:/      { f = $2 }
        /^Buffers:/      { b = $2 }
        /^Cached:/       { c = $2 }
        END {
            if (t <= 0) { print 0; exit }
            if (!have) a = f + b + c
            printf "%d\n", (t - a) * 100 / t
        }' /proc/meminfo
}

# % dung lượng đã dùng của phân vùng chứa PATH (mặc định /; tự lùi về thư mục cha nếu PATH chưa tạo)
disk_usage_pct() {
    local p="${1:-/}"
    while [[ ! -e "${p}" && "${p}" != "/" && "${p}" != "." ]]; do p="$(dirname -- "${p}")"; done
    df -P -- "${p}" | awk 'NR==2 { gsub("%", "", $5); print $5 }'
}

# Dung lượng trống (MB) của phân vùng chứa PATH (tự lùi về thư mục cha nếu PATH chưa tạo)
disk_free_mb() {
    local p="${1:-/}"
    while [[ ! -e "${p}" && "${p}" != "/" && "${p}" != "." ]]; do p="$(dirname -- "${p}")"; done
    df -Pm -- "${p}" | awk 'NR==2 { print $4 }'
}

# check_disk_space PATH [MB_cần=MIN_FREE_MB]  -> thoát mã 3 nếu không đủ chỗ
#   (V4: gọi đầu backup.sh để câu "2 giờ sáng đĩa đầy thì sao?" có lời đáp thật)
check_disk_space() {
    local path="${1:-/}" required="${2:-${MIN_FREE_MB:-500}}" avail
    avail="$(disk_free_mb "${path}")"
    if (( avail < required )); then
        die "${EX_PRECOND}" "Insufficient disk space on ${path}: ${avail} MB free, ${required} MB required."
    fi
    log_debug "Disk space OK on ${path}: ${avail} MB free (need ${required} MB)."
}

# -----------------------------------------------------------------------------
# CẢNH BÁO EMAIL  (đề mục 2.4: kênh mail hoặc msmtp)
# -----------------------------------------------------------------------------

# send_alert CHỦ_ĐỀ NỘI_DUNG [người_nhận]  -> 0 đã gửi, 1 không gửi được
#   Ưu tiên msmtp, dự phòng lệnh mail. Luôn ghi cảnh báo vào log dù gửi được hay không.
send_alert() {
    local subject="$1" body="$2" recipient="${3:-${ALERT_EMAIL:-}}"
    local host_name="${HOSTNAME:-unknown}"
    subject="${subject//[$'\r\n']/ }"
    local full_subject="[ALERT][${host_name}] ${subject}"

    log_warn "ALERT: ${full_subject}"
    _file_append "ALERT" "${body//$'\n'/ | }"

    if [[ -z "${recipient}" ]]; then
        log_error "ALERT_EMAIL is empty in ${CONFIG_FILE}; cannot send alert email."
        return 1
    fi

    if (( OPT_DRY_RUN )); then
        log_warn "DRY-RUN: would email '${full_subject}' to ${recipient}"
        return 0
    fi

    if command -v msmtp &>/dev/null; then
        local -a margs=()
        if [[ -n "${ALERT_FROM:-}" ]]; then margs+=("--from=${ALERT_FROM}"); fi
        if {
            printf 'To: %s\n' "${recipient}"
            if [[ -n "${ALERT_FROM:-}" ]]; then printf 'From: %s\n' "${ALERT_FROM}"; fi
            printf 'Subject: %s\n' "${full_subject}"
            printf 'Date: %(%a, %d %b %Y %H:%M:%S %z)T\n' -1
            printf 'Content-Type: text/plain; charset=UTF-8\n\n%s\n' "${body}"
        } | msmtp "${margs[@]}" -- "${recipient}"; then
            log_ok "Alert sent via msmtp to ${recipient}"
            return 0
        fi
        log_error "msmtp failed to send the alert."
    fi
    if command -v mail &>/dev/null; then
        if printf '%s\n' "${body}" | mail -s "${full_subject}" "${recipient}"; then
            log_ok "Alert sent via mail to ${recipient}"
            return 0
        fi
        log_error "mail failed to send the alert."
    fi
    log_error "No working mail channel (msmtp/mail). Alert was logged only."
    return 1
}

# -----------------------------------------------------------------------------
# HEALTH CHECK DÙNG CHUNG  (healthcheck.sh và menu.sh cùng gọi)
#   health_collect : thu số liệu -> HEALTH_LINES ("TRẠNG_THÁI|nhãn|chi tiết"), HEALTH_ISSUES
#   health_print   : in bảng kết quả ra stdout
#   health_run     : thu + in + gửi cảnh báo nếu có vấn đề (health_run --no-alert để bỏ gửi)
#   Cần gọi load_config trước.
# -----------------------------------------------------------------------------
_health_add() {   # TRẠNG_THÁI(OK|FAIL) NHÃN CHI_TIẾT
    HEALTH_LINES+=("$1|$2|$3")
    if [[ "$1" == "FAIL" ]]; then HEALTH_ISSUES+=("$2: $3"); fi
}

_health_metric() {   # NHÃN GIÁ_TRỊ NGƯỠNG
    if (( $2 >= $3 )); then
        _health_add FAIL "$1" "$2% >= ngưỡng $3%"
    else
        _health_add OK "$1" "$2% (ngưỡng $3%)"
    fi
}

# Hàm phụ trợ: kiểm tra cụm PostgreSQL thật (postgresql@*-main) thay vì unit vỏ
_check_db_service() {
    local svc="$1"
    if [[ "${svc}" == "postgresql" || "${svc}" == "${DB_SERVICE:-postgresql}" ]]; then
        if ! systemctl is-active --quiet 'postgresql@*' 2>/dev/null \
           && ! systemctl is-active --quiet "${svc}" 2>/dev/null; then
            return 1
        fi
        if command -v pg_isready &>/dev/null && ! pg_isready -h 127.0.0.1 -p "${DB_PORT}" -q; then
            return 1
        fi
        return 0
    fi
    service_is_active "${svc}"
}

health_collect() {
    local IFS=' '
    HEALTH_LINES=()
    HEALTH_ISSUES=()
    local v item bind="" hrc=0
    local -a items

    v="$(cpu_usage_pct 1)";            _health_metric "CPU"      "${v}" "${CPU_THRESHOLD}"
    v="$(ram_usage_pct)";              _health_metric "RAM"      "${v}" "${RAM_THRESHOLD}"
    v="$(disk_usage_pct /)";           _health_metric "Disk (/)" "${v}" "${DISK_THRESHOLD}"

    # dùng _check_db_service thay cho service_is_active ---
    read -r -a items <<< "${CHECK_SERVICES}"
    for item in "${items[@]}"; do
        if _check_db_service "${item}"; then
            _health_add OK "Service ${item}" "active"
        else
            _health_add FAIL "Service ${item}" "NOT active"
        fi
    done

    # ép kiểm tra bind 127.0.0.1 cho cổng app (8000) và DB (5432) ---
    read -r -a items <<< "${CHECK_PORTS}"
    for item in "${items[@]}"; do
        bind=""
        if [[ "${item}" == "${APP_PORT}" || "${item}" == "${DB_PORT}" ]]; then
            bind="127.0.0.1"
        fi
        if port_is_listening "${item}" "${bind}"; then
            _health_add OK "Port ${bind:+${bind}:}${item}" "listening"
        else
            _health_add FAIL "Port ${bind:+${bind}:}${item}" "NOT listening"
        fi
    done

    if [[ -n "${HEALTH_URL}" ]]; then
        http_check "${HEALTH_URL}" 200 "${HEALTH_URL_HOST}" || hrc=$?
        if (( hrc == 0 )); then
            _health_add OK "HTTP ${HEALTH_URL}" "200"
        elif (( hrc == 2 )); then
            log_debug "curl not installed: HTTP check skipped."
        else
            _health_add FAIL "HTTP ${HEALTH_URL}" "did not return 200"
        fi
    fi

    if [[ -n "${APP_HOST:-}" ]] && command -v curl &>/dev/null; then
        local https_code=""
        https_code="$(curl -ksS -o /dev/null -w '%{http_code}' --max-time 5 \
            --resolve "${APP_HOST}:${HTTPS_PORT:-443}:127.0.0.1" \
            "https://${APP_HOST}:${HTTPS_PORT:-443}/health" 2>/dev/null || true)"
        if [[ "${https_code}" == "200" ]]; then
            _health_add OK "HTTPS Nginx (${APP_HOST})" "200"
        else
            _health_add FAIL "HTTPS Nginx (${APP_HOST})" "returned ${https_code:-000} (expected 200)"
        fi
    fi

    if (( ${#HEALTH_ISSUES[@]} > 0 )); then return 1; fi
    return 0
}

health_print() {
    local entry status label detail color
    for entry in "${HEALTH_LINES[@]}"; do
        IFS='|' read -r status label detail <<< "${entry}"
        if [[ "${status}" == "OK" ]]; then color="${C_GREEN}"; else color="${C_RED_B}"; fi
        printf '  %s%-4s%s  %-34s %s\n' "${color}" "${status}" "${C_RESET}" "${label}" "${detail}"
    done
}

health_report_text() {
    local entry status label detail
    printf 'Health check on %s at %(%Y-%m-%d %H:%M:%S)T\n\n' "${HOSTNAME:-unknown}" -1
    for entry in "${HEALTH_LINES[@]}"; do
        IFS='|' read -r status label detail <<< "${entry}"
        printf '[%-4s] %s: %s\n' "${status}" "${label}" "${detail}"
    done
}

health_run() {
    local alert=1
    if [[ "${1:-}" == "--no-alert" ]]; then alert=0; fi
    local rc=0
    local state_file="${LOG_DIR:-/tmp}/.healthcheck.state"
    local cooldown="${ALERT_COOLDOWN:-3600}"
    _is_uint "${cooldown}" || cooldown=3600

    health_collect || rc=$?
    health_print
    echo
    if (( rc == 0 )); then
        if (( ! OPT_DRY_RUN )); then
            rm -f -- "${state_file}" 2>/dev/null || true
        fi
        log_ok "All checks passed."
        return 0
    fi
    log_error "${#HEALTH_ISSUES[@]} problem(s) detected."
    if (( alert )); then
        if (( OPT_DRY_RUN )); then
            send_alert "Health check failed (${#HEALTH_ISSUES[@]} problem(s))" "$(health_report_text)" || true
            return 1
        fi
        local now sig="" item_sig prev_ts=0 prev_sig=""
        now="$(date +%s)"
        for item_sig in "${HEALTH_ISSUES[@]}"; do
            sig+="${item_sig%%:*};"
        done
        if [[ -r "${state_file}" ]]; then
            IFS='|' read -r prev_ts prev_sig < "${state_file}" || true
        fi
        _is_uint "${prev_ts}" || prev_ts=0
        if [[ "${sig}" != "${prev_sig}" ]] || (( now - prev_ts >= cooldown )); then
            if send_alert "Health check failed (${#HEALTH_ISSUES[@]} problem(s))" "$(health_report_text)"; then
                printf '%s|%s\n' "${now}" "${sig}" > "${state_file}" 2>/dev/null || true
            fi
        else
            log_info "Alert suppressed by cooldown (${cooldown}s) for unchanged issues."
        fi
    fi
    return 1
}

# -----------------------------------------------------------------------------
# KHÓA CHỐNG CHẠY TRÙNG (hữu ích cho script chạy bằng timer)
# -----------------------------------------------------------------------------
# acquire_lock [tên]  -> thoát mã 3 nếu bản khác của script đang chạy
acquire_lock() {
    local name="${1:-${_CALLER_NAME%.sh}}" dir="/run/lock"
    if [[ ! -w "${dir}" ]]; then dir="${TMPDIR:-/tmp}"; fi
    local lockfile="${dir}/${TOOLKIT_NAME}-${name}.lock"
    if ! command -v flock &>/dev/null; then
        log_warn "flock not found: running without a lock."
        return 0
    fi
    exec {_LOCK_FD}>"${lockfile}" || die "${EX_ERR}" "Cannot open lock file ${lockfile}"
    if ! flock -n "${_LOCK_FD}"; then
        die "${EX_PRECOND}" "Another instance of '${name}' is already running (lock: ${lockfile})."
    fi
    log_debug "Lock acquired: ${lockfile}"
}

# -----------------------------------------------------------------------------
# SPINNER
#   spinner_start "Đang làm..." ... spinner_stop     hoặc     with_spinner "msg" lệnh...
#   (chỉ hiện khi stderr là terminal; spinner_stop an toàn khi chưa start)
# -----------------------------------------------------------------------------
_spinner_loop() {
    local msg="$1" f
    local -a frames=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
    while true; do
        for f in "${frames[@]}"; do
            printf '\r%s%s %s%s' "${C_CYAN}" "${msg}" "${f}" "${C_RESET}" >&2
            sleep 0.1
        done
    done
}

spinner_start() {
    local msg="${1:-Working...}"
    if [[ -n "${SPINNER_PID}" ]]; then return 0; fi
    if [[ ! -t 2 ]]; then log_info "${msg}"; return 0; fi
    _spinner_loop "${msg}" &
    SPINNER_PID=$!
}

spinner_stop() {
    # LƯU Ý: không bao giờ gọi `kill 0` (giết cả process group, kể cả script cha)
    if [[ -n "${SPINNER_PID}" ]]; then
        kill "${SPINNER_PID}" 2>/dev/null || true
        wait "${SPINNER_PID}" 2>/dev/null || true
        SPINNER_PID=""
        printf '\r%*s\r' 60 '' >&2
    fi
}

with_spinner() {
    local msg="$1" rc=0
    shift
    spinner_start "${msg}"
    "$@" || rc=$?
    spinner_stop
    return "${rc}"
}

# -----------------------------------------------------------------------------
# PARSE THAM SỐ DÀI (--help, --output=FILE...) thành tham số ngắn cho getopts
#   expand_long_opts help=h version=V output=o: -- "$@"
#   (đuôi ":" nghĩa là tùy chọn có giá trị) -> kết quả ở mảng EXPANDED_ARGS
#   Trả 2 nếu gặp tùy chọn dài không khai báo.
# -----------------------------------------------------------------------------
expand_long_opts() {
    local -A short=() takes=()
    local spec name rest
    while (( $# > 0 )) && [[ "$1" != "--" ]]; do
        spec="$1"; shift
        name="${spec%%=*}"; rest="${spec#*=}"
        short["${name}"]="${rest%:}"
        if [[ "${rest}" == *: ]]; then takes["${name}"]=1; fi
    done
    shift || true                       # bỏ dấu "--" phân cách
    EXPANDED_ARGS=()
    local arg val
    while (( $# > 0 )); do
        arg="$1"; shift
        case "${arg}" in
            --)
                EXPANDED_ARGS+=("--" "$@")
                break ;;
            --*=*)
                name="${arg%%=*}"; name="${name#--}"; val="${arg#*=}"
                if [[ -z "${short[${name}]+x}" ]]; then log_error "Unknown option: --${name}"; return "${EX_USAGE}"; fi
                if [[ -z "${takes[${name}]+x}" ]]; then log_error "Option --${name} does not take a value."; return "${EX_USAGE}"; fi
                EXPANDED_ARGS+=("-${short[${name}]}" "${val}") ;;
            --*)
                name="${arg#--}"
                if [[ -z "${short[${name}]+x}" ]]; then log_error "Unknown option: ${arg}"; return "${EX_USAGE}"; fi
                EXPANDED_ARGS+=("-${short[${name}]}") ;;
            *)
                EXPANDED_ARGS+=("${arg}") ;;
        esac
    done
}

# -----------------------------------------------------------------------------
# TIỆN ÍCH NHỎ
# -----------------------------------------------------------------------------
# Thời gian dạng 3m07s
elapsed() {
    local secs="$1"
    printf '%dm%02ds' $(( secs / 60 )) $(( secs % 60 ))
}

# Kẻ đường ngang: hr [ký_tự=-] [rộng=60]
hr() {
    local char="${1:--}" width="${2:-60}" line
    printf -v line '%*s' "${width}" ''
    printf '%s\n' "${line// /${char}}" >&2
}
