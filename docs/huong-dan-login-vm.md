# QUY TRÌNH THIẾT LẬP VÀ PHÂN CÔNG ĐỒ ÁN LINUX
**Máy chủ:** Ubuntu Server 22.04 (lab-web01)
**Phương thức truy cập:** SSH qua Tailscale (Từ xa) hoặc IP Local (Mạng LAN)

---

## PHẦN 1: THIẾT LẬP NỀN TẢNG & PHÂN QUYỀN (Dành cho Trưởng nhóm - Quang)
*Lưu ý: Phần này do Quang (V1) thực hiện trên máy ảo để tạo "sân chơi" bảo mật cho cả nhóm.*

### 1. Khởi tạo tài khoản & Cấp quyền Sudo
Tạo 5 tài khoản cá nhân độc lập và cấp quyền quản trị (`sudo`) để đáp ứng yêu cầu không dùng trực tiếp tài khoản `root`.

```bash
# Tạo user
for u in quang tai phuong quynh khanh; do
  sudo adduser --gecos "" $u
done

# Thêm vào nhóm sudo
for u in quang tai phuong quynh khanh; do
  sudo usermod -aG sudo $u
done
```

### 2. Thiết lập thư mục SSH Key khép kín (Nguyên tắc Đặc quyền tối thiểu)
Tạo cấu trúc thư mục `.ssh` và phân quyền nghiêm ngặt để Linux chấp nhận chứng chỉ.

```bash
for u in quang tai phuong quynh khanh; do
  sudo mkdir -p /home/$u/.ssh
  sudo touch /home/$u/.ssh/authorized_keys
  sudo chmod 700 /home/$u/.ssh
  sudo chmod 600 /home/$u/.ssh/authorized_keys
  sudo chown -R $u:$u /home/$u/.ssh
done
```
*(Quang sử dụng lệnh `sudo nano /home/<username>/.ssh/authorized_keys` để dán Public Key của từng thành viên vào file tương ứng).*

### 3. Gia cố dịch vụ SSH (SSH Hardening)
Mở file `sudo nano /etc/ssh/sshd_config` và đảm bảo 3 dòng sau:
```text
PermitRootLogin no
PubkeyAuthentication yes
PasswordAuthentication no
AllowUsers quang tai phuong quynh khanh
```
Sau đó khởi động lại SSH: `sudo systemctl restart ssh`

---

## PHẦN 2: HƯỚNG DẪN KẾT NỐI (Dành cho toàn bộ thành viên)

Từ máy tính cá nhân, mở Terminal hoặc PowerShell để kết nối vào máy ảo:

*   **Dùng IP Tailscale:** `ssh -i <vi tri luu sshkey> <username>@100.113.123.14`
vd: ssh -i ~/.ssh/id_ed25519 quang@100.113.123.14 (danh cho MacOS)

*Yêu cầu:* Kết nối thành công sẽ vào thẳng Terminal mà không bị hỏi mật khẩu tài khoản (chỉ hỏi mật khẩu Private Key nếu bạn có cài Passphrase).

---

## PHẦN 3: THỰC THI NHIỆM VỤ CÁ NHÂN & LƯU VẾT KIỂM TOÁN (AUDIT)
**Mục đích quan trọng:** Thầy giáo sẽ kiểm tra log hệ thống (thông qua `auditd` và `journalctl`). Do đó, **tuyệt đối người nào làm phần việc của người nấy**. Khi bạn SSH vào bằng tài khoản của mình và dùng lệnh `sudo`, hệ thống sẽ ghi danh bạn là người thực hiện, minh chứng cho điểm số cá nhân.

### V2: Reverse Proxy & Bảo mật Web (Tài - `tai`)
1. SSH vào.
2. Tự chạy lệnh cài đặt: 
   ```bash
   sudo apt update
   sudo apt install -y nginx fail2ban auditd lynis
   ```
3. Tiến hành cấu hình Nginx (2 vhosts, redirect), tạo chứng chỉ TLS tự ký và cấu hình Fail2ban bảo vệ SSH.

### V3: Ứng dụng & systemd (Phương - `phuong`)
1. SSH vào.
2. Cài đặt môi trường ứng dụng (Python/Nodejs):
   ```bash
   sudo apt install -y python3-pip python3-venv
   ```
3. Đưa source code Flask/FastAPI vào thư mục `/var/www/myapp`.
4. Tạo file cấu hình dịch vụ `sudo nano /etc/systemd/system/myapp.service` và quản lý log bằng `journalctl`.

### V4: Cơ sở dữ liệu & Sao lưu (Quỳnh - `quynh`)
1. SSH vào.
2. Cài đặt CSDL:
   ```bash
   sudo apt install -y postgresql postgresql-contrib
   ```
3. Cấu hình bind CSDL về `localhost`.
4. Tạo DB, tạo Role với quyền tối thiểu.
5. Viết script Bash để backup/restore và đồng bộ dữ liệu bằng `rsync`.

### V5: Tự động hóa & Cảnh báo (Khanh - `khanh`)
1. SSH vào.
2. Cài đặt công cụ hỗ trợ:
   ```bash
   sudo apt install -y msmtp msmtp-mqueue shellcheck logrotate
   ```
3. Lập trình Bash Menu interactive.
4. Cấu hình tự động gửi email bằng `msmtp` khi hệ thống có cảnh báo sức khỏe (health-check).
5. Thiết lập rule `logrotate` cho log của ứng dụng.