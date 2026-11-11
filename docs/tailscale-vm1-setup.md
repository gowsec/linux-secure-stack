# Quy trình thiết lập VM1 và truy cập từ xa bằng Tailscale

Tài liệu ghi lại cách nhóm dựng VM1 và cho các thành viên SSH bằng khóa qua Tailscale.
Người thực hiện: V1 (Hạ tầng & mạng). Các ô `<...>` là giá trị thật nhóm điền sau khi làm xong.

## 1. Lý do chọn Tailscale

- Mỗi thiết bị nhận một IP riêng dạng `100.x.x.x` trong một mạng ảo chung (tailnet), nên thành viên ở bất kỳ mạng nào cũng SSH tới VM1 được.
- Không phải mở cổng trên router, không phụ thuộc Wi-Fi/LAN của trường.
- Gói Personal miễn phí cho tối đa 6 người, đủ cho nhóm 5 người (dùng phi thương mại).
- Traffic đi qua kênh mã hóa WireGuard. SSH vẫn được gia cố riêng bằng OpenSSH theo yêu cầu đề.

## 2. Cấu hình VM1

| Hạng mục | Giá trị |
|---|---|
| Phần mềm ảo hóa | Oracle VirtualBox `<phiên bản>` |
| Tên VM trong VirtualBox | `VM1-lab-web01` |
| Hệ điều hành | Ubuntu 22.04 LTS Server (64-bit), bản không giao diện |
| Hostname | `lab-web01` |
| CPU / RAM | 2 vCPU / 2048 MB |
| Đĩa | 25 GB, VDI, Dynamically allocated, LVM mặc định |
| Card mạng | Adapter 1: NAT (ra Internet để `apt` và Tailscale) |
| IP Tailscale | `100.113.123.14` |
| Tài khoản quản trị | `<your-name>` (non-root, có sudo) |
| Dịch vụ cài khi cài đặt | OpenSSH server |
| Múi giờ | Asia/Ho_Chi_Minh |

### Các bước dựng VM1

1. Tải ISO Ubuntu Server 22.04 LTS và (tùy chọn) kiểm tra SHA256.
2. VirtualBox → New: đặt tên `VM1-lab-web01`, chọn ISO, tích **Skip Unattended Installation**, RAM 2048 MB, 2 CPU, đĩa 25 GB.
3. Settings → Network: Adapter 1 = **NAT**.
4. Chạy trình cài đặt: Ubuntu Server (không minimized), Use an entire disk (LVM), đặt server name `lab-web01`, tạo user quản trị, **tích Install OpenSSH server**, không chọn snap nào.
5. Gỡ ISO, reboot, đăng nhập.
6. Cập nhật và đặt múi giờ:

```bash
sudo apt update && sudo apt upgrade -y
sudo timedatectl set-timezone Asia/Ho_Chi_Minh
```

7. Kiểm tra:

```bash
hostnamectl            # Static hostname: lab-web01
sudo whoami            # root
id                     # có nhóm sudo
ping -c 3 8.8.8.8      # có Internet qua NAT
```

## 3. Cài Tailscale trên VM1

```bash
curl -fsSL https://tailscale.com/install.sh | sh
sudo tailscale up --hostname=lab-web01
```

1. Lệnh `up` in ra một đường link xác thực. Mở bằng trình duyệt trên máy host, đăng nhập tài khoản Tailscale của chủ tailnet và xác nhận thêm máy.
2. Kiểm tra:

```bash
tailscale ip -4                          # IP Tailscale của VM1
tailscale status
sudo systemctl is-enabled tailscaled     # enabled
```

3. Trong Admin console (Machines → `...` cạnh `lab-web01`) chọn **Disable key expiry** để VM không bị yêu cầu đăng nhập lại.
4. Không bật `tailscale up --ssh` (Tailscale SSH), vì đề yêu cầu cấu hình `sshd_config` với xác thực khóa nên nhóm dùng OpenSSH.

Kết quả: IP Tailscale của VM1 là `100.113.123.14`.

## 4. Mời thành viên vào tailnet

**Người mời (chủ tailnet):**

1. Vào Admin console → Users → **Invite users**.
2. Nhập email từng thành viên (hoặc tạo link mời) và gửi.

**Mỗi thành viên:**

1. Tải và cài Tailscale cho hệ điều hành của mình tại tailscale.com/download.
2. Đăng nhập bằng đúng tài khoản được mời và chấp nhận lời mời.
3. Kiểm tra kết nối:

```bash
tailscale status          # thấy lab-web01
ping <IP-Tailscale-VM1>   # hoặc ping lab-web01 nếu MagicDNS bật
```

Phương án thay thế: mỗi người tạo tailnet riêng, chủ VM dùng **node sharing** (Machines → `...` → Share) để chia sẻ `lab-web01`.

## 5. Đăng nhập vào VM 
> Chi tiết tại huong-dan-login-vm.md

## 6. Bằng chứng kiểm tra (chụp ảnh cho báo cáo)

- [ ] `hostnamectl`, `id`, `ping 8.8.8.8` trên VM1
- [ ] `tailscale status` trên VM1 và trên máy một thành viên
- [ ] Admin console hiển thị danh sách thành viên và thiết bị
- [ ] Mỗi thành viên SSH vào bằng khóa thành công
- [ ] `sudo sshd -T | grep ...` cho thấy cấu hình đã áp dụng
- [ ] `ssh root@<IP>` bị từ chối
- [ ] Đăng nhập bằng mật khẩu bị từ chối (`Permission denied (publickey)`)
- [ ] User không nằm trong `AllowUsers` bị từ chối

## 7. Lưu ý vận hành

- VM1 phải đang chạy (và máy host đang bật) thì thành viên mới truy cập được.
- Khi bật UFW, cho SSH đi qua giao diện Tailscale để không tự khóa mình: `sudo ufw allow in on tailscale0 to any port 22 proto tcp`, và mở thêm 80/443 cho web demo.
- VM2 cài Tailscale tương tự và dùng IP Tailscale để `rsync` từ VM1.
- Chụp snapshot `01-base-os` sau khi cài xong Tailscale và trước khi tạo khóa cho thành viên.
- Không đưa khóa riêng tư, mật khẩu hay token Tailscale vào repo Git.

## 8. Xử lý sự cố thường gặp

| Triệu chứng | Cách xử lý |
|---|---|
| `ping lab-web01` không ra tên | Bật MagicDNS trong Admin console → DNS, hoặc dùng IP Tailscale |
| Thành viên không thấy `lab-web01` | Kiểm tra đã chấp nhận lời mời và đăng nhập đúng tài khoản; chạy `tailscale status` |
| `Permission denied (publickey)` | Kiểm tra quyền `~/.ssh` (700), `authorized_keys` (600), chủ sở hữu đúng user, và user có trong `AllowUsers` |
| Vẫn đăng nhập được bằng mật khẩu sau khi tắt | File khác trong `sshd_config.d/` đặt giá trị trước; kiểm tra bằng `sudo sshd -T` và đặt tên file hardening bắt đầu bằng `01-` |
| VM mất kết nối Tailscale sau reboot | `sudo systemctl status tailscaled`, đảm bảo `enabled`; kiểm tra key expiry đã tắt |
| `apt` hoặc Tailscale không ra mạng | Kiểm tra Adapter 1 là NAT và VM đã nhận IP (`ip -br a`) |
