# DEMO 1 — KHỞI ĐỘNG VÀ KIỂM TRA TRẠNG THÁI HỆ THỐNG

| Mục | Nội dung |
|---|---|
| **Người trình bày** | **V3** (cấu hình Flask, systemd), trình bày một mình toàn bộ Demo 1 |
| **Phần được trình bày thuộc về** | Hạ tầng, mạng, UFW, fstab (V1); Nginx (V2); PostgreSQL, backup timer (V4); health-check/logrotate timer (V5) |
| **Thời lượng mục tiêu** | 2:00 nếu bỏ phép thử cổng `18080`; tối đa 2:30 nếu có phép thử này |
| **VM chính** | `lab-web01` (VM1), Tailscale `100.113.123.14` |
| **VM nhận backup** | `lab-backup01` (VM2), Tailscale `100.90.249.39` |

> Đúng nguyên tắc nhóm: người trình bày **không** phải người cấu hình phần này, nên phải đọc hiểu kỹ trước khi demo.

## 1. Mục tiêu

Chứng minh hệ thống đã khởi động đúng: hostname có ý nghĩa, UFW bật và mặc định chặn chiều vào, các dịch vụ cốt lõi `active`/`enabled`, các systemd timer đã được lập lịch, và VM2 có vùng backup riêng mount qua `/etc/fstab`. Phần UFW bổ sung kiểm chứng rằng một cổng được phép truy cập được, còn một cổng thử nghiệm không có rule allow bị chặn thực sự.

**Phạm vi:** không thay đổi rule UFW hay cấu hình dịch vụ trong buổi demo. Phép thử UFW chuyên biệt dùng một listener tạm thời trên cổng thử nghiệm, chỉ thực hiện nếu đã kiểm tra trước trong rehearsal; dừng listener ngay sau khi kiểm tra. Các kiểm tra cấu hình còn lại chỉ đọc trạng thái.

## 2. Đọc hiểu trước khi bắt tay vào làm

Không chỉ chạy lệnh để lấy ảnh. Với mỗi lệnh phải biết: nó kiểm tra gì, kết quả mong đợi là gì, nếu khác thì xử lý thế nào.

### 2.1. Nhận diện máy và mạng

```bash
hostnamectl | head -n 5
ip -br addr
tailscale ip -4
```

Cần hiểu:
- `lab-web01` là máy dịch vụ (Web, app, DB, bảo mật, bộ công cụ); `lab-backup01` chỉ nhận sao lưu.
- Theo `contract.md`, nhóm dùng card **NAT** của VirtualBox và truy cập qua **Tailscale** (không dùng Host-Only, không đặt IP tĩnh). Interface `tailscale0` mang IP `100.x.x.x` dùng để các thành viên và VM1↔VM2 liên lạc. Đây là điểm khác so với gợi ý của đề (Host-Only/IP tĩnh), nên báo cáo cần nêu lý do và đánh đổi.

### 2.2. Kiểm tra Firewall và chứng minh UFW chặn kết nối

#### 2.2.1. Xác định dịch vụ đang lắng nghe

Chạy trên VM1:

```bash
sudo ss -lntp
# Có thể lọc các cổng chính của nhóm:
sudo ss -lntp | grep -E ':(22|80|443|8000|5432)\b'
```

Đối chiếu theo cấu hình thực tế của nhóm:

| Cổng | Dịch vụ | Mục đích | Điều cần quan sát |
|---|---|---|---|
| `22` (hoặc port SSH thực tế) | SSH | Quản trị server | Có listener trên địa chỉ nhận kết nối quản trị |
| `80` | Nginx HTTP | Nhận HTTP và chuyển hướng HTTPS | Nginx lắng nghe trên địa chỉ mạng |
| `443` | Nginx HTTPS | Phục vụ website qua HTTPS | Nginx lắng nghe trên địa chỉ mạng |
| `8000` | Flask/Gunicorn | API nội bộ | Theo thiết kế hiện tại, dự kiến chỉ bind `127.0.0.1:8000` |
| `5432` | PostgreSQL | Database nội bộ | Theo thiết kế hiện tại, dự kiến chỉ bind `127.0.0.1:5432` |

Không suy ra trạng thái chỉ từ số port. Hãy đọc cột `Local Address:Port`: `127.0.0.1` chỉ nhận kết nối loopback, còn `0.0.0.0` hoặc địa chỉ interface cụ thể có thể nhận kết nối qua interface tương ứng.

#### 2.2.2. Kiểm tra chính sách và rule UFW

```bash
sudo ufw status verbose
sudo ufw status numbered
```

Cần giải thích theo output thật:
- `Status: active` nghĩa là UFW đang bật.
- `Default: deny (incoming), allow (outgoing)` là chính sách mặc định chặn kết nối vào và cho phép kết nối đi.
- Theo `contract.md` mục 10, VM1 dự kiến cho phép SSH, HTTP và HTTPS; VM2 dự kiến chỉ cho phép SSH. Đối chiếu với từng rule hiện ra, không đọc thuộc bảng này thay cho output thực tế.
- **Đối chiếu source repo:** `contract.md` mô tả chính sách dự kiến; `docs/tailscale-vm1-setup.md` có hướng dẫn cho phép SSH qua `tailscale0`. File rule UFW nộp kèm trong `configs/ufw/` phải khớp từng dòng với output `ufw status verbose` trên VM. Nếu lệch, output trên VM là trạng thái thực tế và file trong repo phải được cập nhật trước khi nộp.
- Port `8000` và `5432` không được mở công khai theo thiết kế; hai dịch vụ dự kiến chỉ bind vào `127.0.0.1`.
- Kiểm tra kỹ rule theo interface, đặc biệt rule liên quan `tailscale0`. Repo không lưu ruleset runtime do Tailscale tạo; nếu client đi qua `tailscale0`, phải xác minh đường xử lý gói trên VM và bằng log. Không mặc định `ufw status numbered` đã thể hiện toàn bộ netfilter path. Chỉ dùng phép thử riêng nếu rehearsal xác nhận gói từ client thực sự bị UFW chặn.
- Không nói “chỉ mở 22/80/443” nếu output còn rule khác; giải thích từng rule đang hiển thị.

#### 2.2.3. Xác nhận cổng HTTPS được phép

Từ máy client (khác VM1):

```bash
nc -vz -w 3 100.113.123.14 443
curl -sk --resolve app.lab.local:443:100.113.123.14 \
  -o /dev/null -w 'HTTP %{http_code}\n' https://app.lab.local/health
```

Kết quả mong đợi: `nc` kết nối thành công; lệnh `curl` in `HTTP 200` nếu app và DB đang khỏe. Nếu máy client đã phân giải `app.lab.local` đúng thì bỏ `--resolve` và dùng `curl -sk -o /dev/null -w 'HTTP %{http_code}\n' https://app.lab.local/health`.

Dùng hostname giúp Nginx chọn đúng virtual host; truy cập bằng IP trực tiếp có thể không khớp `server_name` hoặc chứng chỉ của lab.

#### 2.2.4. Thử kết nối trực tiếp vào Flask và PostgreSQL

Từ máy client khác VM1:

```bash
nc -vz -w 3 100.113.123.14 8000
nc -vz -w 3 100.113.123.14 5432
```

Kết quả mong đợi: không kết nối trực tiếp được tới hai cổng này.

**Giới hạn của phép thử:** theo thiết kế hiện tại, Flask và PostgreSQL chỉ bind vào `127.0.0.1`. Vì vậy kết nối từ máy ngoài thất bại có thể là do dịch vụ không lắng nghe trên interface mạng, chứ chưa chứng minh riêng UFW đã chặn. Hãy ghép kết quả `ss -lntp` với `ufw status verbose`; không kết luận “UFW đã chặn 8000/5432” chỉ dựa vào `nc` thất bại.

#### 2.2.5. Phép thử riêng để chứng minh UFW chặn một cổng

Đây là phép thử bổ sung, chỉ dùng khi đã rehearsal thành công. Mục tiêu là có một dịch vụ **đang lắng nghe trên địa chỉ mạng của VM1**, nhưng cổng đó **không có rule UFW cho phép**.

**Kiểm tra trước khi chạy (VM1):**

```bash
# Ví dụ chọn cổng thử nghiệm 18080; xác nhận cổng chưa có listener:
sudo ss -lntp | grep ':18080' || true

# Đọc lại toàn bộ rule và xác nhận không có rule allow cho 18080:
sudo ufw status numbered
```

Chỉ tiếp tục nếu cổng không bị chương trình khác sử dụng và không có rule allow phù hợp. Cũng phải xem các rule theo interface; nếu lưu lượng từ client đi qua `tailscale0` được một rule khác cho phép thì cổng này không dùng được để chứng minh default deny trên đường đi đó.

**Mở listener tạm thời trên VM1** (giữ terminal này mở):

```bash
python3 -m http.server 18080 --bind 0.0.0.0
```

Ở terminal VM1 thứ hai, xác nhận listener thực sự tồn tại:

```bash
sudo ss -lntp | grep ':18080'
```

Từ client có đường mạng đã được xác minh ở rehearsal, thử kết nối:

```bash
nc -vz -w 3 100.113.123.14 18080
```

Kết quả mong đợi nếu UFW chặn trên đúng đường mạng: kết nối không thành công (có thể timeout hoặc bị từ chối tùy action/rule). **Chỉ kết luận UFW đã chặn khi có bằng chứng log tương ứng** ở bước 2.2.6, hoặc đã xác minh rõ đường đi và rule áp dụng trong rehearsal. Nếu kết nối thành công, không nói rằng UFW đã chặn; kiểm tra lại rule theo interface và đường đi của gói tin.

**Phương án đường mạng khác (thử ở rehearsal):** Tailscale thường có quy tắc riêng cho `tailscale0`, nên gói đi qua đường này có thể không chứng minh được default deny. Khi đó thử đi qua card NAT của VirtualBox (thêm port forwarding từ máy host tới cổng `18080` của VM1, gói vào bằng interface NAT chứ không phải `tailscale0`). Chỉ dùng đường nào cho cả kết quả kết nối thất bại lẫn log `UFW BLOCK` khớp nhau. Nếu không đường nào đạt thì bỏ phép thử `18080`.

Sau khi thử xong, quay lại terminal chạy `python3 -m http.server` và nhấn `Ctrl+C`. Đây chỉ là listener tạm thời, không tạo service hay rule firewall lâu dài.

#### 2.2.6. Kiểm tra log firewall

Trước tiên xem trạng thái logging trong `sudo ufw status verbose`. Nếu logging đã bật, tìm sự kiện gần thời điểm thử nghiệm:

```bash
sudo journalctl -k --since "5 minutes ago" | grep -E 'UFW.*(BLOCK|LIMIT)' | tail -n 20
```

Hoặc, nếu hệ thống ghi log UFW vào file:

```bash
sudo grep -E 'UFW.*(BLOCK|LIMIT)' /var/log/ufw.log | tail -n 20
```

Với phép thử cổng `18080`, tìm dòng có đích là port `18080` và địa chỉ nguồn tương ứng với máy client. Nếu không có log, kiểm tra `Logging:` trong output UFW và cấu hình nơi ghi log; không tự bật logging hay đổi cấu hình ngay trong demo chỉ để tạo ảnh. Nếu logging không được bật từ trước, ghi rõ giới hạn này và dùng kết quả rehearsal đã được xác minh.

### 2.3. Kiểm tra dịch vụ

```bash
for s in nginx labapp postgresql@14-main ssh fail2ban auditd ufw tailscaled; do
  printf '%-18s active=%-10s enabled=%s\n' \
    "$s" "$(systemctl is-active "$s" 2>/dev/null || true)" \
    "$(systemctl is-enabled "$s" 2>/dev/null || true)"
done
```

Cần hiểu:
- `active` = đang chạy lúc này; `enabled` = tự khởi động khi boot. Hai trạng thái độc lập.
- `postgresql.service` chỉ là unit "vỏ" (luôn `active (exited)`), dịch vụ thật là `postgresql@14-main`. Vì vậy vòng lặp dùng tên cụm.
- `ufw` hiển thị `active` nhưng thực chất là oneshot nạp rule vào kernel.
- Nếu unit không tồn tại (ví dụ phiên bản PostgreSQL khác), tra tên đúng bằng `systemctl list-units 'postgresql*'` thay vì sửa output cho đẹp.

### 2.4. Kiểm tra lịch chạy tự động

```bash
systemctl list-timers --all 'lab-*'
```

Cần hiểu:
- Nhóm có 3 timer (theo các file `lab-*.timer`):

  | Timer | Lịch | Service được kích hoạt | Việc làm |
  |---|---|---|---|
  | `lab-backup.timer` | Hằng ngày 02:00 (`Persistent=true`, trễ ngẫu nhiên ≤ 60 giây) | `lab-backup.service` | Backup DB + web, rsync sang VM2 |
  | `lab-healthcheck.timer` | 1 phút sau khi boot, rồi **mỗi 5 phút** | `lab-healthcheck.service` | Kiểm tra CPU/RAM/disk/dịch vụ/cổng, gửi cảnh báo |
  | `lab-logrotate.timer` | Hằng ngày (`daily`, trễ ngẫu nhiên ≤ 5 phút) | `lab-logrotate.service` | Xoay mọi log trong `/var/log/ops-toolkit/` |
- Cột `NEXT` là lần chạy tới, `LAST` là lần chạy gần nhất, `UNIT` là timer, `ACTIVATES` là service mà timer kích hoạt.
- Timer `active` **không** chứng minh script đã chạy thành công. Muốn biết phải xem `journalctl -u lab-backup.service -n 20 --no-pager`.

### 2.5. Vùng backup riêng trên VM2

Chạy trên VM2:

```bash
sudo ufw status
findmnt /srv/backup
lsblk -f
grep -n '/srv/backup' /etc/fstab
df -h /srv/backup
ls -ld /srv/backup/lab-web01
sudo findmnt --verify
```

Cần hiểu:
- `findmnt /srv/backup` cho thấy thiết bị, filesystem và tùy chọn mount.
- Dòng trong `/etc/fstab` dùng **UUID** (không dùng `/dev/sdb1`, vì tên thiết bị có thể đổi sau reboot).
- `/srv/backup/lab-web01` thuộc `backupuser`, chỉ user này được ghi.
- Muốn chứng minh mount "tồn tại sau reboot" phải **reboot VM2 trong buổi rehearsal** rồi chạy lại `findmnt`; không reboot trong buổi demo chính thức.

## 3. Điều kiện trước demo

- [ ] VM1, VM2 khởi động xong, SSH vào được cả hai (mở sẵn 2 cửa sổ terminal: VM1 và VM2).
- [ ] Hostname và IP đúng với sơ đồ trong báo cáo.
- [ ] UFW bật; đã đọc và giải thích được từng rule, bao gồm rule theo interface nếu có.
- [ ] Đã rehearsal các phép thử từ máy client: HTTPS `443` kết nối được; thử `8000`/`5432` chỉ được dùng làm bằng chứng dịch vụ không truy cập trực tiếp, không mặc định quy nguyên nhân cho UFW.
- [ ] Nếu dùng phép thử UFW riêng ở cổng `18080`: đã xác nhận cổng chưa có listener/rule allow, listener tạm bind `0.0.0.0`, client đi qua đường mạng chịu tác động của UFW, và log ghi nhận gói bị chặn. Nếu không đạt đủ điều kiện, bỏ phép thử này và không khẳng định đã chứng minh UFW chặn bằng cổng thử nghiệm.
- [ ] Đã chuẩn bị terminal listener và terminal client (nếu dùng phép thử `18080`); biết cách dừng listener bằng `Ctrl+C`.
- [ ] Mọi service trong vòng lặp ở mục 2.3 hiển thị `active`; không có dòng bất thường chưa giải thích.
- [ ] Các timer cần trình bày đã được cài và enable (`systemctl list-timers --all 'lab-*'`).
- [ ] **Kiểm tra `ExecStart` và kết quả chạy thực tế của cả ba service** trên VM1, không giả định trước đường dẫn nào sai:

  ```bash
  ls -l /opt/ops-toolkit/*.sh
  for unit in lab-backup.service lab-healthcheck.service lab-logrotate.service; do
    echo "===== $unit ====="
    sudo systemctl show "$unit" -p ExecStart -p Result -p ExecMainStatus
  done
  ```

  Đối chiếu từng `ExecStart` với file script thực sự tồn tại và quyền thực thi. Ghi nhận `Result`/`ExecMainStatus` đúng như VM trả về; nếu có trạng thái bất thường thì xem `journalctl -u <unit>`, không kết luận trước rằng unit đang lỗi.
- [ ] Đã reboot VM2 ở rehearsal và xác nhận mount vẫn còn.
- [ ] Đã chụp ảnh output thật ở rehearsal.

## 4. Trình tự trình bày trực tiếp (khoảng 2–3 phút)

| Giây | Việc làm | Lời dẫn gợi ý |
|---|---|---|
| 0–15 | Giới thiệu 2 VM; `hostnamectl \| head -n 5` | "VM1 chạy web/app/DB; VM2 là máy nhận bản sao lưu. Hai máy liên lạc qua Tailscale." |
| 15–35 | VM1: `sudo ss -lntp` (hoặc lệnh lọc ở mục 2.2.1) | "Đây là các cổng đang thực sự lắng nghe. Nginx phục vụ 80/443; Flask và PostgreSQL được thiết kế chỉ bind localhost." |
| 35–55 | VM1: `sudo ufw status verbose` và `sudo ufw status numbered` | "UFW đang bật, mặc định chặn chiều vào. Đây là các rule hiện có trên máy; nhóm chỉ mở các dịch vụ cần thiết theo cấu hình thực tế." |
| 55–75 | Client: `nc` port 443 và `curl` `/health` như mục 2.2.3 | "HTTPS truy cập được qua Nginx và health endpoint phản hồi." |
| 75–95 | Client: thử `nc` port 8000/5432 như mục 2.2.4 | "Không truy cập trực tiếp được app/DB. Kết quả này được giải thích cùng bind address trong `ss`, không quy hết cho UFW." |
| 95–125 | (Nếu rehearsal đã xác minh) thử cổng UFW riêng `18080`, xem log BLOCK | "Một dịch vụ thử nghiệm đang lắng nghe trên địa chỉ mạng nhưng không có rule allow; log ghi nhận gói bị UFW chặn." |
| 125–150 | Vòng lặp `active`/`enabled`, timer; nếu cần VM2 `findmnt /srv/backup` | "Các dịch vụ và timer đã được cài; VM2 có vùng lưu backup mount riêng." |

Để giữ thời lượng, có thể chuẩn bị sẵn các terminal và listener trước khi bắt đầu. Nếu không có bằng chứng log BLOCK cho cổng thử nghiệm, bỏ dòng 95–125 và không đọc lời dẫn khẳng định UFW đã chặn cổng đó.

**Không** thêm/xóa rule UFW, không đổi cấu hình mạng, không dừng dịch vụ hệ thống và không để listener thử nghiệm chạy sau demo. Chỉ phép thử listener tạm thời ở mục 2.2.5 được bật rồi dừng ngay trong phạm vi kiểm chứng.

## 5. Bằng chứng cần lưu

| Tên ảnh | Nội dung phải nhìn thấy | Chú thích gợi ý cho báo cáo |
|---|---|---|
| `ports-listening.png` | Output `ss -lntp` cho các cổng 22/80/443/8000/5432, nhìn rõ `Local Address:Port` | Phân biệt listener localhost và listener trên interface mạng |
| `ufw-status.png` | `Status: active`, `Default: deny (incoming)`, toàn bộ rule thực tế | Khoanh dòng Default và giải thích từng rule thật sự đang có |
| `https-allowed.png` | `nc` tới 443 thành công và HTTPS `/health` phản hồi | Chứng minh cổng HTTPS được phép và Nginx/app phản hồi |
| `ufw-private-ports.png` | Thử `nc` tới 8000/5432 thất bại, kèm output `ss` chỉ bind `127.0.0.1` | Ghi rõ đây là bằng chứng dịch vụ không expose trực tiếp, không phải bằng chứng độc lập rằng UFW chặn |
| `ufw-test-port-blocked.png` | Listener tạm trên `18080`, lệnh client thất bại và log UFW BLOCK có source/destination port tương ứng | Chỉ lưu/chỉ trình bày nếu rehearsal chứng minh gói bị chặn bởi UFW trên đúng đường mạng |
| `services-active.png` | Kết quả vòng lặp active/enabled | Khoanh cột `active=` |
| `timers.png` | Các timer `lab-*` và cột `NEXT` | Khoanh `lab-backup.timer` 02:00 |
| `fstab-mount.png` | `findmnt /srv/backup` và dòng `/etc/fstab` trên VM2 **sau reboot** | Ghi chú "chụp sau reboot ngày ..." |

Ảnh phải thấy prompt có hostname (`user@lab-web01`), không lộ password, token hay nội dung bí mật. Không chụp ảnh log nếu trong đó có dữ liệu nhạy cảm.

## 6. Khôi phục sau demo

Demo không thay đổi rule UFW hay cấu hình hệ thống. Nếu đã dùng listener thử nghiệm ở cổng `18080`, dừng bằng `Ctrl+C` và xác nhận không còn listener bằng `sudo ss -lntp | grep ":18080" || true`. Không để tiến trình thử nghiệm chạy nền. Nếu trong lúc rehearsal đã sửa rule hoặc cấu hình để xử lý lỗi, đưa chúng về cấu hình đã được nhóm duyệt và kiểm tra lại trước buổi demo.

## 7. Câu hỏi người trình bày phải trả lời được

| # | Câu hỏi | Gợi ý trả lời |
|---|---|---|
| 1 | Vì sao VM1 cần những cổng đang mở? Kẻ tấn công được lợi gì từ mỗi cổng? | 22: quản trị SSH (rủi ro dò mật khẩu/khai thác SSH). 80: nhận HTTP để trả 301. 443: phục vụ HTTPS (rủi ro tấn công tầng web/app). 8000 và 5432 được thiết kế chỉ bind localhost nên không công bố trực tiếp app/DB ra mạng; client đi qua Nginx để dùng ứng dụng. |
| 2 | `active` khác `enabled` thế nào? | `active`: đang chạy ngay bây giờ. `enabled`: sẽ tự chạy khi boot. Một service có thể đang chạy nhưng không enable, và ngược lại. |
| 3 | Timer khác cron ở điểm nào trong cách nhóm triển khai? | Timer là unit của systemd: log vào journald, có `Persistent=true` (chạy bù nếu máy tắt đúng giờ hẹn), `RandomizedDelaySec`, khai báo phụ thuộc (`After=postgresql.service`), quản lý bằng `systemctl`. |
| 4 | Timer có trong danh sách nhưng backup thất bại thì xem ở đâu? | `systemctl status lab-backup.service`, `journalctl -u lab-backup.service`, log `/var/log/ops-toolkit/backup.log`, và email cảnh báo. |
| 5 | Vì sao backup cần mount trên vùng lưu trữ riêng? | Tách khỏi đĩa hệ điều hành (backup đầy đĩa không làm sập OS/dịch vụ), dễ quản lý quyền và dung lượng, mount bằng UUID nên bền sau reboot. |
| 6 | `nc` tới 8000 thất bại có đủ chứng minh UFW chặn không? | Không. Nếu Flask chỉ bind `127.0.0.1:8000`, máy ngoài không kết nối được ngay cả khi không xét UFW. Phải xem `ss`, rule UFW và nếu muốn chứng minh riêng UFW thì dùng listener thử nghiệm bind địa chỉ mạng cùng log BLOCK. |
| 7 | Vì sao phải xác minh đường đi của gói tin khi thử UFW qua Tailscale? | Rule theo interface có thể cho phép lưu lượng qua `tailscale0`; do đó phải đọc các rule thực tế và kiểm tra log. Nếu gói đi qua rule allow khác hoặc không có log BLOCK, không thể kết luận phép thử chứng minh default deny. |
| 8 | Nếu cổng thử nghiệm kết nối được thì phải làm gì? | Không kết luận UFW đã chặn. Kiểm tra rule theo interface/nguồn/đích và chọn lại đường thử nghiệm ở rehearsal; không thêm rule hoặc đổi firewall ngay trong demo. |

## 8. Tiêu chí hoàn thành

- [ ] Trình bày được vai trò của hai VM.
- [ ] Giải thích được mọi rule UFW đang hiển thị.
- [ ] Phân biệt được cổng dịch vụ không lắng nghe trên interface mạng với cổng bị UFW chặn.
- [ ] Nếu trình bày phép thử UFW riêng, có listener trên cổng thử nghiệm, phép thử từ client và log BLOCK khớp nhau.
- [ ] Phân biệt được `active` và `enabled`.
- [ ] Chỉ ra được timer và service tương ứng.
- [ ] Chỉ ra được mount `/srv/backup` và dòng fstab trên VM2.
- [ ] Một người trình bày liền mạch từ đầu đến cuối, hoàn thành trong khoảng 2 phút (tối đa 2:30).

## 9. Sự cố thường gặp

| Hiện tượng | Nguyên nhân thường gặp | Xử lý |
|---|---|---|
| `nc` tới 8000/5432 thất bại | Flask/PostgreSQL chỉ bind `127.0.0.1`; không nhất thiết do UFW | Xem `sudo ss -lntp` và `sudo ufw status verbose`; diễn giải đúng là dịch vụ không expose trực tiếp |
| Listener thử nghiệm 18080 vẫn truy cập được | Có rule allow theo nguồn/interface (có thể là rule cho `tailscale0`) hoặc client đi qua đường không bị rule dự kiến chặn | Dừng listener; kiểm tra `ufw status numbered` và xác minh lại đường mạng ở rehearsal; không tuyên bố UFW đã chặn |
| Kết nối tới 18080 thất bại nhưng không thấy log BLOCK | UFW logging có thể đang tắt, log nằm ở nơi khác, hoặc lỗi không xuất phát từ UFW | Kiểm tra `Logging:` và log kernel/file; chỉ kết luận có bằng chứng khi đối chiếu được sự kiện BLOCK phù hợp |
| `python3 -m http.server` báo address already in use | Đã có tiến trình dùng cổng thử nghiệm | Không kill tiến trình lạ; chọn cổng chưa dùng sau khi kiểm tra lại `ss` và rule UFW trong rehearsal |
| `postgresql` hiện `active` nhưng DB không chạy | Unit vỏ luôn `active (exited)` | Kiểm tra `postgresql@14-main` và `pg_lsclusters` |
| Không thấy timer của health-check/logrotate | Chưa tạo unit | Báo V5 tạo trước demo; không tạo trong lúc demo |
| `findmnt` không ra gì trên VM2 | Đĩa chưa mount hoặc sai UUID | `sudo mount -a`, kiểm tra `blkid` và fstab. Xử lý trước buổi demo |
| Timer `active` nhưng service không chạy thành công | Có thể do `ExecStart` không khớp file thực tế, thiếu quyền thực thi, lỗi interpreter hoặc lỗi lúc script chạy | Kiểm tra `sudo systemctl show <unit> -p ExecStart -p Result -p ExecMainStatus`, `ls -l` đúng file được gọi và `sudo journalctl -u <unit> -n 20 --no-pager`. Chỉ sửa nguyên nhân đã xác định; không mặc định là sai đường dẫn |
| Có rule UFW lạ | Rule thử nghiệm còn sót lại | Dọn ở rehearsal; nếu là rule hợp lệ thì phải ghi lý do trong báo cáo |

**Đối chiếu đề:** PDF đồ án, mục 2.1–2.2, mục 3.1, mục 8 (bước 1) và bảng kiểm trang 10–11.
