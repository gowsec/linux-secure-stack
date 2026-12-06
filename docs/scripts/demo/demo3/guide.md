Dưới đây là **bản hướng dẫn thực chiến (Cheat Sheet)** rút gọn từ `03-demo-bao-mat.md` để bạn (V5) trình bày **Demo 3** mượt mà trong **~2 phút**:

---

### 1. Chuẩn bị trước giờ G (Bắt buộc làm ở Rehearsal)
1. **Mở sẵn 2 cửa sổ terminal:**
   * **Cửa sổ 1 (VM1 - `100.113.123.14`):** `ssh khanh@100.113.123.14` (để chạy lệnh kiểm tra).
   * **Cửa sổ 2 (VM2 - `100.90.249.39`):** `ssh khanh@100.90.249.39` (đóng vai máy tấn công).
   * *Lưu ý:* Mở thêm 1 phiên SSH dự phòng vào VM1 hoặc để sẵn console VirtualBox phòng trường hợp sự cố.
2. **Kiểm tra nhanh trên VM1 trước khi demo:**
   ```bash
   sudo sshd -t && echo "SSH OK"
   sudo fail2ban-client status sshd          # Đảm bảo đang chạy, Banned = 0
   sudo auditctl -l | grep shadow            # Phải thấy perm=rwa
   sudo ls -l /root/lynis-sau.dat
   ```
   ![Pre-demo check](1.png)
   *(Nếu test thử vòng lặp brute-force từ VM2 mà `Currently failed` không tăng, thêm `mode = aggressive` vào `[sshd]` trong `/etc/fail2ban/jail.d/sshd.local` rồi `sudo fail2ban-client reload` trước buổi bảo vệ).*

---

### 2. Kịch bản trình bày trực tiếp (~2 phút)

#### Phần A: SSH Hardening & fail2ban (~70 giây)

* **Bước 1 (VM1) — Chứng minh cấu hình SSH đang hiệu lực:**
  ```bash
  sudo sshd -T | grep -Ei '^(permitrootlogin|passwordauthentication|pubkeyauthentication|allowusers) '
  ```
  > **Lời dẫn:** *"Hệ thống đã tắt đăng nhập root trực tiếp, tắt xác thực mật khẩu, chỉ cho phép dùng SSH key và giới hạn các tài khoản trong `AllowUsers`."*
  ![sshd -T](2.png)

* **Bước 2 (VM2) — Thử đăng nhập `root` (trước khi bị ban):**
  ```bash
  ssh -o BatchMode=yes root@100.113.123.14
  ```
  > **Kết quả:** `Permission denied (publickey).`
  ![Root bị từ chối](3.png)

* **Bước 3 (VM2) — Mô phỏng dò mật khẩu vượt ngưỡng (`maxretry = 5`):**
  ```bash
  for i in {1..6}; do ssh -o BatchMode=yes -o PubkeyAuthentication=no "kiemthu$i@100.113.123.14"; done
  ```
  ![Mô phỏng dò mật khẩu](4.png)

* **Bước 4 (VM1) — Kiểm tra fail2ban đã ban IP VM2:**
  ```bash
  sudo fail2ban-client status sshd
  ```
  > **Lời dẫn:** *"Sau 5 lần thử sai, fail2ban tự động ban IP `100.90.249.39` của VM2 trong 1 giờ (`Currently banned: 1`)."*
  ![fail2ban status sshd](5.png)

* **Bước 5 (VM2 - Tùy chọn 10s) — Thử kết nối lại sau khi bị ban:**
  ```bash
  ssh -o ConnectTimeout=5 root@100.113.123.14 true; echo "ssh_rc=$?"
  ```
  > **Kết quả:** `ssh: connect to host 100.113.123.14 port 22: Connection refused` (`ssh_rc=255`).
  ![Kết nối lại sau khi bị ban](6.png)

---

#### Phần B: auditd & Lynis (~50 giây)

* **Bước 1 (VM1) — Xem luật auditd đang nạp trong kernel:**
  ```bash
  sudo auditctl -l
  ```
  > **Lời dẫn:** *"Nhóm theo dõi ghi/đổi thuộc tính (`/etc/passwd`, `perm=wa`) và theo dõi cả quyền đọc đối với `/etc/shadow` (`perm=rwa`)."*
  ![auditctl -l](11.png)

* **Bước 2 (VM1) — Tạo sự kiện đọc `/etc/shadow` và truy vấn dấu vết:**
  ```bash
  sudo cat /etc/shadow >/dev/null
  sudo ausearch -k identity-files -i -c cat -ts recent | tail -n 12
  ```
  > **Lời dẫn:** *"Dù dùng `sudo`, `ausearch` vẫn ghi lại chính xác lệnh `cat` và `auid` là UID đăng nhập gốc của người thực hiện."*
  ![ausearch shadow](12.png)

* **Bước 3 (VM1) — Trình bày kết quả Lynis (không chạy lại scan):**
  ```bash
  sudo grep -E '^(hardening_index|warning\[\])=' /root/lynis-sau.dat
  ```
  > **Lời dẫn:** *"Đây là kết quả Lynis sau khắc phục: Hardening Index đạt 60 (tăng từ mức baseline 58), số suggestion giảm từ 54 xuống 52, và còn 1 warning `PKGS-7392`. Cụ thể, nhóm đã xử lý cấu hình TLS yếu (`HTTP-6710`), triển khai `fail2ban` bảo vệ SSH và `auditd` giám sát tệp định danh."*
  ![Lynis sau khắc phục](13.png)

---

### 3. Dọn dẹp ngay sau khi Demo xong
Chạy trên **VM1** để mở khóa lại cho VM2:
```bash
sudo fail2ban-client set sshd unbanip 100.90.249.39
sudo fail2ban-client status sshd
```

---

### 4. Trả lời nhanh câu hỏi vấn đáp
* **Vì sao không theo dõi quyền đọc (`r`) trên `/etc/passwd`?** → Vì file này bị hệ thống đọc liên tục, bật `r` sẽ gây nhiễu log.
* **`auid` khác gì `uid`?** → `uid` đổi thành `0` (root) khi `sudo`, còn `auid` giữ nguyên UID đăng nhập ban đầu nên truy ra đúng người thật thao tác.
* **fail2ban có thay thế được SSH key / UFW không?** → Không, fail2ban chỉ phản ứng *sau khi* có lần thử thất bại.
* **Vì sao không thử ban bằng IP máy đang SSH quản trị?** → Sẽ tự khóa chính mình khỏi VM1 (VM chỉ vào được qua Tailscale).

---

### 5. Checklist 5 ảnh bằng chứng cần lưu
| Tên ảnh | Nội dung cần thấy |
|---|---|
| `ssh-hardening.png` | `sshd -T` (Bước 1) và `Permission denied (publickey)` (Bước 2) |
| `fail2ban-ban.png` | `fail2ban-client status sshd` (`Currently banned: 1`, IP `100.90.249.39`) và log `Ban` |
| `auditd-shadow.png` | `auditctl -l` (`rwa` ở shadow) và `ausearch` (`/etc/shadow`, `comm=cat`, `auid`) |
| `lynis-truoc-sau.png` | `hardening_index=60`, `warning[]=PKGS-7392` từ `/root/lynis-sau.dat` |
| `lynis-muc-khac-phuc.png` | Bằng chứng 3 mục TLS / fail2ban / auditd đã khắc phục |