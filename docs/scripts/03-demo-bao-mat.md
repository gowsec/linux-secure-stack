# DEMO 3 — BẢO MẬT HỆ THỐNG

| Mục | Nội dung |
|---|---|
| **Người trình bày** | **V5** (Bash toolkit), trình bày một mình SSH → fail2ban → auditd → Lynis |
| **Phần được trình bày thuộc về** | SSH hardening, UFW: V1; fail2ban, auditd, Lynis: V2 (theo phân công V2) |
| **Thời lượng mục tiêu** | Khoảng 2 phút (tối đa 2,5 phút) |
| **Máy kiểm thử** | VM2 (`100.90.249.39`) tạo kết nối SSH thất bại tới VM1 (`100.113.123.14`); VM1 ghi nhận |

## 1. Mục tiêu

Chứng minh nhóm đã: (1) gia cố SSH, (2) có fail2ban bảo vệ SSH và **ban trực tiếp** một IP kiểm thử, (3) auditd theo dõi `/etc/passwd` và `/etc/shadow` với dấu vết đọc được, (4) có điểm Lynis cụ thể và ít nhất ba mục đã khắc phục có bằng chứng trước/sau.

## 2. Đọc hiểu trước khi bắt tay vào làm

### 2.1. SSH hardening (VM1)

```bash
sudo sshd -T | grep -Ei '^(permitrootlogin|passwordauthentication|pubkeyauthentication|allowusers|port) '
sudo sshd -t && echo "sshd syntax OK"
ls /etc/ssh/sshd_config.d/
sudo cat /etc/ssh/sshd_config.d/01-hardening.conf
```

Cần hiểu:
- Theo `contract.md` mục 10: `PermitRootLogin no`, `PasswordAuthentication no`, `PubkeyAuthentication yes`, `AllowUsers <danh sách thành viên>`, đặt trong `/etc/ssh/sshd_config.d/01-hardening.conf`.
- `sshd -T` in cấu hình **đang hiệu lực** (sau khi gộp mọi file); `sshd -t` chỉ kiểm tra cú pháp.
- Mỗi thiết lập chặn điều gì: tắt root → không bị tấn công thẳng vào tài khoản có quyền cao nhất; tắt mật khẩu → vô hiệu hóa dò mật khẩu; `AllowUsers` → chỉ tài khoản liệt kê mới được vào.
- Đánh đổi: nếu mất khóa riêng hoặc `AllowUsers` thiếu người thì bị khóa ngoài (vì VM chỉ vào được qua Tailscale nên phải có console VirtualBox dự phòng).
- Nếu nhóm giữ đăng nhập mật khẩu để demo thì phải nói rõ và **không** nói "đã tắt mật khẩu" khi output chưa chứng minh.

### 2.2. fail2ban (VM1)

```bash
sudo fail2ban-client status
sudo fail2ban-client status sshd
sudo cat /etc/fail2ban/jail.d/sshd.local
sudo tail -n 20 /var/log/fail2ban.log
```

Cần hiểu:
- Cấu hình của nhóm (`configs/fail2ban/sshd.local`): `maxretry = 5`, `findtime = 10m`, `bantime = 1h`. Nghĩa là 5 lần thất bại trong 10 phút thì ban 1 giờ.
- Dòng `Filter` và `Actions` của `status sshd`: `Currently failed` (số lần sai đang tính), `Total failed`, `Currently banned`, `Total banned`, `Banned IP list`.
- Dòng `File list` hoặc `Journal matches` cho biết jail đọc log ở đâu (file `/var/log/auth.log` hay journald).
- fail2ban không thay thế khóa SSH, UFW hay chính sách mật khẩu: nó chỉ phản ứng **sau khi** có lần thử thất bại.
- **Không** thêm IP Tailscale vào `ignoreip`, nếu không IP kiểm thử sẽ không bao giờ bị ban.
- **Giới hạn của source:** `configs/fail2ban/sshd.local` chỉ đặt `enabled`, `maxretry`, `findtime`, `bantime`; không khai báo `banaction`/action cụ thể. Vì vậy repo không đủ căn cứ để khẳng định client sau khi bị ban sẽ `timeout` hay `Connection refused`; hành vi phải lấy từ action hiệu lực và kết quả SSH thực tế trên VM.
- Rule UFW nằm trong `configs/ufw/` và phải khớp output `ufw status` trên VM. Tài liệu Tailscale hướng dẫn cho phép SSH vào `tailscale0`; điều đó không chứng minh gói thử từ VM2 chắc chắn bị UFW hay fail2ban chặn trên đường Tailscale. Phép thử cổng UFW riêng được mô tả ở Demo 1 mục 2.2.5; không dùng `fail2ban status` làm bằng chứng thay cho UFW hoặc ngược lại.

**Bước bắt buộc ở rehearsal (kiểm tra kiểu tấn công có được fail2ban đếm):** chạy một lần vòng lặp ở mục 4A bước 3 rồi xem `Currently failed` có tăng không. Nếu **không tăng** thì bộ lọc `sshd` (chế độ `normal`) không khớp kiểu log của lần thử, cần cho tạm `mode = aggressive` vào `[sshd]` của `configs/fail2ban/sshd.local`, deploy lại, `sudo fail2ban-client reload` và thử lại. Phải làm xong trước buổi bảo vệ; không chỉnh khi demo.

### 2.3. auditd (VM1)

```bash
sudo systemctl status auditd --no-pager | head -n 5
sudo auditctl -l
sudo auditctl -s | grep -E 'enabled'
ls /etc/audit/rules.d/
sudo grep -E 'identity|shadow|passwd' /etc/audit/audit.rules
```

Cần hiểu:
- Luật của nhóm (`configs/auditd/50-identity-files.rules`):
  - `-w /etc/passwd -p wa -k identity-files`: theo dõi **ghi** và **đổi thuộc tính**.
  - `-w /etc/shadow -p rwa -k identity-files`: thêm cả **đọc** (`r`), nên `cat /etc/shadow` sẽ bị ghi lại.
  - `99-finalize.rules` có `-e 1` để giữ audit bật sau khi nạp luật.
- Không theo dõi quyền đọc `/etc/passwd` vì file này bị đọc liên tục, sẽ gây nhiễu log.
- `auditctl -l` là luật đang nạp trong kernel (runtime); `/etc/audit/rules.d/*.rules` → `audit.rules` là luật được nạp lại khi boot. Cả hai phải khớp. Chạy `sudo auditctl -l` phải thấy `-p rwa` ở shadow; nếu chỉ thấy `-p wa` thì luật cũ chưa được nạp lại (`sudo augenrules --load`).
- Log nằm ở `/var/log/audit/audit.log`; truy vấn bằng `ausearch`.
- Lưu ý: khi dùng `sudo`, xác thực mật khẩu của PAM cũng đọc `/etc/shadow` nên log có nhiều sự kiện nhiễu từ `unix_chkpwd`. Vì vậy truy vấn phải lọc theo lệnh `cat` (xem mục 4B).

### 2.4. Lynis

Lynis đã chạy ở rehearsal; **trong demo chỉ trình bày kết quả đã lưu**, không chạy lại Lynis (mất vài phút).

```bash
sudo grep -E '^(lynis_version|hardening_index|report_datetime_end)=' /var/log/lynis-report.dat
sudo grep -c '^suggestion\[\]=' /var/log/lynis-report.dat
sudo grep '^warning\[\]=' /var/log/lynis-report.dat
```

**Số liệu lịch sử được ghi trong `docs/v2-security-prep.md` và `docs/worklog/phase2/V2.md` của repo:**

| Scan | Hardening index | Warning | Suggestions |
|---|---:|---|---:|
| Baseline | 58 | 1 (`PKGS-7392`) | 54 |
| Sau remediation V2 | 60 | 1 (`PKGS-7392`) | 52 |

Worklog xác nhận finding giao thức TLS yếu `HTTP-6710` không còn sau khi đổi `ssl_protocols` sang `TLSv1.2 TLSv1.3`; đồng thời ghi nhận còn một suggestion SSL tổng quát. **Không suy ra rằng cả ba mục fail2ban, auditd, TLS đều biến mất khỏi Lynis chỉ từ việc tổng suggestion giảm 54 xuống 52.** Fail2ban và auditd được xác minh riêng bằng cấu hình/service và `auditctl`; muốn gắn chúng với finding Lynis phải có hai report gốc.

| Hạng mục nhóm đã xử lý | Điều repo hiện chứng minh được | Cách ghi trong demo |
|---|---|---|
| TLS yếu | Có mã `HTTP-6710`; worklog ghi nhận đã biến mất sau remediation | Có thể nói finding này đã hết theo worklog; khi có `.dat`, xác nhận lại bằng diff |
| Fail2ban | `sshd` jail được cấu hình và kiểm tra active; chưa có mã finding Lynis cụ thể trong ZIP | Trình bày bằng `fail2ban-client status sshd`; không nói một suggestion Lynis đã biến mất nếu chưa thấy report |
| Auditd | Luật `identity-files` và trạng thái audit được ghi nhận trong worklog; chưa có mã finding Lynis cụ thể trong ZIP | Trình bày bằng `auditctl -l`/`ausearch`; không gán mã Lynis khi chưa có report |

Lưu riêng từng lần chạy vì Lynis **ghi đè** `/var/log/lynis-report.dat`: sao chép ngay sau mỗi lần tương ứng thành `/root/lynis-truoc.dat` và `/root/lynis-sau.dat`. Trong ZIP source hiện tại chỉ có bản tóm tắt worklog, **không có hai file `.dat`**, nên chưa thể trích chính xác mã suggestion fail2ban/auditd hoặc xác minh toàn bộ diff.

Trên VM, sau khi có đủ hai report, chạy:

```bash
for f in /root/lynis-truoc.dat /root/lynis-sau.dat; do
  echo "===== $f ====="
  grep -E '^(lynis_version|hardening_index|report_datetime_end)=' "$f"
  grep -c '^suggestion\[\]=' "$f"
  grep '^warning\[\]=' "$f"
  grep '^suggestion\[\]=' "$f" | grep -Ei 'fail2ban|auditd|audit daemon' || true
done

# Mã suggestion chỉ có ở report trước (đã biến mất khỏi report sau)
comm -23 \
  <(grep '^suggestion\[\]=' /root/lynis-truoc.dat | sed 's/^suggestion\[\]=//' | cut -d'|' -f1 | sort -u) \
  <(grep '^suggestion\[\]=' /root/lynis-sau.dat | sed 's/^suggestion\[\]=//' | cut -d'|' -f1 | sort -u)

# Mã suggestion chỉ có ở report sau (vẫn còn hoặc mới xuất hiện)
comm -13 \
  <(grep '^suggestion\[\]=' /root/lynis-truoc.dat | sed 's/^suggestion\[\]=//' | cut -d'|' -f1 | sort -u) \
  <(grep '^suggestion\[\]=' /root/lynis-sau.dat | sed 's/^suggestion\[\]=//' | cut -d'|' -f1 | sort -u)
```

Ghi mã test và trạng thái đúng như hai file report; không tự điền mã nếu report không có dòng tương ứng. Nếu V1 đã siết SSH và bật UFW sau lần scan thứ hai, chạy Lynis thêm lần nữa và lưu thành `/root/lynis-cuoi.dat` để đánh giá trạng thái cuối cùng. Điểm Lynis là chỉ số tổng hợp, không thay thế việc đọc từng finding.

## 3. Điều kiện trước demo

- [ ] Cấu hình SSH đã `sshd -t` thành công; có sẵn một phiên SSH quản trị dự phòng và console VirtualBox.
- [ ] Đã xác nhận IP VM2 (`100.90.249.39`) dùng làm máy kiểm thử; **không** thử brute-force từ IP đang dùng để quản trị VM1.
- [ ] Jail `sshd` đang hoạt động; đã rehearsal ban và unban thành công.
- [ ] Rehearsal từ VM2 qua đúng đường Tailscale đã xác nhận IP VM2 xuất hiện trong `Banned IP list`; đã ghi lại nguyên văn kết quả lệnh SSH sau ban. Không chuẩn bị lời dẫn cố định `timeout`/`Connection refused`.
- [ ] Đã xem action hiệu lực của jail (`sudo fail2ban-client get sshd actions`; nếu phiên bản không hỗ trợ, dùng `sudo fail2ban-client -d`) và, sau lần ban rehearsal, thứ tự chain của fail2ban so với chain của Tailscale (`sudo iptables -S INPUT | head -n 10` hoặc `sudo nft list ruleset | grep -n -i -E 'f2b|ts-input'`), để biết gói từ `tailscale0` có bị chain ban chặn trước khi được chấp nhận hay không.
- [ ] Đã mở sẵn cửa sổ terminal VM2 với lệnh tấn công (mục 4A bước 3) dán sẵn nhưng chưa Enter.
- [ ] auditd đang chạy; `auditctl -l` thấy `-p rwa` ở shadow; đã reboot VM1 ở rehearsal và luật vẫn còn.
- [ ] Đã tạo và truy vấn thành công một sự kiện audit.
- [ ] Có file báo cáo Lynis trước/sau và bằng chứng ba mục khắc phục.

## 4. Trình tự trình bày trực tiếp (khoảng 2 phút)

### Phần A — SSH và fail2ban (khoảng 70 giây)

1. **Cấu hình hiệu lực** (VM1):

   ```bash
   sudo sshd -T | grep -Ei '^(permitrootlogin|passwordauthentication|pubkeyauthentication|allowusers|port) '
   ```

   Lời dẫn: "Root bị tắt, chỉ xác thực bằng khóa, chỉ các tài khoản trong `AllowUsers` được vào."

2. **Root bị từ chối** (cửa sổ VM2, **trước** vòng lặp):

   ```bash
   ssh -o BatchMode=yes -o ConnectTimeout=5 root@100.113.123.14 true
   ```

   Mong đợi: `Permission denied (publickey).` Không dùng tài khoản quản trị thật.

3. **Mô phỏng dò mật khẩu** (cửa sổ VM2): đủ số lần để vượt `maxretry = 5`, dùng tên người dùng giả:

   ```bash
   for i in 1 2 3 4 5 6 7; do
     ssh -o BatchMode=yes -o PubkeyAuthentication=no -o StrictHostKeyChecking=accept-new \
         -o ConnectTimeout=5 "kiemthu$i@100.113.123.14" true 2>&1 | tail -n 1
   done
   ```

4. **Kết quả ban** (VM1):

   ```bash
   sudo fail2ban-client status sshd
   sudo tail -n 8 /var/log/fail2ban.log
   ```

   Mong đợi: `Currently banned: 1`, `Banned IP list: 100.90.249.39`, và log có dòng `Ban 100.90.249.39`.

5. (Tùy chọn, 10 giây) kiểm tra kết quả kết nối sau khi ban từ VM2 và **ghi lại đúng thông báo client thực tế**:

   ```bash
   ssh -o ConnectTimeout=5 root@100.113.123.14 true
   echo "ssh_rc=$?"
   ```

   Không mặc định kết quả là `timeout`: source không khai báo action cụ thể, nên ghi nguyên văn output và `ssh_rc` của rehearsal. Đối chiếu cùng `Banned IP list` và log fail2ban trên VM1. Nếu VM2 vẫn kết nối được dù IP hiện trong danh sách ban, chưa được tuyên bố Fail2ban đã chặn traffic trên đường Tailscale; phải kiểm tra action/ruleset hiệu lực trước.

### Phần B — auditd và Lynis (khoảng 50 giây)

1. **Luật đang nạp**:

   ```bash
   sudo auditctl -l
   ```

   Chỉ ra `/etc/shadow ... perm=rwa key=identity-files` và `/etc/passwd ... perm=wa`.

2. **Tạo sự kiện đọc shadow**:

   ```bash
   sudo cat /etc/shadow >/dev/null
   ```

3. **Truy vấn, lọc đúng lệnh `cat`** để tránh nhiễu từ `sudo`:

   ```bash
   sudo ausearch -k identity-files -i -c cat -ts recent | tail -n 12
   ```

   Mong đợi: có `type=PATH ... name=/etc/shadow` và `type=SYSCALL ... comm=cat exe=/usr/bin/cat ... auid=<tên người dùng> ... key=identity-files`. Nói rõ `auid` là UID đăng nhập ban đầu, vẫn giữ nguyên dù đã `sudo` lên root.

4. **Lynis**: mở hai report đã lưu; đọc hardening index, số warning/suggestion và mã finding đúng như report. Với ba mục TLS/fail2ban/auditd, nói rõ từng finding còn hay đã hết theo đối chiếu thực tế; không dùng riêng mức giảm tổng suggestion để kết luận.

## 5. Bằng chứng cần lưu

| Tên ảnh | Nội dung phải nhìn thấy |
|---|---|
| `ssh-hardening.png` | Kết quả `sshd -T` đúng thiết lập và `ssh root@... ` bị `Permission denied (publickey)` |
| `fail2ban-ban.png` | `status sshd` có `Currently banned: 1`, IP VM2 trong `Banned IP list` và dòng `Ban` trong `fail2ban.log` |
| `auditd-shadow.png` | `auditctl -l` (thấy `rwa` ở shadow) và sự kiện `ausearch` (thấy `/etc/shadow`, `comm=cat`, `auid`) |
| `lynis-truoc-sau.png` | Hardening index, warning và số suggestion đọc từ report thực tế trước/sau |
| `lynis-muc-khac-phuc.png` | Ba mục TLS/fail2ban/auditd, mỗi mục ghi mã test thật và trạng thái trước/sau theo report; không khẳng định finding biến mất nếu report còn |

## 6. Khôi phục sau demo

- [ ] **Unban IP VM2** ngay sau khi chụp bằng chứng:

  ```bash
  sudo fail2ban-client set sshd unbanip 100.90.249.39
  sudo fail2ban-client status sshd
  ```

  (Nếu không unban, VM2 không SSH vào VM1 được cho tới khi hết 1 giờ.)
- [ ] Không tắt fail2ban, auditd hoặc gỡ audit rule; không xóa audit log (giữ làm bằng chứng).
- [ ] Không đổi SSH config khi demo. Nếu đổi lúc rehearsal: `sudo sshd -t` trước khi reload và giữ một phiên SSH dự phòng đang mở.

## 7. Câu hỏi người trình bày phải trả lời được

| # | Câu hỏi | Gợi ý trả lời |
|---|---|---|
| 1 | Vì sao cấm root SSH trực tiếp? | Root là tài khoản có tên cố định và quyền tối cao nên là mục tiêu dò mật khẩu hàng đầu; dùng user thường + `sudo` còn để lại dấu vết (`auid`). |
| 2 | SSH public-key hoạt động khái quát thế nào? | Client giữ khóa riêng, server giữ khóa công khai trong `authorized_keys`. Server gửi thử thách, client ký bằng khóa riêng, server kiểm bằng khóa công khai; khóa riêng không bao giờ gửi qua mạng. |
| 3 | fail2ban phát hiện và ban dựa trên gì? | Đọc log `sshd`, dùng regex của filter để đếm lần thất bại theo IP; vượt `maxretry` trong `findtime` thì thêm luật chặn (iptables/nftables) trong `bantime`. |
| 4 | Vì sao không dùng IP máy quản trị để thử ban? | Có thể tự khóa mình khỏi VM1 (VM chỉ vào được qua Tailscale), nên chỉ dùng VM2 và luôn có console dự phòng. |
| 5 | auditd khác log thông thường ở mục đích? | auditd ghi lại **ai/tiến trình nào** truy cập tệp nào, ở cấp kernel, theo luật định sẵn, phục vụ kiểm toán/điều tra; log thông thường là thông điệp của từng dịch vụ. |
| 6 | `auid` cho biết gì? | UID đăng nhập ban đầu của phiên, không đổi khi `sudo`/`su`, nên truy ra người thật đã đọc `/etc/shadow`. |
| 7 | Hardening index phản ánh gì? Vì sao không thay thế phân tích từng finding? | Điểm tổng hợp từ số test đạt/không đạt; hai finding có mức rủi ro rất khác nhau nên phải đọc từng warning/suggestion. |
| 8 | Ba mục Lynis đã khắc phục và cách xác minh? | Theo bảng mục 2.4: so sánh `suggestion[]` trước/sau và chạy lại kiểm tra thực tế (ví dụ `nginx -T \| grep ssl_protocols`). |

## 8. Tiêu chí hoàn thành

- [ ] SSH hardening chứng minh bằng `sshd -T`; root bị từ chối.
- [ ] fail2ban ban được IP kiểm thử trực tiếp và đã unban sau demo.
- [ ] auditd ghi nhận sự kiện truy cập `/etc/shadow`, đọc được `auid` và lệnh.
- [ ] Có điểm Lynis cụ thể và ≥ 3 mục khắc phục có bằng chứng.
- [ ] Một người trình bày liền mạch SSH → fail2ban → auditd → Lynis, không lặp nội dung.

## 9. Sự cố thường gặp

| Hiện tượng | Nguyên nhân thường gặp | Xử lý |
|---|---|---|
| `Currently failed` không tăng, không bị ban | Filter `normal` không đếm kiểu thất bại của tài khoản giả khi tắt mật khẩu | Rehearsal: thử `mode = aggressive` (mục 2.2) hoặc tăng số lần thử |
| Bị ban mà không thấy trong `status` | Jail đọc nguồn log khác | Xem dòng `File list`/`Journal matches`; chạy `sudo fail2ban-client reload` |
| VM2 không SSH vào VM1 được sau demo | Chưa unban | `sudo fail2ban-client set sshd unbanip 100.90.249.39` (từ phiên khác hoặc console) |
| `ausearch` không ra gì | Luật chưa nạp hoặc `-ts recent` quá hẹp | `sudo auditctl -l`; dùng `-ts today`; kiểm tra `auditctl -s` có `enabled 1` |
| `ausearch` ra rất nhiều dòng `unix_chkpwd` | Xác thực `sudo` cũng đọc shadow | Lọc thêm `-c cat` như mục 4B |
| Luật audit mất sau reboot | Chỉ nạp runtime, chưa nằm trong `rules.d` | Đặt file `.rules` vào `/etc/audit/rules.d/` rồi `sudo augenrules --load` |
| Điểm Lynis trước/sau không so sánh được | Báo cáo bị ghi đè | Luôn `cp` báo cáo sau mỗi lần chạy |

**Đối chiếu đề:** PDF đồ án, mục 2.2, mục 3.3, mục 8 (bước 3), mục 7 và bảng kiểm trang 10.
