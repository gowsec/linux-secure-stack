<h1 align="center">Linux Secure Stack</h1>

<p align="center">
  <em>Secure Infrastructure · Web Application · Automated Operations</em>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Ubuntu_Server-22.04-E95420?logo=ubuntu&logoColor=white" />
  <img src="https://img.shields.io/badge/Bash-Shell-4EAA25?logo=gnubash&logoColor=white" />
  <img src="https://img.shields.io/badge/Python-3-3776AB?logo=python&logoColor=white" />
  <img src="https://img.shields.io/badge/Flask-Web_App-000000?logo=flask&logoColor=white" />
  <img src="https://img.shields.io/badge/PostgreSQL-Database-4169E1?logo=postgresql&logoColor=white" />
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Nginx-Reverse_Proxy-009639?logo=nginx&logoColor=white" />
  <img src="https://img.shields.io/badge/systemd-Service_Manager-222222?logo=linux&logoColor=white" />
  <img src="https://img.shields.io/badge/UFW-Firewall-E95420?logo=ubuntu&logoColor=white" />
  <img src="https://img.shields.io/badge/Fail2ban-Security-red" />
  <img src="https://img.shields.io/badge/Auditd-Auditing-blue" />
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Lynis-Security_Audit-6A5ACD" />
  <img src="https://img.shields.io/badge/OpenSSL-TLS-721412?logo=openssl&logoColor=white" />
  <img src="https://img.shields.io/badge/rsync-Backup-277A9F" />
  <img src="https://img.shields.io/badge/ShellCheck-Shell_Lint-89E051?logo=gnu-bash&logoColor=black" />
  <img src="https://img.shields.io/badge/VirtualBox%20%7C%20VMware-Virtualization-183A61?logo=virtualbox&logoColor=white" />
</p>

---

<p align="center">
  <strong>ĐỒ ÁN THỰC HÀNH CUỐI KỲ</strong>
  <br/>
  Hệ điều hành Linux & Ứng dụng
  <br/><br/>
  <strong>Trường Đại học Khoa học Tự nhiên</strong>
  <br/>
  Đại học Quốc gia Thành phố Hồ Chí Minh
  <br/>
  Khoa Công nghệ Thông tin
</p>

---
## Giới thiệu

Đồ án xây dựng **một hệ thống duy nhất** chạy trên 2 máy ảo Linux, gồm ba thành phần liên kết với nhau:

1. **Hạ tầng, Web & Bảo mật**: Nginx làm reverse proxy (nhiều virtual host, HTTPS tự ký), tường lửa, gia cố SSH, fail2ban, auditd, Lynis.
2. **Ứng dụng & Cơ sở dữ liệu**: ứng dụng web có cơ sở dữ liệu quan hệ, chạy như dịch vụ systemd.
3. **Vận hành & Tự động hóa**: bộ công cụ Bash dạng menu để triển khai, sao lưu, khôi phục, giám sát và xoay vòng log.

Luồng xử lý xuyên suốt:

```
Client → Nginx (reverse proxy, HTTPS) → App (systemd) → CSDL (chỉ localhost)
                       Toàn bộ vận hành đi qua bộ công cụ Bash → rsync sang VM2
```

## Tính năng

### Hạ tầng, Web & Bảo mật
- Nginx reverse proxy trước ứng dụng, chuyển tiếp đúng header (`Host`, `X-Real-IP`, `X-Forwarded-For`)
- Tối thiểu 2 virtual host (site ứng dụng và trang trạng thái tĩnh)
- HTTPS bằng chứng chỉ tự ký (openssl), chuyển hướng HTTP → HTTPS, mở cổng 443
- Tường lửa UFW: mặc định chặn chiều vào, chỉ mở cổng cần thiết
- Gia cố SSH: tắt đăng nhập root, xác thực bằng khóa, `AllowUsers` hoặc đổi cổng
- fail2ban bảo vệ SSH, auditd theo dõi `/etc/passwd` và `/etc/shadow`
- Đánh giá bằng Lynis, ghi điểm và khắc phục tối thiểu 3 mục

### Ứng dụng & Cơ sở dữ liệu
- Ứng dụng Flask/FastAPI (hoặc Node.js) có ít nhất 1 endpoint đọc và 1 endpoint ghi
- PostgreSQL/MySQL với role đặc quyền tối thiểu, chỉ nghe trên `127.0.0.1`
- systemd unit với `Restart=on-failure`, bí mật nằm trong `EnvironmentFile` (quyền 600), log về journald

### Vận hành & Tự động hóa
- Menu CLI tương tác, xử lý nhập sai
- **Deploy**: test → reload → xác nhận, tự động rollback nếu cấu hình lỗi
- **Backup**: dump CSDL + nội dung web, nén, gắn timestamp, retention, rsync sang VM2
- **Restore**: khôi phục CSDL/nội dung từ bản sao lưu do chính bộ công cụ tạo ra
- **Health-check**: CPU, RAM, disk, cổng lắng nghe, trạng thái dịch vụ, cảnh báo qua mail/msmtp
- **Xoay vòng log**: xoay, nén, giữ N thế hệ, xóa bản cũ
- Mọi script dùng `set -euo pipefail`, `trap`, `getopts`, `--help` và qua `shellcheck` sạch

## Yêu cầu hệ thống

| Hạng mục | Yêu cầu |
|---|---|
| Trình ảo hóa | Oracle VirtualBox hoặc VMware Workstation/Player |
| Hệ điều hành khách | Ubuntu 22.04 LTS Server (hoặc CentOS Stream 9), bản không giao diện |
| Số máy ảo | Tối thiểu 2 (VM1: máy dịch vụ, VM2: nhận sao lưu) |
| Cấu hình đề xuất mỗi VM | 1-2 vCPU, 1-2 GB RAM, 20 GB đĩa (VM2 thêm một đĩa/phân vùng riêng cho backup) |
| Mạng | Host-Only hoặc NAT + Host-Only, IP tĩnh cho cả hai VM |
| Phần mềm trên VM1 | Nginx, Python 3 + Flask/FastAPI (hoặc Node.js), PostgreSQL/MySQL, UFW, fail2ban, auditd, Lynis, msmtp/mailutils, shellcheck, openssl, rsync |
| Phần mềm trên VM2 | OpenSSH server, rsync |
| Tài khoản | User quản trị non-root có sudo, không làm việc bằng root |

## Kiến trúc hệ thống

### Sơ đồ 1: Kiến trúc tổng thể

```mermaid
flowchart LR
    Client["Client<br/>Trình duyệt / curl"]

    subgraph HOST["Máy host: VirtualBox · NAT + Tailscale"]
        subgraph VM1["VM1: Máy chủ dịch vụ · Ubuntu 22.04"]
            FW{{"UFW<br/>SSH · HTTP · HTTPS"}}

            subgraph WEB["Nginx · Reverse proxy · HTTPS"]
                VH1["app.lab.local<br/>Ứng dụng web"]
                VH2["status.lab.local<br/>Trang trạng thái"]
            end

            APP["Flask + Gunicorn<br/>systemd"]
            DB[("PostgreSQL<br/>localhost")]

            SEC["Bảo mật<br/>SSH · Fail2ban · Auditd · Lynis"]
            TOOLS["Bash Toolkit<br/>Deploy · Backup · Restore<br/>Health-check · Logrotate"]
        end

        subgraph VM2["VM2: Máy nhận backup · Ubuntu 22.04"]
            BK[("Kho backup riêng<br/>Mount tự động · Retention")]
        end
    end

    Client -->|"HTTP / HTTPS"| FW
    FW --> WEB
    VH1 -->|"Proxy nội bộ"| APP
    APP -->|"Truy vấn dữ liệu"| DB

    TOOLS -.->|"Deploy / Reload"| WEB
    TOOLS -.->|"Backup / Dump"| DB
    TOOLS -.->|"Health-check"| APP
    TOOLS ==>|"rsync qua SSH"| BK

    SEC -.->|"Bảo vệ và giám sát"| VM1

    classDef tp1 fill:#dbeafe,stroke:#1d4ed8,color:#000
    classDef tp2 fill:#dcfce7,stroke:#15803d,color:#000
    classDef tp3 fill:#ede9fe,stroke:#6d28d9,color:#000
    classDef bak fill:#fef3c7,stroke:#b45309,color:#000

    class FW,VH1,VH2,SEC tp1
    class APP,DB tp2
    class TOOLS tp3
    class BK bak
```

Chú thích màu: xanh dương = Hạ tầng, Web & Bảo mật; xanh lá = Ứng dụng & CSDL; tím = Tự động hóa; vàng = Sao lưu.

### Sơ đồ 2: Luồng một request

```mermaid
sequenceDiagram
    autonumber
    participant C as Client (curl)
    participant F as UFW
    participant N as Nginx
    participant A as Flask / Gunicorn
    participant D as PostgreSQL

    Note over F,N: UFW kiểm soát truy cập vào VM1

    C->>F: HTTP :80
    F->>N: Cho phép port 80
    N-->>C: 301 Redirect sang HTTPS

    C->>F: HTTPS :443
    F->>N: Cho phép port 443
    Note over C,N: TLS handshake với chứng chỉ tự ký

    N->>N: Chọn virtual host theo Host header
    Note over N: app.lab.local

    N->>A: Proxy request đến 127.0.0.1:8000
    Note over A: Flask chạy bằng Gunicorn,<br/>được quản lý bởi systemd

    A->>D: Truy vấn DB qua localhost
    D-->>A: Trả kết quả

    A-->>N: HTTP response
    N-->>C: HTTPS response

    Note over N: status.lab.local được Nginx<br/>phục vụ trang HTML tĩnh trực tiếp
```

### Sơ đồ 3: Luồng sao lưu và khôi phục

```mermaid
flowchart TD
    CRON["cron / systemd timer<br/>lịch chạy hằng ngày"] --> CHK{"Kiểm tra dung lượng<br/>đĩa đủ chưa?"}
    CHK -->|"không đủ"| ALERT["Ghi log + gửi cảnh báo mail"]
    CHK -->|"đủ"| DUMP["pg_dump / mysqldump<br/>+ nén nội dung web"]
    DUMP --> TAR["Đóng gói .tar.gz<br/>gắn timestamp"]
    TAR --> RET["Retention: xóa bản cũ hơn 7 ngày"]
    RET --> SYNC["rsync sang VM2"]
    SYNC --> OK["Ghi log thành công"]

    RESTORE["restore.sh<br/>chọn bản backup"] --> VERIFY["Giải nén, nạp lại DB + web<br/>kiểm tra dữ liệu toàn vẹn"]
```

## Thành viên và phân công

| Họ và tên | Vai trò | Nhiệm vụ chính |
|---|---|---|
| Trương Minh Quang | **V1**: Hạ tầng & mạng | Dựng VM1/VM2, mạng, hostname, user sudo, fstab, SSH hardening, UFW, sơ đồ VM |
| Lê Duy Tài | **V2**: Reverse proxy & bảo mật web | Nginx, virtual host, TLS tự ký, redirect 80→443, fail2ban, auditd, Lynis |
| Hoàng Diễm Phương | **V3**: Ứng dụng & systemd | Ứng dụng web (endpoint đọc/ghi), systemd unit, EnvironmentFile, journald |
| Đỗ Quỳnh | **V4**: CSDL & sao lưu | CSDL, role tối thiểu, bind localhost, backup, restore, retention, rsync |
| Lâm Tuấn Khanh  | **V5**: Tự động hóa & cảnh báo | Menu CLI, deploy + rollback, health-check, logrotate, msmtp, shellcheck |

> Mỗi thành viên phụ trách phần của mình và phải nắm tổng thể hệ thống để trả lời vấn đáp.

## Cấu trúc thư mục

```
linux-secure-stack/
├── README.md
├── docs/            # hướng dẫn làm việc
├── report/          # báo cáo kỹ thuật (PDF)
├── scripts/         # menu, deploy, backup, restore, healthcheck, logrotate
├── configs/
│   ├── nginx/
│   ├── systemd/
│   ├── db/
│   ├── ufw/
│   ├── fail2ban/
│   ├── auditd/
│   └── ssh/
└── app/             # mã nguồn ứng dụng
```

## Tái tạo hệ thống

_(Nhóm bổ sung các bước dựng lại hệ thống từ đầu khi hoàn thành.)_
