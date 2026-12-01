# Nhật ký cài đặt và gia cố SSH (VM1 `lab-web01`, VM2 `lab-backup01`)

Tài liệu ghi lại các lệnh đã dùng để cài SSH, tạo tài khoản, khóa và gia cố `sshd`,
phục vụ phần Bảo mật của đề (mục 2.2, 7). Các file cấu hình thật nằm cùng thư mục:

| File | Đặt ở đâu | Máy |
|---|---|---|
| `01-hardening.conf` | `/etc/ssh/sshd_config.d/01-hardening.conf` | VM1 |
| `01-hardening-vm2.conf` | `/etc/ssh/sshd_config.d/01-hardening.conf` | VM2 |
| `backupuser.authorized_keys.example` | `/home/backupuser/.ssh/authorized_keys` (sau khi điền) | VM2 |
| `ssh_client_config.example` | `~/.ssh/config` | Laptop từng thành viên |

> **Cách dùng nhật ký này:** các lệnh dưới đây là quy trình đã thống nhất. Mỗi bước
> có ô "Thực hiện" để điền **ngày, người làm và kết quả thật**. Chỉ ghi những gì
> thật sự đã chạy; bước nào làm khác thì sửa lại cho đúng thực tế.

## 0. Thông tin chung

| Mục | VM1 | VM2 |
|---|---|---|
| Hostname | `lab-web01` | `lab-backup01` |
| IP Tailscale | `<điền: tailscale ip -4>` | `<điền: tailscale ip -4>` |
| Hệ điều hành | Ubuntu 22.04 LTS Server | Ubuntu 22.04 LTS Server |
| Dịch vụ SSH | `openssh-server` (cài ở bước cài HĐH), unit `ssh` | giống VM1 |
| Cổng SSH | 22 (chỉ truy cập qua Tailscale) | 22 (chỉ truy cập qua Tailscale) |

Lý do truy cập qua Tailscale: các VM chạy trên máy cá nhân, thành viên ở nhiều mạng khác nhau;
Tailscale cho mỗi máy một IP `100.x.x.x` trong mạng ảo mã hóa, không cần mở cổng trên router.
Không dùng `tailscale up --ssh` (Tailscale SSH) vì đề yêu cầu cấu hình `sshd_config` với xác thực bằng khóa.

## 1. Cài Tailscale (cả hai VM)

```bash
curl -fsSL https://tailscale.com/install.sh | sh
sudo tailscale up --hostname=lab-web01        # VM2 dùng --hostname=lab-backup01
tailscale ip -4
sudo systemctl is-enabled tailscaled          # phải ra: enabled
```

Mở đường link xác thực bằng trình duyệt, đăng nhập đúng tài khoản Tailscale của nhóm. Trong
Admin console (Machines) chọn **Disable key expiry** cho cả hai máy.

- Thực hiện: ngày `<…>`, người làm `<…>`
- IP nhận được: VM1 `<…>`, VM2 `<…>`

## 2. Tài khoản quản trị non-root (cả hai VM)

Mỗi thành viên có tài khoản riêng, có `sudo`, không dùng chung tài khoản và không làm việc bằng root.

```bash
sudo adduser <ten-dang-nhap>               # đặt mật khẩu tạm; thành viên đổi bằng `passwd` khi đăng nhập
sudo usermod -aG sudo <ten-dang-nhap>
id <ten-dang-nhap>                         # phải có nhóm sudo
sudo whoami                                # phải ra: root
```

Trên VM2, thêm tài khoản nhận sao lưu (không có mật khẩu, không có sudo, chỉ đăng nhập bằng khóa):

```bash
sudo adduser --disabled-password --gecos "" backupuser
sudo mkdir -p /srv/backup/lab-web01
sudo chown backupuser:backupuser /srv/backup/lab-web01
sudo chmod 750 /srv/backup/lab-web01
```

- Thực hiện: ngày `<…>`, người làm `<…>`
- Danh sách tài khoản đã tạo: `<…>`

## 3. Khóa SSH của từng thành viên

Trên **laptop của thành viên** (không phải trên VM):

```bash
ssh-keygen -t ed25519 -C "<ten>-lab"        # nên đặt passphrase; id_ed25519 là khóa RIÊNG TƯ, không chia sẻ
```

Đưa khóa công khai lên VM (lúc này SSH còn cho đăng nhập bằng mật khẩu):

```bash
# Linux / macOS
ssh-copy-id <ten-dang-nhap>@<IP-Tailscale-VM>
```

```powershell
# Windows (PowerShell)
type $env:USERPROFILE\.ssh\id_ed25519.pub | ssh <ten-dang-nhap>@<IP-Tailscale-VM> "mkdir -p ~/.ssh && chmod 700 ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"
```

Kiểm tra: `ssh <ten-dang-nhap>@<IP-Tailscale-VM>` vào được mà không hỏi mật khẩu tài khoản, rồi `sudo whoami` ra `root`.
Thành viên dùng `ssh_client_config.example` để gõ ngắn `ssh lab-web01`.

- Thực hiện: ngày `<…>`; thành viên đã vào được bằng khóa: `<tick từng người>`

## 4. Gia cố `sshd` (cả hai VM)

**Chỉ làm sau khi cả nhóm (và `backupuser` trên VM2) đã đăng nhập được bằng khóa.**
Giữ nguyên một phiên SSH đang mở trong lúc thao tác.

```bash
# Kiểm tra danh sách tài khoản thật trước khi chép vào AllowUsers
getent passwd | awk -F: '$3 >= 1000 && $1 != "nobody" {print $1}'

# VM1
sudo install -m 644 -o root -g root 01-hardening.conf /etc/ssh/sshd_config.d/01-hardening.conf
# VM2 (dùng file riêng, có backupuser)
# sudo install -m 644 -o root -g root 01-hardening-vm2.conf /etc/ssh/sshd_config.d/01-hardening.conf

sudo sshd -t                     # không in gì là đúng cú pháp
sudo systemctl reload ssh
sudo sshd -T | grep -Ei 'permitrootlogin|passwordauthentication|pubkeyauthentication|allowusers'
```

Giá trị mong đợi trong kết quả `sshd -T`:

```
permitrootlogin no
pubkeyauthentication yes
passwordauthentication no
allowusers quang tai phuong quynh khanh        (VM2 có thêm backupuser)
```

| Thiết lập | Ngăn chặn điều gì | Đánh đổi |
|---|---|---|
| `PermitRootLogin no` | Tấn công dò mật khẩu trực tiếp vào tài khoản root | Phải đăng nhập bằng tài khoản thường rồi `sudo` |
| `PasswordAuthentication no` | Dò mật khẩu (brute force) và lộ mật khẩu | Mất khóa riêng thì phải vào bằng console VirtualBox |
| `PubkeyAuthentication yes` | Bắt buộc dùng khóa | Mỗi thành viên phải tự quản lý khóa an toàn |
| `AllowUsers ...` | Tài khoản không thuộc danh sách (kể cả tài khoản hệ thống mới tạo) không đăng nhập được | Thêm thành viên mới phải sửa file và reload |

Bổ sung trong báo cáo: mục 2.2 cho phép giữ đăng nhập bằng mật khẩu khi demo nhưng phải nêu đánh đổi;
nhóm chọn tắt hẳn để giảm bề mặt tấn công.

- Thực hiện: ngày `<…>`, người làm `<…>`
- Kết quả `sshd -T` (dán nguyên văn): `<…>`

## 5. Khóa tự động VM1 → VM2 cho rsync (sao lưu)

Khóa này không đặt passphrase vì chạy bằng systemd timer, nên phải bị giới hạn quyền ở phía VM2.

**Trên VM1** (script sao lưu chạy bằng root nên khóa nằm trong thư mục của root):

```bash
sudo mkdir -p /root/.ssh && sudo chmod 700 /root/.ssh
sudo ssh-keygen -t ed25519 -N "" -f /root/.ssh/backup_ed25519 -C "vm1-backup"
sudo cat /root/.ssh/backup_ed25519.pub          # sao chép dòng này
```

**Trên VM2**: tạo `authorized_keys` cho `backupuser` từ `backupuser.authorized_keys.example`
(điền IP Tailscale của VM1 và khóa công khai vừa chép):

```bash
sudo install -d -m 700 -o backupuser -g backupuser /home/backupuser/.ssh
sudo nano /home/backupuser/.ssh/authorized_keys       # dán một dòng theo file mẫu
sudo chown backupuser:backupuser /home/backupuser/.ssh/authorized_keys
sudo chmod 600 /home/backupuser/.ssh/authorized_keys
```

**Kiểm tra từ VM1, bằng đúng tài khoản sẽ chạy tự động (root)**. Lần đầu sẽ hỏi xác nhận
fingerprint, gõ `yes` để lưu vào `known_hosts` của root:

```bash
sudo ssh -i /root/.ssh/backup_ed25519 backupuser@<IP-Tailscale-VM2> "echo ok"
echo "thu rsync" > /tmp/test.txt
sudo rsync -avz -e "ssh -i /root/.ssh/backup_ed25519" /tmp/test.txt backupuser@<IP-Tailscale-VM2>:/srv/backup/lab-web01/
```

Trên VM2: `ls -l /srv/backup/lab-web01/` phải thấy `test.txt`.

- Thực hiện: ngày `<…>`, người làm `<…>`; kết quả: `<…>`

## 6. Tường lửa cho SSH (làm cuối cùng, sau khi các phần khác test xong)

Thêm luật cho phép trước khi bật UFW, nếu không sẽ tự khóa mình:

```bash
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow in on tailscale0 to any port 22 proto tcp
# Chỉ VM1:
sudo ufw allow 80/tcp
sudo ufw allow 443/tcp
sudo ufw enable
sudo ufw status verbose
```

Sau khi bật UFW, kiểm tra lại: SSH từ laptop vào được, và `rsync` VM1 → VM2 vẫn chạy.
Cấu hình `fail2ban` bảo vệ SSH nằm ở `configs/fail2ban/`.

- Thực hiện: ngày `<…>`, người làm `<…>`

## 7. Bằng chứng cần chụp cho báo cáo

- [ ] `id <ten>` và `sudo whoami` (tài khoản non-root có sudo)
- [ ] `sudo sshd -T | grep -Ei ...` (cấu hình đang áp dụng)
- [ ] `ssh root@<IP>` bị từ chối
- [ ] `ssh -o PubkeyAuthentication=no <ten>@<IP>` báo `Permission denied (publickey)` (mật khẩu bị tắt)
- [ ] Một tài khoản không có trong `AllowUsers` bị từ chối
- [ ] `ls -ld ~/.ssh` và `ls -l ~/.ssh/authorized_keys` (quyền 700 và 600)
- [ ] Kết quả rsync thử từ VM1 sang VM2 bằng khóa không passphrase
- [ ] `sudo ufw status verbose` (có luật cho `tailscale0` cổng 22)

## 8. Khôi phục khi bị khóa ngoài

Vào bằng cửa sổ console của VirtualBox (không phụ thuộc SSH), rồi:

```bash
sudo rm /etc/ssh/sshd_config.d/01-hardening.conf
sudo sshd -t && sudo systemctl reload ssh
```

Nếu bị khóa vì UFW: `sudo ufw allow in on tailscale0 to any port 22 proto tcp`.
