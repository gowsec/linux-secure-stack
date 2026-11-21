# Hợp đồng chung của nhóm

Tài liệu này **đã chốt** các quy ước kỹ thuật cho đồ án. Mọi thành viên làm đúng theo các giá trị dưới đây để khi ghép hệ thống không bị lệch tên, đường dẫn hay quyền.

Quy tắc:
1. Không tự ý đổi giá trị. Cần đổi thì báo cả nhóm, người chốt (V1) sửa file này rồi mới áp dụng.
2. Mật khẩu, khóa SSH riêng tư, token Tailscale **không** ghi vào file này hay đẩy lên Git. Gửi riêng qua kênh nhắn tin.

## 1. Lựa chọn công nghệ

| Hạng mục | Chốt |
|---|---|
| Hệ điều hành | Ubuntu 22.04 LTS Server (cả 2 VM) |
| Ảo hóa | Oracle VirtualBox |
| Mạng truy cập chung | Tailscale (SSH bằng khóa) |
| Web server | Nginx |
| Ứng dụng | Python Flask |
| CSDL | PostgreSQL |
| Tường lửa | UFW |
| Cảnh báo | `msmtp` gửi email |

## 2. Máy ảo và mạng

| Mục | VM1 | VM2 |
|---|---|---|
| Hostname | `lab-web01` | `lab-backup01` | |
| Vai trò | Web, app, DB, bảo mật, bộ công cụ | Nhận sao lưu |
| CPU / RAM / đĩa | 2 vCPU / 2 GB / 25 GB | 1 vCPU / 1 GB / 10 GB + đĩa dữ liệu 10 GB |
| Card mạng VirtualBox | NAT | NAT |
| IP Tailscale | `100.113.123.14` | `100.90.249.39` |
| Tài khoản chung nhận backup | không có | `backupuser` |

Mỗi thành viên có **tài khoản riêng** (non-root, có sudo) trên mỗi VM, đặt theo tên của mình, đăng nhập bằng khóa ed25519 riêng. Không dùng chung tài khoản. Hướng dẫn chi tiết trong `tailscale-vm1-setup.md`.

## 3. Cổng dịch vụ

| Dịch vụ | Địa chỉ / cổng | Truy cập từ ngoài VM? |
|---|---|---|
| SSH | 22 | Có (qua Tailscale, chỉ user trong `AllowUsers`) |
| Nginx HTTP | 80 (chỉ để redirect 301 sang HTTPS) | Có |
| Nginx HTTPS | 443 | Có |
| Ứng dụng Flask | `127.0.0.1:8000` | Không |
| PostgreSQL | `127.0.0.1:5432` | Không (chứng minh bằng `ss`) |

## 4. Tên miền nội bộ (2 virtual host)

| Virtual host | Tên miền | Nội dung |
|---|---|---|
| Site ứng dụng | `app.lab.local` | `proxy_pass` tới `127.0.0.1:8000`, chuyển header `Host`, `X-Real-IP`, `X-Forwarded-For`, `X-Forwarded-Proto` |
| Trang trạng thái | `status.lab.local` | Trang HTML tĩnh |

Mỗi thành viên thêm dòng sau vào file hosts của **máy mình** (thay IP Tailscale của VM1):

```
<IP-Tailscale-VM1>   app.lab.local status.lab.local lab-web01
```

- Linux/macOS: `/etc/hosts`
- Windows: `C:\Windows\System32\drivers\etc\hosts` (mở bằng quyền Administrator)

## 5. Cơ sở dữ liệu

| Mục | Chốt |
|---|---|
| Tên database | `labdb` |
| Role của ứng dụng | `labapp` (chỉ quyền SELECT, INSERT trên bảng cần dùng, không phải superuser) |
| Bảng mẫu | `notes(id SERIAL PRIMARY KEY, content TEXT NOT NULL, created_at TIMESTAMPTZ DEFAULT now())` |
| Endpoint đọc | `GET /notes` |
| Endpoint ghi | `POST /notes` (JSON `{"content": "..."}`) |
| Endpoint kiểm tra sống | `GET /health` |
| Nơi lưu mật khẩu DB | Chỉ trong `/etc/labapp/labapp.env` (quyền 600). Người tạo role (V4) gửi mật khẩu cho V3 qua kênh riêng |

Biến trong file môi trường:

```
DB_HOST=127.0.0.1
DB_PORT=5432
DB_NAME=labdb
DB_USER=labapp
DB_PASSWORD=<không ghi vào Git>
```

## 6. Đường dẫn trên VM1

| Mục | Đường dẫn |
|---|---|
| Mã nguồn ứng dụng | `/opt/labapp` |
| Môi trường ảo Python | `/opt/labapp/venv` |
| File môi trường (bí mật) | `/etc/labapp/labapp.env` (chủ `root`, nhóm `labapp`, quyền 640 hoặc 600) |
| Webroot trang trạng thái | `/var/www/status` |
| Config Nginx | `/etc/nginx/sites-available/` (symlink sang `sites-enabled/`) |
| Chứng chỉ TLS | `/etc/ssl/certs/lab-selfsigned.crt` |
| Khóa TLS | `/etc/ssl/private/lab-selfsigned.key` |
| Bộ công cụ Bash | `/opt/ops-toolkit/` |
| Cấu hình ngưỡng cảnh báo | `/etc/ops-toolkit/ops.conf` |
| Log bộ công cụ | `/var/log/ops-toolkit/` |
| Thư mục backup tạm | `/var/backups/labapp/` |

## 7. Đường dẫn trên VM2

| Mục | Đường dẫn |
|---|---|
| Điểm mount đĩa backup | `/srv/backup` (khai báo trong `/etc/fstab` bằng UUID, phải còn sau reboot) |
| Thư mục nhận từ VM1 | `/srv/backup/lab-web01/` |
| Quyền ghi | Chỉ `backupuser` được ghi vào `/srv/backup/lab-web01/` |

## 8. systemd

| Mục | Chốt |
|---|---|
| Tên service ứng dụng | `labapp.service` |
| User chạy app | `labapp` (không shell, không đăng nhập, thư mục home `/opt/labapp`) |
| Cổng app | `127.0.0.1:8000` (chạy bằng gunicorn) |
| Chính sách khởi động lại | `Restart=on-failure` |
| Nạp biến môi trường | `EnvironmentFile=/etc/labapp/labapp.env` |
| Log | stdout/stderr, xem bằng `journalctl -u labapp` |
| Tên service Nginx / DB | `nginx` / `postgresql` |

## 9. Bộ công cụ Bash

| Mục | Chốt |
|---|---|
| Tên script | `menu.sh`, `deploy.sh`, `backup.sh`, `restore.sh`, `healthcheck.sh`, `logrotate.sh`, `lib.sh` |
| Mẫu bắt buộc cho mọi script | Dòng đầu `#!/usr/bin/env bash`, có `set -euo pipefail`, `trap ... ERR`, `source lib.sh`, `getopts` khi có tham số, hàm `usage()` cho `-h/--help` |
| Ghi log | Dùng hàm `log` trong `lib.sh`, ghi vào `/var/log/ops-toolkit/<tên-script>.log` |
| Mã thoát | `0` thành công, `1` lỗi chung, `2` sai tham số, `3` thiếu điều kiện (ví dụ thiếu dung lượng đĩa) |
| Tên file backup | `labapp_YYYYmmdd_HHMMSS.tar.gz` (chứa dump DB + nội dung web) |
| Retention | Xóa bản sao lưu cũ hơn **7 ngày** (trên cả VM1 và VM2) |
| Kiểm tra trước backup | Dung lượng trống đủ, nếu không thì ghi log, gửi cảnh báo và thoát mã `3` |
| Ngưỡng health-check | Disk 80%, RAM 85%, CPU 90% (đọc từ `/etc/ops-toolkit/ops.conf`, không viết cứng trong script) |
| Dịch vụ phải kiểm tra | `nginx`, `labapp`, `postgresql`; cổng 80, 443, 8000, 5432 |
| Log cần xoay (logrotate.sh) | Log do bộ công cụ sinh ra trong `/var/log/ops-toolkit/`; script nhận đường dẫn bất kỳ qua tham số để xoay được log khác |
| Lịch chạy | Backup: V4 lập `systemd timer`; health-check và logrotate: V5 lập `systemd timer` |
| Email cảnh báo | `<địa chỉ email nhóm, V5 điền>` |
| Kiểm tra chất lượng | Mọi script phải qua `shellcheck` không còn lỗi trước khi merge |

## 10. Bảo mật (để các vai cấu hình thống nhất)

| Mục | Chốt |
|---|---|
| UFW | Mặc định chặn chiều vào, cho phép chiều ra. Mở 22 (SSH), 80, 443. Trên VM2 chỉ mở 22 |
| SSH | `PermitRootLogin no`, `PasswordAuthentication no`, `PubkeyAuthentication yes`, `AllowUsers <danh sách thành viên>`; đặt trong `/etc/ssh/sshd_config.d/01-hardening.conf` |
| Thời điểm bật UFW và tắt mật khẩu SSH | **Cuối cùng**, sau khi V2, V3, V4 xác nhận xong (dự kiến 21 đến 24/11), V1 báo trước cả nhóm |
| fail2ban | Bảo vệ SSH (jail `sshd`) |
| auditd | Theo dõi `/etc/passwd` và `/etc/shadow` (ghi quyền đọc/ghi/thuộc tính) |
| Lynis | Chạy 1 lần trước, khắc phục ≥ 3 mục, chạy lại ghi điểm sau |
| TLS | Chứng chỉ tự ký bằng openssl, redirect 80→443, mở cổng 443 |

## 11. Quy ước làm việc với Git

| Mục | Chốt |
|---|---|
| Tên repo | `linux-secure-stack` (để **Private**) |
| Nhánh chính | `main`, không push trực tiếp, mọi thay đổi đi qua branch và Pull Request |
| Tên branch | `feat/<your-name>`, ví dụ `feat/quang` |
| Commit | Một câu ngắn nói rõ làm gì, có tên phần, ví dụ `backup: thêm kiểm tra dung lượng` |
| Không được commit | `*.env`, `*.key`, `*.pem`, `*.log`, `backups/`, mật khẩu, khóa SSH riêng tư |
| File mẫu cho cấu hình bí mật | Commit `labapp.env.example` với giá trị giả |
| Cấu trúc repo | `app/`, `scripts/`, `configs/{nginx,systemd,db,ufw,fail2ban,auditd,ssh}/`, `report/`, `docs/` |

## 12. Điều cần nhớ khi làm

- Mỗi người phải hiểu **toàn hệ thống**, vì giảng viên có thể hỏi bất kỳ thành viên nào về bất kỳ phần nào.
- Mỗi lần làm xong một mục bảo mật, sao lưu hoặc tự động hóa, **chụp ảnh có chú thích** làm bằng chứng cho báo cáo ngay lúc đó.
- Đang bị chặn bởi phần của người khác thì nhắn ngay trong nhóm, đồng thời làm trước phần không phụ thuộc (dùng dữ liệu tạm khi cần).
- Trước khi đổi cấu hình lớn trên VM, báo cả nhóm và chụp snapshot.
