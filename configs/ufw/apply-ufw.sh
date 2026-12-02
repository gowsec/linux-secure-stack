#!/usr/bin/env bash
#
# apply-ufw.sh - Áp dụng chính sách tường lửa UFW của nhóm (V1) lên VM1 hoặc VM2.
#
# Chính sách (hướng B):
#   - Mặc định: deny incoming, allow outgoing.
#   - SSH chỉ nhận từ interface tailscale0 (không mở cổng SSH công khai).
#   - VM1 (lab-web01): thêm 80/tcp (chuyển hướng 301) và 443/tcp (HTTPS).
#   - VM2 (lab-backup01): chỉ SSH qua tailscale0 (nhận rsync từ VM1).
#   - Gỡ rule rộng "allow in on tailscale0" (mở mọi cổng) và rule SSH công khai.
#
# Thứ tự an toàn: thêm rule mới -> gỡ rule cũ -> bật -> kiểm tra.
#
set -Eeuo pipefail

readonly SCRIPT_NAME="${0##*/}"
readonly SCRIPT_VERSION="1.0.0"
readonly TS_IF="tailscale0"

ROLE=""
DRY_RUN=0
ASSUME_YES=0
ALLOW_FOREIGN=0
EVIDENCE_FILE=""
SSH_PORT="22"
FOREIGN_SESSION=0
FAILED=0
UFW_OUT=""

log() {
    local level="$1"
    shift
    printf '%s [%-5s] %s\n' "$(date '+%F %T')" "${level}" "$*"
}

die() {
    log ERROR "$*" >&2
    exit 1
}

on_exit() {
    local rc=$?
    if (( rc != 0 )); then
        log ERROR "Kết thúc với mã ${rc}. Kiểm tra bằng: sudo ufw status verbose" >&2
    fi
}

trap 'log ERROR "Lỗi tại dòng ${LINENO}: ${BASH_COMMAND}" >&2' ERR
trap on_exit EXIT

usage() {
    cat <<USAGE
${SCRIPT_NAME} v${SCRIPT_VERSION} - Áp dụng chính sách UFW của nhóm

Cách dùng:
  sudo ${SCRIPT_NAME} -r vm1|vm2 [-n] [-y] [-f] [-o FILE]
  ${SCRIPT_NAME} --help

Tùy chọn:
  -r ROLE   Bắt buộc. vm1 = lab-web01 (SSH + 80 + 443); vm2 = lab-backup01 (chỉ SSH)
  -n        Dry-run: chỉ in kế hoạch, không đổi gì
  -y        Không hỏi xác nhận (bỏ bước gõ APPLY)
  -f        Cho phép chạy dù đang có phiên SSH từ ngoài Tailscale (có thể tự khóa)
  -o FILE   Ghi bằng chứng (hostname, ufw status verbose/numbered/added) ra FILE
  -h        Hiển thị trợ giúp này

Mã thoát: 0 = thành công; 1 = lỗi hoặc kiểm tra không đạt.

Khuyến nghị: chụp snapshot, mở sẵn console VirtualBox và một phiên SSH dự phòng
qua Tailscale trước khi áp dụng.
USAGE
}

run() {
    if (( DRY_RUN )); then
        log DRY "$*"
        return 0
    fi
    log RUN "$*"
    "$@"
}

# Gỡ rule: không coi là lỗi nếu rule không tồn tại.
run_soft() {
    run "$@" || log WARN "Bỏ qua (có thể rule không tồn tại): $*"
}

is_tailnet_ip() {
    local ip="$1" a b
    IFS=. read -r a b _ _ <<<"${ip}"
    [[ "${a}" == "100" && "${b}" =~ ^[0-9]+$ ]] && (( b >= 64 && b <= 127 ))
}

parse_args() {
    local opt arg
    for arg in "$@"; do
        if [[ "${arg}" == "--help" ]]; then
            usage
            exit 0
        fi
    done
    while getopts ':r:nyfo:h' opt; do
        case "${opt}" in
            r) ROLE="${OPTARG}" ;;
            n) DRY_RUN=1 ;;
            y) ASSUME_YES=1 ;;
            f) ALLOW_FOREIGN=1 ;;
            o) EVIDENCE_FILE="${OPTARG}" ;;
            h) usage; exit 0 ;;
            :) die "Thiếu giá trị cho tùy chọn -${OPTARG}" ;;
            *) usage >&2; die "Tùy chọn không hợp lệ: -${OPTARG}" ;;
        esac
    done
    if [[ "${ROLE}" != "vm1" && "${ROLE}" != "vm2" ]]; then
        usage >&2
        die "Bắt buộc có -r vm1 hoặc -r vm2"
    fi
}

detect_ssh_port() {
    local port
    port="$({ sshd -T 2>/dev/null || true; } | awk '$1=="port"{print $2; exit}')"
    if [[ "${port}" =~ ^[0-9]+$ ]]; then
        SSH_PORT="${port}"
    fi
    log INFO "Cổng SSH hiệu lực: ${SSH_PORT}"
}

# Cảnh báo nếu có phiên SSH đang kết nối từ địa chỉ ngoài Tailscale.
check_admin_session() {
    local peer
    while read -r peer; do
        [[ -n "${peer}" ]] || continue
        peer="${peer%:*}"
        peer="${peer#\[}"
        peer="${peer%\]}"
        if is_tailnet_ip "${peer}" || [[ "${peer}" == fd7a:115c:a1e0:* ]]; then
            continue
        fi
        FOREIGN_SESSION=1
        log WARN "Có phiên SSH từ ${peer} (không qua Tailscale)."
    done < <({ ss -Hnt state established "( sport = :${SSH_PORT} )" 2>/dev/null || true; } | awk '{print $4}')
}

preflight() {
    local expected host ts_addr
    (( EUID == 0 )) || die "Cần chạy bằng sudo/root."
    command -v ufw >/dev/null 2>&1 || die "Chưa cài ufw."

    host="$(hostname)"
    if [[ "${ROLE}" == "vm1" ]]; then expected="lab-web01"; else expected="lab-backup01"; fi
    if [[ "${host}" != "${expected}" ]]; then
        log WARN "Hostname là '${host}', role ${ROLE} thường chạy trên '${expected}'."
    fi

    detect_ssh_port

    ts_addr="$({ ip -4 -o addr show dev "${TS_IF}" 2>/dev/null || true; } | awk '{print $4; exit}')"
    [[ -n "${ts_addr}" ]] || die "Không thấy ${TS_IF} có địa chỉ IPv4. Bật Tailscale trước, nếu không SSH sẽ bị khóa."
    log INFO "${TS_IF} có địa chỉ ${ts_addr}"

    check_admin_session
    if (( FOREIGN_SESSION )) && (( ! ALLOW_FOREIGN )); then
        die "Phiên SSH hiện tại không qua Tailscale. Phiên đang mở vẫn giữ nhưng phiên mới sẽ bị chặn. Đăng nhập lại qua Tailscale hoặc dùng -f nếu chấp nhận rủi ro."
    fi
}

show_plan() {
    log INFO "Kế hoạch cho ${ROLE}:"
    log INFO "  default deny incoming / allow outgoing"
    log INFO "  allow in on ${TS_IF} to any port ${SSH_PORT}/tcp   (SSH qua Tailscale)"
    if [[ "${ROLE}" == "vm1" ]]; then
        log INFO "  allow 80/tcp, allow 443/tcp"
    else
        log INFO "  gỡ 80/tcp, 443/tcp nếu có"
    fi
    log INFO "  gỡ: allow in on ${TS_IF} (mở mọi cổng) và allow ${SSH_PORT}/tcp (SSH công khai)"
    log INFO "Trạng thái hiện tại:"
    ufw status numbered
}

confirm() {
    local ans
    if (( ASSUME_YES )); then
        return 0
    fi
    read -r -p "Gõ APPLY để tiếp tục: " ans
    [[ "${ans}" == "APPLY" ]]
}

apply_rules() {
    run ufw default deny incoming
    run ufw default allow outgoing

    # 1) Thêm rule mới trước để không có khoảng hở mất SSH.
    run ufw allow in on "${TS_IF}" to any port "${SSH_PORT}" proto tcp
    if [[ "${ROLE}" == "vm1" ]]; then
        run ufw allow 80/tcp
        run ufw allow 443/tcp
    else
        run_soft ufw --force delete allow 80/tcp
        run_soft ufw --force delete allow 443/tcp
    fi

    # 2) Gỡ rule cũ quá rộng.
    run_soft ufw --force delete allow in on "${TS_IF}"
    run_soft ufw --force delete allow "${SSH_PORT}/tcp"

    # 3) Bật và nạp lại.
    run ufw logging low
    run ufw --force enable
    run ufw reload
}

has() {
    grep -Eq -- "$1" <<<"${UFW_OUT}"
}

not_has() {
    ! has "$1"
}

check() {
    local desc="$1"
    shift
    if "$@"; then
        log OK "${desc}"
    else
        log FAIL "${desc}"
        FAILED=1
    fi
}

verify() {
    UFW_OUT="$(ufw status verbose)"
    printf '%s\n' "${UFW_OUT}"

    check "UFW đang active" has '^Status: active'
    check "Mặc định deny incoming" has 'Default: deny \(incoming\)'
    check "Logging bật" has '^Logging: on'
    check "SSH ${SSH_PORT}/tcp chỉ trên ${TS_IF}" has "^${SSH_PORT}/tcp on ${TS_IF} +ALLOW IN"
    check "Không còn rule 'Anywhere on ${TS_IF}' (mở mọi cổng)" not_has "^Anywhere( \(v6\))? on ${TS_IF}"
    check "Không còn SSH công khai" not_has "^${SSH_PORT}/tcp( \(v6\))? +ALLOW IN"
    if [[ "${ROLE}" == "vm1" ]]; then
        check "80/tcp được phép" has '^80/tcp +ALLOW IN'
        check "443/tcp được phép" has '^443/tcp +ALLOW IN'
    else
        check "VM2 không mở 80/443" not_has '^(80|443)/tcp'
    fi
}

save_evidence() {
    if [[ -z "${EVIDENCE_FILE}" ]]; then
        return 0
    fi
    {
        printf '===== HOSTNAME =====\n%s\n' "$(hostname)"
        printf '===== DATE =====\n%s\n' "$(date '+%F %T')"
        printf '===== UFW STATUS VERBOSE =====\n%s\n' "$(ufw status verbose)"
        printf '===== UFW STATUS NUMBERED =====\n%s\n' "$(ufw status numbered)"
        printf '===== UFW SHOW ADDED =====\n%s\n' "$(ufw show added)"
    } > "${EVIDENCE_FILE}"
    log INFO "Đã ghi bằng chứng vào ${EVIDENCE_FILE}"
}

main() {
    parse_args "$@"
    preflight
    show_plan
    if (( DRY_RUN )); then
        log INFO "Dry-run: không thay đổi gì."
        return 0
    fi
    confirm || die "Đã hủy."
    apply_rules
    verify
    save_evidence
    (( FAILED == 0 )) || die "Có kiểm tra không đạt, xem các dòng FAIL ở trên."
    log OK "Hoàn tất chính sách UFW cho ${ROLE}."
}

main "$@"
