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

Quy trình dưới đây tái tạo toàn bộ hệ thống từ hai máy ảo Ubuntu 22.04.5 LTS trắng (`lab-web01` và `lab-backup01`) dựa trên mã nguồn trong kho lưu trữ này.

### 1. Chuẩn bị máy ảo, snapshot gốc và VPN Tailscale
- Cài đặt Ubuntu 22.04.5 LTS trên 2 VM (`lab-web01`: 2 vCPU, 2 GB RAM, 25 GB đĩa; `lab-backup01`: 2 vCPU, 2 GB RAM, 10 GB đĩa hệ điều hành + 10 GB đĩa phụ `/dev/sdb`), tạo tài khoản quản trị `sudo` cho các thành viên và chụp snapshot `01-base-os`.
- Cài đặt Tailscale trên cả hai VM và tắt tự chèn luật netfilter để UFW trực tiếp kiểm soát lưu lượng VPN:

```bash
curl -fsSL [https://tailscale.com/install.sh](https://tailscale.com/install.sh) | sh
sudo tailscale up
sudo tailscale set --netfilter-mode=off
```

### 2. Cấu hình SSH hardening và phân vùng sao lưu trên VM2
- Sao chép khóa công khai SSH (`ssh-copy-id`) của các thành viên lên cả hai VM trước khi tắt xác thực mật khẩu.
- Trên VM1 (`lab-web01`), kéo mã nguồn và áp dụng cấu hình gia cố SSH:

```bash
sudo apt update && sudo apt install -y git
sudo git clone <URL_REPO> /opt/linux-secure-stack
cd /opt/linux-secure-stack
sudo install -m 644 -o root -g root configs/ssh/01-hardening.conf /etc/ssh/sshd_config.d/
sudo sshd -t && sudo systemctl reload ssh
```

- Trên VM2 (`lab-backup01`), định dạng đĩa phụ `/dev/sdb`, cấu hình tự động gắn kết qua UUID trong `/etc/fstab` và tạo tài khoản nhận sao lưu `backupuser`:

```bash
sudo mkfs.ext4 -L backup_disk /dev/sdb
sudo mkdir -p /srv/backup
UUID=$(sudo blkid -s UUID -o value /dev/sdb)
echo "UUID=$UUID /srv/backup ext4 defaults,nofail 0 2" | sudo tee -a /etc/fstab
sudo mount -a

sudo adduser --disabled-password --gecos "" backupuser
sudo mkdir -p /srv/backup/lab-web01 /home/backupuser/.ssh
sudo chown -R backupuser:backupuser /srv/backup/lab-web01 /home/backupuser/.ssh
sudo chmod 700 /home/backupuser/.ssh
```

### 3. Cài đặt và phân quyền PostgreSQL (VM1)
Cài đặt PostgreSQL 14, khởi tạo cơ sở dữ liệu `labdb`, cấp quyền tối thiểu (`SELECT, INSERT`) cho role `labapp` và giới hạn kết nối trên địa chỉ loopback:

```bash
sudo apt install -y postgresql
cd /opt/linux-secure-stack
sudo -u postgres psql -f configs/db/init.sql
sudo -u postgres psql -d labdb -f configs/db/grants.sql
sudo cp configs/db/postgresql.conf configs/db/pg_hba.conf /etc/postgresql/14/main/
sudo systemctl restart postgresql
```

### 4. Triển khai ứng dụng Flask/Gunicorn và dịch vụ systemd (VM1)
Cài đặt môi trường ảo Python độc lập cho user hệ thống `labapp`, nạp biến môi trường từ tệp ngoài mã nguồn và kích hoạt dịch vụ:

```bash
sudo apt install -y python3-venv python3-pip
sudo useradd -r -s /usr/sbin/nologin labapp
sudo mkdir -p /opt/labapp /etc/labapp
cd /opt/linux-secure-stack
sudo cp -r app/* /opt/labapp/
sudo python3 -m venv /opt/labapp/venv
sudo /opt/labapp/venv/bin/pip install -r /opt/labapp/requirements.txt
sudo chown -R labapp:labapp /opt/labapp

# Tạo tệp biến môi trường và cập nhật mật khẩu DB_PASSWORD thực tế
sudo install -m 600 -o root -g labapp configs/systemd/labapp.env.example /etc/labapp/labapp.env
sudo install -m 644 configs/systemd/labapp.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now labapp
```

### 5. Cấu hình Nginx Reverse Proxy và chứng chỉ TLS tự ký (VM1)
Sinh chứng chỉ X.509 tự ký kèm Subject Alternative Name (SAN) cho cả hai virtual host (`app.lab.local` và `status.lab.local`), cài đặt cấu hình Nginx và nạp lại dịch vụ:

```bash
sudo apt install -y nginx openssl
sudo openssl req -x509 -nodes -newkey rsa:2048 -days 365 \
  -subj "/CN=app.lab.local" \
  -addext "subjectAltName=DNS:app.lab.local,DNS:status.lab.local" \
  -out /etc/ssl/certs/lab-selfsigned.crt \
  -keyout /etc/ssl/private/lab-selfsigned.key
sudo chmod 600 /etc/ssl/private/lab-selfsigned.key

cd /opt/linux-secure-stack
sudo mkdir -p /var/www/status
sudo cp -r web/status/* /var/www/status/ 2>/dev/null || true
sudo cp configs/nginx/app.lab.local.conf configs/nginx/status.lab.local.conf /etc/nginx/sites-available/
sudo ln -sf /etc/nginx/sites-available/app.lab.local.conf /etc/nginx/sites-enabled/
sudo ln -sf /etc/nginx/sites-available/status.lab.local.conf /etc/nginx/sites-enabled/
sudo rm -f /etc/nginx/sites-enabled/default
sudo nginx -t && sudo systemctl reload nginx
```

### 6. Cài đặt bộ công cụ `ops-toolkit`, cảnh báo SMTP và lịch chạy tự động (VM1)
- Cài đặt các script vận hành, tạo khóa SSH sao lưu không mật khẩu sang VM2 (thêm khóa công khai `/root/.ssh/backup_ed25519.pub` vào `/home/backupuser/.ssh/authorized_keys` trên VM2) và bật 3 systemd timer:

```bash
sudo apt install -y rsync msmtp msmtp-mta shellcheck
sudo mkdir -p /opt/ops-toolkit /etc/ops-toolkit /var/backups/labapp /var/log/ops-toolkit
cd /opt/linux-secure-stack
sudo install -m 755 scripts/*.sh /opt/ops-toolkit/
sudo install -m 600 -o root -g root scripts/ops.conf.example /etc/ops-toolkit/ops.conf

sudo ssh-keygen -t ed25519 -f /root/.ssh/backup_ed25519 -N ""

sudo install -m 644 configs/systemd/lab-*.service configs/systemd/lab-*.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now lab-backup.timer lab-healthcheck.timer lab-logrotate.timer
```

- Tạo tệp `/etc/msmtprc` (`root:root`, quyền `600`) khai báo tài khoản SMTP cùng dòng `logfile /var/log/msmtp.log`, sau đó mở ngoại lệ AppArmor để `msmtp` ghi được nhật ký:

```bash
echo '/var/log/msmtp.log rwk,' | sudo tee -a /etc/apparmor.d/local/usr.bin.msmtp
sudo apparmor_parser -r /etc/apparmor.d/usr.bin.msmtp
sudo touch /var/log/msmtp.log && sudo chown root:sudo /var/log/msmtp.log && sudo chmod 660 /var/log/msmtp.log
```

### 7. Kích hoạt tường lửa UFW và tạo snapshot `02-hardening`
- Trên VM1 (`lab-web01`), áp dụng bộ luật tường lửa chỉ mở cổng `22, 80, 443` trên giao diện `tailscale0`:

```bash
sudo apt install -y ufw
sudo bash /opt/linux-secure-stack/configs/ufw/apply-ufw.sh
```

- Trên VM2 (`lab-backup01`), chỉ mở cổng SSH từ mạng VPN Tailscale:

```bash
sudo apt install -y ufw
sudo ufw default deny incoming && sudo ufw default allow outgoing
sudo ufw allow in on tailscale0 to any port 22 proto tcp
sudo ufw --force enable
```

- Kiểm tra kết nối giữa hai VM qua IP Tailscale và chụp snapshot `02-hardening`.

### 8. Kích hoạt Fail2ban, auditd và đánh giá bảo mật bằng Lynis (VM1)
Cài đặt cơ chế tự động chặn tấn công dò mật khẩu SSH, bật kiểm toán truy cập tệp định danh và kiểm tra tổng thể hệ thống:

```bash
sudo apt install -y fail2ban auditd lynis
cd /opt/linux-secure-stack

sudo cp /etc/fail2ban/jail.conf /etc/fail2ban/jail.local
sudo install -m 644 configs/fail2ban/sshd.local /etc/fail2ban/jail.d/
sudo systemctl enable --now fail2ban

sudo install -m 640 configs/auditd/50-identity-files.rules /etc/audit/rules.d/
sudo augenrules --load && sudo systemctl enable --now auditd

sudo lynis audit system --quick
sudo /opt/ops-toolkit/healthcheck.sh --no-alert
```

## Sử dụng bộ công cụ ops-toolkit

Bộ công cụ quản trị được cài đặt tại `/opt/ops-toolkit/`, đọc cấu hình tập trung từ `/etc/ops-toolkit/ops.conf` (định dạng `KEY=VALUE`) và ghi nhật ký hoạt động vào `/var/log/ops-toolkit/<tên-script>.log`.

### 1. Tham số dùng chung và mã thoát

Tất cả 6 script đều hỗ trợ nhóm tùy chọn chuẩn:
- `-h`, `--help`: Hiển thị hướng dẫn sử dụng, danh sách tham số và ví dụ lệnh.
- `-V`, `--version`: In phiên bản hiện tại của script.
- `-v`, `--verbose`: Xuất chi tiết từng bước thực thi ra màn hình.
- `-n`, `--dry-run`: Chạy thử nghiệm (mô phỏng các bước, không ghi đè hay thay đổi hệ thống thật).
- `-c`, `--config FILE`: Chỉ định tệp cấu hình thay thế cho `/etc/ops-toolkit/ops.conf`.

**Quy ước mã thoát (Exit Codes):**
- `0`: Thực thi thành công.
- `1`: Lỗi chung trong quá trình chạy, tự động rollback (`deploy.sh`), hoặc phát hiện chỉ số vượt ngưỡng (`healthcheck.sh`).
- `2`: Sai cú pháp dòng lệnh hoặc tham số không hợp lệ.
- `3`: Thiếu điều kiện tiên quyết (không chạy bằng quyền `root`, không đủ dung lượng đĩa trống, thiếu khóa SSH).
- `130` / `143`: Tiến trình bị ngắt bởi tín hiệu `SIGINT` (`Ctrl+C`) hoặc `SIGTERM`.

---

### 2. Điều phối tập trung qua Menu (`menu.sh`)

`menu.sh` cung cấp giao diện dòng lệnh (TUI) để gọi nhanh các công cụ con mà không cần nhớ tham số từng lệnh:

```bash
# Mở menu tương tác (yêu cầu sudo cho các tác vụ thay đổi hệ thống)
sudo /opt/ops-toolkit/menu.sh

# Chạy trực tiếp một chức năng theo mã phím (ví dụ: healthcheck) ở chế độ dry-run
sudo /opt/ops-toolkit/menu.sh -r healthcheck -n
```

- Tham số chính: `-r KEY` (chạy thẳng tác vụ tương ứng), `-n`, `-v`, `-V`, `-h`.
- Mỗi công cụ được thực thi trong một tiến trình con độc lập nên lỗi hoặc thao tác `Ctrl+C` ở công cụ con không làm thoát menu chính.

---

### 3. Chi tiết từng công cụ vận hành

#### Triển khai ứng dụng và cấu hình (`deploy.sh`)
Đồng bộ mã nguồn ứng dụng, trang tĩnh, cấu hình Nginx và unit `systemd` từ thư mục nguồn vào hệ thống đang chạy, kèm cơ chế tự động hoàn tác (rollback) nếu kiểm tra thất bại.

```bash
# Kiểm tra trước các thay đổi sẽ áp dụng
sudo /opt/ops-toolkit/deploy.sh --src /opt/linux-secure-stack --dry-run

# Triển khai chính thức từ kho mã nguồn
sudo /opt/ops-toolkit/deploy.sh --src /opt/linux-secure-stack
```

- **Tham số chính:** `--src DIR` (thư mục mã nguồn), `--force` (bỏ qua xác nhận), `--skip-test` (bỏ qua bước kiểm tra HTTP sau deploy), `--dry-run`.
- **Cơ chế an toàn:** Tự tạo snapshot trạng thái trước khi ghi đè; kiểm tra cú pháp (`nginx -t`, `ast.parse` cho Python); nếu xảy ra lỗi hoặc bị ngắt giữa chừng, `EXIT` hook tự động phục hồi từ snapshot và gửi email cảnh báo.

#### Sao lưu dữ liệu (`backup.sh`)
Kết xuất cơ sở dữ liệu PostgreSQL (`labdb` định dạng `-Fc`), đóng gói mã nguồn `/opt/labapp` và `/var/www/status` kèm mã kiểm tra SHA256, dọn dẹp các bản cũ quá 7 ngày và đồng bộ sang VM2 qua `rsync`.

```bash
# Chạy sao lưu đầy đủ (cục bộ + đồng bộ sang VM2)
sudo /opt/ops-toolkit/backup.sh

# Chỉ sao lưu cục bộ trên VM1, bỏ qua đồng bộ rsync sang VM2
sudo /opt/ops-toolkit/backup.sh --local-only
```

- **Tham số chính:** `-d DIR` (thư mục lưu trữ đích), `-r DAYS` (số ngày lưu giữ, mặc định `7`), `-l` / `--local-only` (không rsync sang VM2), `--no-alert`, `-c FILE`, `--dry-run`.
- **Cơ chế an toàn:** Dùng khóa `flock` chống chạy chồng chéo; kiểm tra ngưỡng dung lượng trống (`DISK_THRESHOLD`, `MIN_FREE_MB`) và khóa SSH trước khi thực thi (thoát mã `3` và gửi mail cảnh báo nếu đĩa đầy).

#### Khôi phục dữ liệu (`restore.sh`)
Phục hồi cơ sở dữ liệu PostgreSQL và thư mục ứng dụng/webroot từ gói sao lưu `.tar.gz` trên VM1 hoặc kéo trực tiếp từ VM2.

```bash
# Liệt kê các bản sao lưu hiện có
sudo /opt/ops-toolkit/restore.sh -l

# Phục hồi từ bản mới nhất trên VM1 (bỏ qua bước gõ chữ RESTORE)
sudo /opt/ops-toolkit/restore.sh --force

# Kéo bản mới nhất từ VM2 về và phục hồi toàn bộ
sudo /opt/ops-toolkit/restore.sh --from-remote --force

# Chỉ khôi phục cơ sở dữ liệu từ một tệp chỉ định
sudo /opt/ops-toolkit/restore.sh -b /var/backups/labapp/labapp_20261203_091912.tar.gz --db-only
```

- **Tham số chính:** `-b FILE` (chọn bản sao lưu cụ thể), `-f` / `--force` (bỏ qua xác nhận gõ từ khóa `RESTORE`), `-R` / `--from-remote` (lấy bản sao lưu từ VM2), `-l` (liệt kê bản sao lưu), `--db-only` (chỉ nạp lại CSDL).
- **Cơ chế an toàn:** Đối chiếu mã băm SHA256 hai lớp (gói `.tar.gz` và tệp `labdb.dump` bên trong) trước khi nạp; nạp CSDL trong một giao dịch duy nhất (`pg_restore -1 --exit-on-error`) và kiểm chứng lại endpoint `/health` sau khi hoàn tất.

#### Giám sát sức khỏe hệ thống (`healthcheck.sh`)
Kiểm tra tài nguyên (CPU, RAM, dung lượng đĩa), trạng thái 8 dịch vụ cốt lõi (`nginx`, `labapp`, `postgresql`, `ssh`, `fail2ban`, `auditd`, `tailscaled`, `ufw`), cổng lắng nghe và phản hồi HTTP/HTTPS của ứng dụng.

```bash
# Kiểm tra nhanh trên terminal, không gửi email cảnh báo
sudo /opt/ops-toolkit/healthcheck.sh --no-alert

# Kiểm tra và gửi email báo cáo ngay lập tức qua msmtp
sudo /opt/ops-toolkit/healthcheck.sh -m
```

- **Tham số chính:** `--no-alert` (tắt gửi email khi có lỗi), `-m` (ép gửi email báo cáo), `-n` (`--dry-run`), `-c FILE`.
- **Cơ chế cảnh báo:** Trả về mã `1` nếu có chỉ số vượt ngưỡng hoặc dịch vụ dừng; tự động gửi email tới địa chỉ khai báo tại biến `ALERT_EMAIL` qua `msmtp` kèm cơ chế chống gửi trùng lặp (`ALERT_COOLDOWN=3600`).

#### Xoay vòng nhật ký (`logrotate.sh`)
Nén `gzip` các tệp nhật ký hoạt động, tạo lại tệp log rỗng giữ nguyên chủ sở hữu/phân quyền và chỉ giữ lại $N$ thế hệ mới nhất.

```bash
# Xoay vòng các tệp log trong /var/log/ops-toolkit/, giữ lại 7 bản nén gần nhất
sudo /opt/ops-toolkit/logrotate.sh -d /var/log/ops-toolkit -k 7
```

- **Tham số chính:** `-d DIR` (thư mục chứa log), `-k N` (số bản nén giữ lại, mặc định `7`), `-s BYTES` (kích thước tối thiểu để xoay), `-z` (không nén gzip), `-T` (chế độ `copytruncate`), `-P CMD` (lệnh chạy sau khi xoay), `FILE...` (danh sách tệp cụ thể).

---

### 4. Lịch chạy tự động (Systemd Timers)

Hệ thống tự động hóa các tác vụ định kỳ thông qua 3 bộ đôi `.service` và `.timer` trong `/etc/systemd/system/`:

| Timer | Lịch chạy (`OnCalendar`) | Tác vụ thực thi |
| :--- | :--- | :--- |
| `lab-backup.timer` | Hằng ngày lúc `02:00:00` (`Persistent=true`) | Chạy `/opt/ops-toolkit/backup.sh` |
| `lab-healthcheck.timer` | Định kỳ mỗi `5 phút` | Chạy `/opt/ops-toolkit/healthcheck.sh` |
| `lab-logrotate.timer` | Hằng ngày (`daily`, trễ ngẫu nhiên tối đa 5 phút) | Chạy `/opt/ops-toolkit/logrotate.sh` |

Kiểm tra trạng thái toàn bộ lịch chạy tự động:

```bash
systemctl list-timers --all 'lab-*'
```