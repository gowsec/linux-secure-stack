# Chính sách tường lửa UFW (V1)

Script áp dụng: [`apply-ufw.sh`](apply-ufw.sh). Thay cho `.gitkeep` (xóa `.gitkeep` khi thêm các file này).

## 1. Chính sách

Mặc định: `deny (incoming)`, `allow (outgoing)`, logging `low`.

| VM | Rule | Cổng | Mở cho | Lý do |
|---|---|---|---|---|
| VM1 `lab-web01` | `allow in on tailscale0 to any port 22 proto tcp` | 22/tcp | Chỉ interface `tailscale0` | Quản trị SSH, không để lộ SSH ra card NAT/Internet |
| VM1 | `allow 80/tcp` | 80/tcp | Mọi nguồn | Nhận HTTP và trả 301 sang HTTPS |
| VM1 | `allow 443/tcp` | 443/tcp | Mọi nguồn | Phục vụ app/site qua TLS (Nginx) |
| VM2 `lab-backup01` | `allow in on tailscale0 to any port 22 proto tcp` | 22/tcp | Chỉ `tailscale0` | Quản trị và nhận rsync từ VM1 |
| Cả hai | *không mở* 8000, 5432 | — | — | App và PostgreSQL chỉ bind `127.0.0.1`; Nginx là cửa duy nhất |

**Đã gỡ so với cấu hình cũ:**
- `allow in on tailscale0` (không giới hạn cổng) vì mở mọi cổng trên tailnet, vi phạm "chỉ mở đúng cổng cần dùng";
- `allow 22/tcp` công khai.

## 2. Kẻ tấn công được lợi gì từ mỗi cổng (cho vấn đáp)

| Cổng | Lợi cho kẻ tấn công | Biện pháp giảm rủi ro của nhóm |
|---|---|---|
| 22 (SSH) | Dò mật khẩu, khai thác lỗ hổng sshd để có shell | Chỉ nhận từ tailnet; tắt root; xác thực khóa; `AllowUsers`; fail2ban |
| 80 (HTTP) | Quét/thăm dò Nginx; nghe lén nếu client dùng HTTP lần đầu | Chỉ trả 301, không phục vụ nội dung |
| 443 (HTTPS) | Tấn công tầng web/app (injection, DoS), lỗ hổng TLS/Nginx | TLS 1.2+, role DB đặc quyền tối thiểu, app chỉ truy cập DB qua localhost |
| 8000, 5432 (đóng) | Truy cập thẳng app/DB, bỏ qua Nginx | Không mở và chỉ bind `127.0.0.1` |

## 3. Áp dụng (làm lần lượt, từng VM)

Chuẩn bị: snapshot VM, mở sẵn **console VirtualBox** và một phiên SSH **qua Tailscale** (script từ chối chạy nếu phiên hiện tại không qua Tailscale).

```bash
sudo bash /home/backupuser/apply-ufw.sh -r vm2 -n          # xem kế hoạch (dry-run)
sudo bash /home/backupuser/apply-ufw.sh -r vm2 -o ufw-vm2-status.txt   # gõ APPLY khi được hỏi
# Kiểm tra từ máy khác: ssh qua Tailscale tới VM2 vẫn vào được, rồi mới làm VM1
sudo bash /opt/ops-toolkit/configs/apply-ufw.sh -r vm1 -n
sudo bash /opt/ops-toolkit/configs/apply-ufw.sh -r vm1 -o ufw-vm1-status.txt
```

Chỉ bật/đổi UFW sau khi V2, V3, V4 xác nhận xong phần của mình. Lưu hai file `ufw-vm*-status.txt` vào `configs/ufw/` làm bằng chứng. Cập nhật mục UFW trong `docs/contract.md` (SSH chỉ qua `tailscale0`).

## 4. Kiểm chứng sau khi áp dụng

Từ máy client hoặc VM2 qua Tailscale tới VM1 (`100.113.123.14`):

```bash
nc -vz -w 3 100.113.123.14 22     # kết nối được (qua tailscale0)
nc -vz -w 3 100.113.123.14 443    # kết nối được
nc -vz -w 3 100.113.123.14 80     # kết nối được
nc -vz -w 3 100.113.123.14 8000   # thất bại (dịch vụ chỉ bind localhost, không phải bằng chứng riêng của UFW)
```

**Phép thử chứng minh UFW chặn (cổng 18080)** — cần listener `python3 -m http.server 18080 --bind 0.0.0.0` trên VM1:
- Nếu `nc` tới `18080` **thất bại** và `journalctl -k | grep 'UFW BLOCK'` thấy dòng `DPT=18080` thì UFW chặn cả lưu lượng Tailscale, ghi vào báo cáo.
- Nếu `nc` **kết nối được**, có thể quy tắc netfilter do Tailscale tạo chấp nhận gói từ `tailscale0` trước UFW (chưa kiểm chứng trên VM của nhóm). Khi đó **không** nói UFW chặn lưu lượng tailnet; ghi giới hạn này vào báo cáo và dùng Tailscale ACL nếu cần lọc tiếp.

## 5. Gỡ rối và hoàn tác

- Bị khóa SSH: vào console VirtualBox, chạy `sudo ufw allow 22/tcp` rồi sửa lại.
- Quay lại chính sách cũ: snapshot, hoặc `sudo ufw allow in on tailscale0` và `sudo ufw allow 22/tcp`.
- Mọi lệnh xóa rule không tồn tại chỉ cảnh báo, không dừng script.
