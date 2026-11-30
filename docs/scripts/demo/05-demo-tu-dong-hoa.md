# DEMO 5 — VẬN HÀNH VÀ TỰ ĐỘNG HÓA

| Mục | Nội dung |
|---|---|
| **Người trình bày** | **V4** (cấu hình PostgreSQL, backup), trình bày một mình Phần A → E |
| **Phần được trình bày thuộc về** | Menu, deploy, health-check, logrotate, msmtp, shellcheck (V5) |
| **Thời lượng mục tiêu** | 2–3 phút (đề gợi ý 1–2 phút cho bước này, nên bám sát ngân sách thời gian ở mục 4) |
| **Thư mục công cụ** | `/opt/ops-toolkit` |
| **Repo trên VM1 để deploy** | `/opt/linux-secure-stack` |

## 1. Mục tiêu

Chứng minh bộ công cụ Bash: **menu** điều phối và xử lý nhập sai; **deploy** có test → reload → xác nhận và **tự động rollback** khi cấu hình lỗi; **health-check** phát hiện dịch vụ dừng và **gửi email cảnh báo thật**; **logrotate** xoay, nén, giữ N thế hệ; toàn bộ script qua **ShellCheck** sạch.

## 2. Đọc hiểu trước khi bắt tay vào làm

### 2.1. Cấu trúc bộ công cụ và menu

```bash
ls -1 /opt/ops-toolkit
/opt/ops-toolkit/menu.sh --help
sudo sed -n '1,80p' /opt/ops-toolkit/menu.sh
```

Cần hiểu:
- Menu có 5 công cụ cốt lõi: **1 Deploy, 2 Backup, 3 Restore, 4 Health Check, 5 Rotate Logs**; các lựa chọn 6–9 là tiện ích (trạng thái dịch vụ/cổng, Tailscale, cập nhật gói, xem log).
- Các công cụ chính ở lựa chọn **1–5** được gọi qua `run_tool` bằng `bash <tool>.sh` ở **tiến trình riêng**; lỗi/mã thoát của tool được menu nhận và báo lại. Các lựa chọn 6–9 là handler tiện ích tích hợp trong `menu.sh`, không phải mỗi lựa chọn đều gọi một script riêng.
- Thao tác nhạy cảm cần root; thiếu quyền thì trả mã `3`. `-r KEY` chạy một mục rồi thoát; `-n` truyền `--dry-run` cho tool. Ví dụ `menu.sh -n -r 1` gọi deploy ở chế độ mô phỏng.
- Cách xử lý nhập sai: lựa chọn không hợp lệ chỉ in thông báo rồi hiện lại menu.

### 2.2. Quy ước chung của script (`lib.sh`)

```bash
sudo sed -n '1,60p' /opt/ops-toolkit/lib.sh
grep -n '^set -' /opt/ops-toolkit/*.sh
for f in menu backup restore deploy healthcheck logrotate; do
  grep -n 'source .*lib.sh' "/opt/ops-toolkit/${f}.sh" || true
done
grep -n 'trap ' /opt/ops-toolkit/deploy.sh | head
```

Cần hiểu:
- Các script thực thi bật `set -Eeuo pipefail` trước khi `source lib.sh`. `lib.sh` là thư viện dùng chung nên **không tự bật strict mode** cho shell gọi nó. Vì vậy `grep -n '^set -' *.sh` không có dòng cho `lib.sh` là đúng, không phải thiếu cấu hình.
- `-e`: xử lý lỗi lệnh; `-u`: bắt biến chưa gán; `pipefail`: không che lỗi ở giữa pipeline; `-E`: cho `trap ERR` kế thừa trong hàm.
- `trap` trên `ERR`, `EXIT`, `INT`, `TERM`: ghi nhận lỗi/tín hiệu, dọn file tạm; deploy đăng ký exit hook riêng để tự rollback khi cần.
- Mã thoát: `0` OK, `1` lỗi chung, `2` sai tham số, `3` thiếu điều kiện, `130`/`143` bị ngắt.
- Log từng tool: `/var/log/ops-toolkit/<tên-script>.log`; ngưỡng đọc từ `/etc/ops-toolkit/ops.conf`.

### 2.3. Deploy và cơ chế rollback

```bash
/opt/ops-toolkit/deploy.sh --help
sudo nginx -t
ls -l /etc/nginx/sites-enabled/
git -C /opt/linux-secure-stack status --short
```

Cần hiểu luồng thực tế của `deploy.sh` trong source:
1. Tạo **snapshot** (app, webroot, `sites-available`, `sites-enabled`, systemd unit) vào `/var/backups/ops-toolkit/deploy_snapshots/`.
2. Cài file mới từ `--src`. Riêng Nginx, script copy `.conf` vào `sites-available` rồi tạo symlink trong **thư mục live `sites-enabled`**.
3. Sau khi cài vào các thư mục đích, mới chạy **pre-flight**: `nginx -t` và kiểm cú pháp Python bằng AST.
4. Chỉ khi pre-flight qua mới chạy `daemon-reload`, restart `labapp`, rồi reload `nginx`.
5. **Xác nhận**: chờ `labapp` active và gọi `/health` tối đa 15 giây.
6. Nếu lỗi sau khi snapshot đã tạo → exit hook gọi rollback từ snapshot, khôi phục app/webroot/Nginx/systemd, kiểm tra service và gửi email cảnh báo.

**Điểm cần nói chính xác khi giảng viên hỏi về staged config:** source hiện tại **không test một bản Nginx staged trong thư mục tạm**. `step_install()` đã đưa file vào `sites-available` và tạo symlink ở `sites-enabled` trước khi `step_test()` gọi `nginx -t`. Tuy nhiên, `systemctl reload nginx` của bước deploy chỉ nằm sau khi test thành công; nếu `nginx -t` thất bại, exit hook khôi phục `sites-available`/`sites-enabled` từ snapshot **rồi mới reload Nginx với cấu hình cũ đã phục hồi**. Vì vậy câu đúng là: *cấu hình lỗi có thể đã được đặt tạm trong cây cấu hình live, nhưng Nginx không được reload với cấu hình lỗi; rollback phục hồi cấu hình cũ rồi reload lại*. Không nói “file lỗi chưa từng vào `sites-enabled`” hoặc “đã test staged trước”. Lý do thiết kế chọn cách này không được ghi trong source, nên không tự khẳng định đó là chủ ý kỹ thuật.

Điểm then chốt cho demo: `deploy.sh` đọc `configs/nginx/*.conf` **trong thư mục `--src`**, nên file lỗi phải đặt ở `<src>/configs/nginx/` (ở đây `/opt/linux-secure-stack/configs/nginx/`).

### 2.4. Health-check và cảnh báo

```bash
/opt/ops-toolkit/healthcheck.sh --help
sudo grep -Ev '^[[:space:]]*(#|$)' /etc/ops-toolkit/ops.conf \
  | sed -E 's/(PASS|PASSWORD|TOKEN|SECRET|KEY)([^=]*)=.*/\1\2=[REDACTED]/I'
command -v msmtp && sudo test -r /etc/msmtprc && echo "msmtp cấu hình có sẵn"
```

Cần hiểu:
- Kiểm: CPU (ngưỡng 90%), RAM (85%), disk (80%), dịch vụ `nginx`, `labapp`, `postgresql`, cổng 80, 443, 8000, 5432 (kèm bind 127.0.0.1 cho 8000/5432), và `GET /health`.
- Mã thoát: `0` khỏe, `1` có lỗi. Khi lỗi sẽ gửi email qua `msmtp` tới `ALERT_EMAIL`.
- **Cooldown chống spam:** nếu cùng một nhóm lỗi đã gửi cảnh báo trong `ALERT_COOLDOWN` (mặc định 3600 giây) thì lần sau chỉ ghi log `Alert suppressed by cooldown`, **không gửi mail**. Trạng thái nằm ở `/var/log/ops-toolkit/.healthcheck.state` và chỉ được xóa khi một lần chạy cho kết quả hoàn toàn khỏe.
  - Hệ quả: nếu vừa rehearsal xong trong vòng 1 giờ mà không có lần chạy "khỏe" nào xen giữa, demo sẽ **không gửi email**. Phải xóa file state trước demo (mục 3).
- **Health-check còn chạy tự động mỗi 5 phút** (`lab-healthcheck.timer`: `OnBootSec=1min`, `OnUnitActiveSec=5min`). Mỗi lần chạy khỏe sẽ tự xóa file state cooldown; mỗi lần phát hiện lỗi mới sẽ gửi mail và ghi state. Nếu timer chạy đúng lúc `labapp` đang bị dừng trong demo, timer sẽ gửi mail trước và lần chạy tay sau đó có thể báo `suppressed by cooldown` (hoặc `lock held`, mã 3, nếu hai lần chạy trùng nhau).
- Không hiển thị địa chỉ email cá nhân hay mật khẩu msmtp lên màn hình.

### 2.5. Logrotate

```bash
/opt/ops-toolkit/logrotate.sh --help
ls -l /var/log/ops-toolkit/
```

Cần hiểu:
- Không truyền tham số thì **xoay mọi `*.log` đang hoạt động** trong `/var/log/ops-toolkit/` (kể cả các log bằng chứng như `healthcheck.log`). Vì vậy **luôn truyền tên file demo** (`FILE...`), không chạy trần.
- `-k N` giữ N thế hệ; `-n` chỉ mô phỏng; `-s BYTES` chỉ xoay file ≥ BYTES (mặc định 1 byte, file rỗng bị bỏ qua); xoay xong nén gzip và giữ quyền sở hữu; thế hệ cũ hơn N bị xóa theo thời gian sửa đổi.

### 2.6. ShellCheck

```bash
shellcheck --version | sed -n '2p'
cd /opt/ops-toolkit && shellcheck -x -P . *.sh; echo "exit=$?"
```

Cần hiểu: đọc từng cảnh báo, không chỉ nhìn `exit=0`. ShellCheck bắt lỗi cú pháp và các bẫy thường gặp (thiếu dấu ngoặc kép, `cd` không kiểm tra...), nhưng **không** chứng minh logic đúng. Ghi lại phiên bản ShellCheck vào báo cáo; bản mới có thể báo thêm mục `info` (ví dụ SC2153) mà bản cũ không báo. Nếu còn cảnh báo cố ý giữ, ghi lý do trong báo cáo hoặc dùng `# shellcheck disable=SCxxxx` kèm chú thích.

## 3. Điều kiện trước demo

- [ ] Menu và mọi tool có `--help`.
- [ ] `shellcheck -x -P . *.sh` cho `exit=0` trên VM1.
- [ ] Đã tạo snapshot VM1.
- [ ] `/opt/linux-secure-stack` sạch (`git status --short` rỗng) và `nginx -t` đang thành công.
- [ ] msmtp đã gửi thử thành công: người trình bày mở sẵn hộp thư nhận email, đăng nhập sẵn.
- [ ] **Xóa trạng thái cooldown của health-check:** `sudo rm -f /var/log/ops-toolkit/.healthcheck.state`.
- [ ] **Canh timer health-check (chạy mỗi 5 phút):** `systemctl list-timers lab-healthcheck.timer` xem `NEXT`. Bắt đầu Phần C ngay **sau** một lượt chạy của timer (còn ≥ 4 phút trống). Nếu không canh được, tạm dừng timer trước Phần C (`sudo systemctl stop lab-healthcheck.timer`) và **bật lại ngay sau khi xong** (`sudo systemctl start lab-healthcheck.timer`).
- [ ] **Kiểm tra cấu hình và kết quả thực tế của cả ba unit**, không kết luận trước có lỗi đường dẫn:

  ```bash
  ls -l /opt/ops-toolkit/*.sh
  for unit in lab-backup.service lab-healthcheck.service lab-logrotate.service; do
    echo "===== $unit ====="
    sudo systemctl show "$unit" -p ExecStart -p Result -p ExecMainStatus
  done
  ```

  Trong source repo hiện tại, các unit được khai báo như sau: `lab-backup.service` → `/opt/ops-toolkit/backup.sh`; `lab-healthcheck.service` → `/opt/ops-toolkit/healthcheck.sh`; `lab-logrotate.service` → `/opt/ops-toolkit/logrotate.sh`. Đối chiếu với `systemctl show` trên VM và file thật/quyền thực thi; không dùng đường dẫn cũ `/opt/ops-toolkit/scripts/...`. Ghi nhận đúng `Result`/`ExecMainStatus`; nếu bất thường thì xem `journalctl -u <unit>` trước khi sửa.
- [ ] Đã rehearsal toàn bộ trình tự này ít nhất một lần, **không** làm lần đầu trong buổi chính thức.
- [ ] Đã tạo sẵn `demo.log` cùng 3 bản `.gz` (xem Phần D, bước chuẩn bị).

## 4. Trình tự trình bày trực tiếp

**Ngân sách thời gian (tổng ≈ 3 phút):** Menu 30s, Deploy 60s, Health-check 50s, Logrotate 20s, ShellCheck 20s. Nếu thiếu thời gian, rút gọn Logrotate (chỉ chạy bản thật một lần) và ShellCheck (chỉ hiện kết quả).

### Phần A — Menu CLI (khoảng 30–40 giây)

```bash
sudo /opt/ops-toolkit/menu.sh
```

- Hiện menu và các công cụ. **Nhập một lựa chọn sai** (ví dụ `99` hoặc `abc`): menu báo lỗi và hiện lại.
- Chọn **4 (Health Check)** khi hệ thống đang khỏe để thấy menu điều phối tới `healthcheck.sh`, rồi thoát bằng phím **`q`**.
- Chứng minh menu điều phối ở chế độ không tương tác (chạy live 2 lệnh). Source xác nhận `-r 1` là Deploy, `-r 2` là Backup:

  ```bash
  sudo /opt/ops-toolkit/menu.sh -n -r 1; echo "menu_deploy_dryrun_rc=$?"
  sudo /opt/ops-toolkit/menu.sh -n -r 2; echo "menu_backup_dryrun_rc=$?"
  ```

  `-n` làm menu truyền `--dry-run` xuống tool; với Deploy, chế độ không tương tác còn tự thêm `--force` để bỏ prompt. Backup dry-run vẫn kiểm tra điều kiện cấu hình, PostgreSQL, `REMOTE_HOST` và file SSH key; các lệnh thay đổi/rsync được bọc qua `run_mut` nên không thực thi khi dry-run. Chỉ dùng lệnh Backup này sau khi `ops.conf` và SSH key hợp lệ; nếu thiếu điều kiện, ghi nhận `rc` thực tế và không nói tool đã hoàn tất backup thật. Sau đó vẫn chạy lệnh trực tiếp ở phần Deploy/Health-check để lấy output chi tiết.
- **Chỉ chạy live nếu còn thời gian** (đã có ảnh rehearsal): `sudo /opt/ops-toolkit/menu.sh -r 6; echo "menu_status_rc=$?"` (tiện ích đọc trạng thái dịch vụ/cổng) và `sudo /opt/ops-toolkit/menu.sh -n -r abc; echo "rc=$?"` (theo rehearsal mong đợi `rc=2`; thông báo ở lại màn hình để làm ảnh bằng chứng).

### Phần B — Deploy lỗi và rollback (60 giây)

1. **Xác nhận trạng thái tốt:**

   ```bash
   sudo nginx -t
   curl -skI https://app.lab.local/health | head -n 1
   ```

2. **Tạo file cấu hình lỗi trong thư mục nguồn** (đúng chỗ `deploy.sh` đọc):

   ```bash
   echo 'invalid_syntax_here;' | sudo tee /opt/linux-secure-stack/configs/nginx/broken_test.conf
   ```

3. **Chạy deploy:**

   ```bash
   sudo /opt/ops-toolkit/deploy.sh --src /opt/linux-secure-stack --force -v; echo "rc=$?"
   ```

   Mong đợi: `step_install` copy file lỗi và symlink vào `sites-enabled`, sau đó `nginx -t` phát hiện `unknown directive "invalid_syntax_here"`; tiếp theo exit hook chạy `Starting automatic rollback`, khôi phục snapshot, rồi `rc=1`. Nginx **chưa bị reload** với cấu hình lỗi. Không nói file lỗi chưa từng xuất hiện trong `sites-enabled` — nó được rollback sau khi test thất bại.

4. **Kiểm tra lại:**

   ```bash
   ls /etc/nginx/sites-enabled/
   sudo nginx -t
   curl -skI https://app.lab.local/health | head -n 1
   ```

   Mong đợi: không còn `broken_test.conf` trong `sites-enabled`, `nginx -t` thành công, `/health` vẫn 200.

5. **Dọn file nguồn ngay:**

   ```bash
   sudo rm -f /opt/linux-secure-stack/configs/nginx/broken_test.conf
   git -C /opt/linux-secure-stack status --short
   ```

Ghi chú: lần deploy thất bại này **nếu msmtp đã hoạt động** cũng gửi email `[ALERT][lab-web01] Deploy FAILED and rollback executed`, dùng được làm bằng chứng cảnh báo thứ hai. Trong `report/deploy_test.txt` (ngày 23/11) cả hai lần gửi đều ghi `No working mail channel`, nên phải kiểm tra lại mail trước demo. Dòng lỗi `nginx -t` trong log có thể hiện literal `\n` giữa thông báo (chỉ là lỗi hiển thị, không ảnh hưởng rollback).

### Phần C — Health-check và email cảnh báo (50 giây)

1. Xác nhận đã canh timer (mục 3), ghi nhận app đang chạy, rồi **dừng có kiểm soát**:

   ```bash
   systemctl is-active labapp
   sudo systemctl stop labapp
   ```

2. **Chạy health-check:**

   ```bash
   sudo /opt/ops-toolkit/healthcheck.sh -v; echo "rc=$?"
   sudo tail -n 8 /var/log/ops-toolkit/healthcheck.log
   ```

   Mong đợi: các dòng báo lỗi (màu đỏ) cho dịch vụ `labapp`, cổng 8000 và `/health`; `rc=1`; log có `Alert sent via msmtp to ...`.

3. **Mở hộp thư** và chỉ ra email `[ALERT][lab-web01] Health check failed (...)`.

4. **Khởi động lại app ngay sau khi lấy bằng chứng, rồi chứng minh hồi phục:**

   ```bash
   sudo systemctl start labapp
   sleep 3
   systemctl is-active labapp
   sudo /opt/ops-toolkit/healthcheck.sh; echo "rc=$?"
   ```

   Mong đợi: `active` và `rc=0` (lần chạy khỏe này cũng xóa trạng thái cooldown).

Nếu health-check trả mã khác 0 hoặc không thấy mail, **vẫn phải** khởi động lại `labapp`; không để VM ở trạng thái app dừng.

### Phần D — Log rotation (20 giây)

**Chuẩn bị trước demo (rehearsal):** tạo sẵn `demo.log` cùng đúng 3 thế hệ đã nén, để lần xoay live làm lộ rõ việc xóa thế hệ cũ nhất:

```bash
for i in 1 2 3; do
  sudo bash -c 'seq 1 3000 >> /var/log/ops-toolkit/demo.log'
  sudo /opt/ops-toolkit/logrotate.sh -q -k 3 /var/log/ops-toolkit/demo.log
  sleep 1
done
sudo bash -c 'seq 1 3000 > /var/log/ops-toolkit/demo.log'
ls -lah /var/log/ops-toolkit/demo.log*
```

**Live:**

```bash
ls -lah /var/log/ops-toolkit/demo.log*                                          # trước: demo.log + 3 bản .gz
sudo /opt/ops-toolkit/logrotate.sh -n -v -k 3 /var/log/ops-toolkit/demo.log     # mô phỏng
sudo /opt/ops-toolkit/logrotate.sh -v -k 3 /var/log/ops-toolkit/demo.log        # xoay thật
ls -lah /var/log/ops-toolkit/demo.log*                                          # sau
```

Mong đợi: `demo.log` mới (nhỏ), vẫn đúng **3** bản xoay đã nén `.gz`, và bản cũ nhất của lần chuẩn bị đã biến mất (so sánh tên/thời gian hai lần `ls`). Chỉ dùng log demo, **không** xoay hoặc xóa log hệ thống hay log bằng chứng.

### Phần E — ShellCheck (20 giây)

```bash
cd /opt/ops-toolkit
shellcheck --version | sed -n '2p'
shellcheck -x -P . *.sh; echo "exit=$?"
```

Mong đợi: không có dòng cảnh báo nào, `exit=0`.

## 5. Bằng chứng cần lưu

| Tên ảnh | Nội dung phải nhìn thấy |
|---|---|
| `menu.png` | Menu, một lựa chọn hợp lệ và thông báo xử lý lựa chọn sai (nên dùng `menu.sh -n -r abc` để thông báo không bị xóa) |
| `deploy-rollback.png` | Lỗi `nginx -t`, các dòng rollback, `rc=1`, `sites-enabled` sạch và `/health` vẫn 200 |
| `healthcheck-alert.png` | Dừng `labapp`, health-check báo lỗi (màu đỏ), log `Alert sent via msmtp`, `rc=1` |
| `mail-nhan-duoc.png` | Hộp thư nhận email `[ALERT][lab-web01] ...` (che địa chỉ cá nhân nếu cần) |
| `logrotate-truoc-sau.png` | `ls -lah` trước/sau: file mới, đúng 3 bản `.gz`, thế hệ cũ bị xóa |
| `shellcheck-sach.png` | Lệnh, phiên bản ShellCheck và `exit=0` |

## 6. Khôi phục sau demo

- [ ] Xóa `/opt/linux-secure-stack/configs/nginx/broken_test.conf` (nếu còn); `git status --short` sạch.
- [ ] `sudo nginx -t` thành công; `nginx` `active`; `https://app.lab.local/health` trả 200.
- [ ] `labapp` `active`.
- [ ] Dọn log demo: `sudo rm -f /var/log/ops-toolkit/demo.log*`. Không xóa log bằng chứng khác.
- [ ] Không tắt timer/service tự động: `systemctl is-active lab-healthcheck.timer lab-logrotate.timer lab-backup.timer` đều `active`. Nếu đã dừng `lab-healthcheck.timer` để demo thì bật lại ngay.
- [ ] Nếu sau demo health-check còn báo lỗi, chạy `sudo /opt/ops-toolkit/healthcheck.sh` để xác nhận hồi phục.

## 7. Câu hỏi người trình bày phải trả lời được

| # | Câu hỏi | Gợi ý trả lời |
|---|---|---|
| 1 | Menu gọi các script con thế nào? | `-r KEY` tìm handler theo khóa rồi gọi `run_tool`; tool chạy bằng `bash <tool>.sh` ở tiến trình con. `-n` truyền `--dry-run`; các key 1–5 là năm công cụ chính, 6–9 là tiện ích. |
| 2 | Deploy kiểm tra gì trước khi reload? Có test staged config không? | Không. Source hiện copy file vào `sites-available` và tạo symlink `sites-enabled` trước, rồi mới `nginx -t` và Python AST. Chỉ khi test qua mới reload cấu hình mới; nếu lỗi thì exit hook phục hồi snapshot rồi reload Nginx bằng cấu hình cũ. Đây là behavior hiện tại, không tự gọi là staged preflight. |
| 3 | Vì sao cần rollback? Phục hồi gì? | Để cấu hình lỗi không làm sập site; rollback khôi phục app, webroot, `sites-available`/`sites-enabled` và systemd unit từ snapshot, rồi kiểm lại service và gửi cảnh báo. |
| 4 | Health-check kiểm tra ngưỡng và dịch vụ nào? | CPU 90%, RAM 85%, disk 80% (đọc từ `ops.conf`); dịch vụ `nginx`, `labapp`, `postgresql`; cổng 80/443/8000/5432 (kèm bind 127.0.0.1) và `/health`. |
| 5 | Khi msmtp gửi mail thất bại thì sao? | `send_alert` thử `msmtp`, rồi `mail`; thất bại cả hai thì ghi log `No working mail channel` và trả mã lỗi, không làm hỏng luồng chính. Đây chính là lý do phải test mail trước demo. |
| 6 | Logrotate giữ bao nhiêu thế hệ, xóa theo nguyên tắc nào? | `-k N` (mặc định 7); sắp xếp theo thời gian sửa đổi, giữ N bản mới nhất, xóa phần còn lại sau khi kiểm đường dẫn nằm trong thư mục log. |
| 7 | Vì sao `lib.sh` không có dòng `set -Eeuo pipefail`? | `lib.sh` là thư viện được source; từng script thực thi bật strict mode trước khi source. Lệnh `grep '^set -'` chỉ tìm dòng lệnh thực sự bắt đầu bằng `set -`, nên không in `lib.sh`. |
| 8 | ShellCheck kiểm tra gì, không đảm bảo gì? | Phân tích tĩnh cú pháp và các lỗi phổ biến; không đảm bảo logic đúng, không thay cho việc chạy thử. |

## 8. Tiêu chí hoàn thành

- [ ] Menu hoạt động và xử lý nhập sai.
- [ ] Deploy phát hiện cấu hình lỗi, rollback tự động, site vẫn phản hồi.
- [ ] Health-check phát hiện service dừng.
- [ ] Email cảnh báo **thực sự đến** hộp thư.
- [ ] `labapp` đã được khởi động lại sau demo.
- [ ] Logrotate xoay, nén và giữ đúng số thế hệ trên log demo.
- [ ] ShellCheck sạch hoặc cảnh báo còn lại có giải thích.

## 9. Sự cố thường gặp

| Hiện tượng | Nguyên nhân thường gặp | Xử lý |
|---|---|---|
| Log ghi `Alert suppressed by cooldown`, không có mail | Cảnh báo cùng loại đã gửi trong 1 giờ | `sudo rm -f /var/log/ops-toolkit/.healthcheck.state` rồi chạy lại (làm trước demo) |
| `No working mail channel (msmtp/mail)` | Chưa cấu hình `/etc/msmtprc` hoặc `ALERT_EMAIL` vẫn là giá trị mẫu `example.com` | Cấu hình msmtp, gửi thử bằng `printf 'Subject: test\n\nOK\n' \| msmtp <địa chỉ>` trước demo |
| Timer health-check chạy trước và đã gửi mail | Timer chen vào lúc app dừng | Mail vẫn là bằng chứng hợp lệ; lần chạy tay có thể hiện `suppressed by cooldown` |
| Deploy "thành công" dù có file lỗi | File lỗi đặt sai thư mục (không nằm trong `<src>/configs/nginx/`) | Đặt đúng `/opt/linux-secure-stack/configs/nginx/` và dùng `--src` |
| `deploy.sh` báo thiếu điều kiện (rc=3) | Thiếu quyền root, hoặc đĩa trống dưới 500 MB, hoặc có lock | Chạy bằng `sudo`; kiểm tra `df -h`; không chạy hai deploy cùng lúc |
| `logrotate.sh` xoay cả log bằng chứng | Chạy không truyền file | Luôn truyền `/var/log/ops-toolkit/demo.log` |
| Lần chạy tay báo `lock held` (mã 3) | Timer đang chạy `healthcheck.sh` đúng lúc đó | Đợi vài giây rồi chạy lại |
| ShellCheck `exit=1` do mục `info` | Khác phiên bản ShellCheck | Xem nội dung cảnh báo, sửa hoặc `# shellcheck disable=...` kèm lý do |

**Đối chiếu đề:** PDF đồ án, mục 2.4, mục 5.1–5.2, mục 8 (bước 5), mục 9 (câu hỏi vấn đáp) và bảng kiểm trang 10–11.
