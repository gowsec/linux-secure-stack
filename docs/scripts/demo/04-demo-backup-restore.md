# DEMO 4 — SAO LƯU VÀ KHÔI PHỤC

| Mục | Nội dung |
|---|---|
| **Người trình bày** | **V2** (cấu hình Nginx, reverse proxy), trình bày một mình Phần A và Phần B |
| **Phần được trình bày thuộc về** | Backup, restore, retention, rsync, PostgreSQL (V4); bộ công cụ Bash (V5); mount VM2 (V1) |
| **Thời lượng mục tiêu** | 3:00 (các bước đánh dấu "chuẩn bị trước" không chạy live) |
| **VM nguồn** | `lab-web01` (VM1) |
| **VM nhận backup** | `lab-backup01` (VM2), `backupuser@100.90.249.39`, thư mục `/srv/backup/lab-web01/` |

> **Đây là phần có trọng số lớn nhất về rủi ro:** theo đề, nếu bản sao lưu **không khôi phục được khi demo** thì **không có điểm Sao lưu**, dù script trông tốt đến đâu. Phải rehearsal trọn vẹn ít nhất 2 lần.

## 1. Mục tiêu

Chứng minh bộ công cụ tạo được bản backup **có timestamp, nén**, chứa **dump DB + nội dung web**, áp dụng **retention**, chuyển sang VM2 bằng **rsync qua SSH**, và **khôi phục** được dữ liệu thật sau khi bị hủy. Chứng minh toàn vẹn bằng số liệu trước/sau.

**Nguyên tắc:** backup tạo ra file không đồng nghĩa restore thành công. Phải so sánh dữ liệu trước khi phá hủy và sau khi khôi phục.

## 2. Đọc hiểu trước khi bắt tay vào làm

### 2.1. Đọc các script

```bash
sudo sed -n '1,120p' /opt/ops-toolkit/backup.sh
sudo sed -n '1,120p' /opt/ops-toolkit/restore.sh
/opt/ops-toolkit/backup.sh --help
/opt/ops-toolkit/restore.sh --help
```

Cần xác định và ghi chú:

| Hạng mục | Giá trị theo thiết kế của nhóm |
|---|---|
| Thành phần backup | Bố cục bên trong archive: `labdb.dump` (`pg_dump -Fc`), `web/status/` (từ `/var/www/status`), `web/labapp/` (mã nguồn `/opt/labapp`, loại `venv`, `__pycache__`, `dev.db`) và `backup_info.txt` gồm `TIMESTAMP`, `HOSTNAME`, `DB_NAME`, `DB_DUMP_SHA256`, `NOTES_ROWS` (số bản ghi `notes` lúc sao lưu) |
| Checksum độc lập | `/var/backups/labapp/.checksums/<archive>.sha256` (đồng bộ sang VM2 cùng thư mục `.checksums/`). **Restore từ chối chạy nếu thiếu file này** |
| Tên file | `labapp_YYYYmmdd_HHMMSS.tar.gz` (nén gzip, quyền `600`) |
| Nơi lưu | VM1: `/var/backups/labapp/`; VM2: `/srv/backup/lab-web01/` |
| Kiểm tra trước backup | `pg_isready` và dung lượng đĩa (`DISK_THRESHOLD=80%`, `MIN_FREE_MB=500`); không đủ thì ghi log, gửi cảnh báo, thoát mã **3** |
| Retention | Xóa archive cũ hơn **7 ngày** (`find -mtime +7`, chỉ khớp `labapp_*.tar.gz`, có chốt chặn đường dẫn) trên **cả VM1 và VM2** |
| rsync | `rsync -a` qua SSH bằng khóa `/root/.ssh/backup_ed25519`, user `backupuser` |
| Restore | Mặc định lấy bản mới nhất; `-b FILE` để chọn; `-l` liệt kê; `-R/--from-remote` kéo archive và `.checksums` từ VM2; hỏi xác nhận bằng chuỗi `RESTORE` (bỏ qua với `-f`); kiểm SHA256 của gói (so với file `.checksums`) và của `labdb.dump` (so với `backup_info.txt`), dừng `labapp`, nạp DB, **cấp lại quyền tối thiểu cho role `labapp`**, khôi phục web, chạy lại service và kiểm `/health` |

**Không** đưa nội dung khóa riêng, mật khẩu hoặc secret vào ảnh chụp, Markdown hay báo cáo.

### 2.2. Đọc cấu hình và lịch backup

```bash
sudo grep -Ev '^[[:space:]]*(#|$)' /etc/ops-toolkit/ops.conf | grep -Ev 'PASS|TOKEN|SECRET'
sudo systemctl cat lab-backup.timer
sudo systemctl cat lab-backup.service
systemctl list-timers --all 'lab-backup*'
```

Cần hiểu: `OnCalendar=*-*-* 02:00:00`, `Persistent=true`, `RandomizedDelaySec=60`, service `Type=oneshot` chạy `/opt/ops-toolkit/backup.sh` bằng root.

### 2.3. Kiểm tra backup local và remote

Trên VM1 (dùng `sudo`, vì thư mục backup thuộc root):

```bash
sudo find /var/backups/labapp -maxdepth 1 -type f -printf '%TY-%Tm-%Td %TH:%TM %s %p\n' | sort
sudo ssh -i /root/.ssh/backup_ed25519 backupuser@100.90.249.39 'ls -lh /srv/backup/lab-web01/'
sudo bash -c 'tar -tzf "$(ls -t /var/backups/labapp/labapp_*.tar.gz | head -n 1)"'
```

- Lệnh `ssh` ở giữa cho phép liệt kê thư mục VM2 **ngay từ VM1**, không cần đổi cửa sổ.
- Lệnh `tar` bọc trong `sudo bash -c`, vì glob `labapp_*.tar.gz` phải được mở rộng bằng quyền root (thư mục không cho user thường đọc).

### 2.4. Hiểu dữ liệu cần khôi phục

- Database `labdb`, bảng `notes`, role app `labapp` (chỉ `SELECT, INSERT`).
- **Số bản ghi** và **checksum dữ liệu** dùng để chứng minh toàn vẹn (lệnh ở mục 4B bước 1). Lưu ý `GET /notes` chỉ trả tối đa 100 bản ghi nên **không** dùng làm số đếm chính, hãy đếm trực tiếp trong DB.
- File web cần khôi phục: `/var/www/status/index.html` (phục vụ `status.lab.local`).
- `/health` **không** phát hiện bảng bị mất (nó chỉ chạy `SELECT 1`); dấu hiệu lỗi là `GET /notes` trả HTTP 500.

## 3. Điều kiện an toàn trước demo

> **CẢNH BÁO:** thao tác phá hủy dữ liệu (`DROP TABLE`, ghi đè file) chỉ chạy trên VM lab và database lab. Không chạy trên hệ thống có dữ liệu thật của người khác.

- [ ] VM1 và VM2 hoạt động; SSH/rsync VM1→VM2 không cần mật khẩu (`sudo ssh -i /root/.ssh/backup_ed25519 -o BatchMode=yes backupuser@100.90.249.39 true`).
- [ ] Đã tạo ít nhất một backup mới ở rehearsal; `tar -tzf` đọc được; archive có `labdb.dump`, `web/status/`, `web/labapp/` và `backup_info.txt`; có file `.checksums/<archive>.sha256` tương ứng trên VM1 (và trên VM2).
- [ ] Archive có mặt trên VM2.
- [ ] Đã **restore thử thành công** ít nhất 2 lần ở rehearsal, trong đó có lần `--from-remote`.
- [ ] Đã chụp snapshot VM1 và VM2 trước demo.
- [ ] `ops.conf` có `ALERT_EMAIL` thật (bước mô phỏng đĩa đầy sẽ gửi email thật).
- [ ] Đã quyết định phương án dừng demo/rollback snapshot nếu restore thất bại.
- [ ] Đã kiểm tra role `labapp` chỉ có `SELECT, INSERT` (xem mục 4B bước 7), vì restore áp lại quyền từ `configs/db/grants.sql`.

**Không tiếp tục bước phá hủy nếu thiếu bất kỳ mục nào ở trên.**

## 4. Trình tự trình bày trực tiếp (khoảng 3 phút)

Chạy trong phiên SSH vào VM1. Thực hiện `cd /tmp` trước để các lệnh `sudo -u postgres` không báo lỗi thư mục hiện hành.

**Phân loại bước (để vừa 3 phút):**

| Bước | Chạy live? |
|---|---|
| A1, A2, A3 (file giả, backup, kiểm tra VM1/VM2/tar) | Có |
| A4 (`DISK_THRESHOLD=1`, rc=3) | Có, ngắn (khoảng 15 giây) |
| A5 (`MIN_FREE_MB`), A6 (cleanup `.partial`) | **Chuẩn bị trước**, chỉ cho xem ảnh/log đã lưu |
| B1–B7 (trước/sau, phá hủy, restore, quyền) | Có, **không được cắt** |
| B8 (`--from-remote`) | Chỉ khi còn thời gian; nếu không, cho xem ảnh `restore-lan-2.png` |

### Phần A — Tạo backup (khoảng 70 giây)

1. **Tạo file giả cũ hơn 7 ngày** để chứng minh retention (đúng thư mục và đúng mẫu tên mà script dọn):

   ```bash
   sudo touch -d '10 days ago' /var/backups/labapp/labapp_20200101_000000.tar.gz
   sudo ls -l /var/backups/labapp/
   ```

   (Tùy chọn, chứng minh retention trên VM2:
   `sudo ssh -i /root/.ssh/backup_ed25519 backupuser@100.90.249.39 "touch -d '10 days ago' /srv/backup/lab-web01/labapp_20200101_000001.tar.gz"`.)

2. **Chạy backup:**

   ```bash
   sudo /opt/ops-toolkit/backup.sh -v; echo "rc=$?"
   ```

   Mong đợi: `rc=0`; log có các bước pg_isready, kiểm tra đĩa, dump, đóng gói, kiểm chứng `tar -tzf`, retention, rsync.

3. **Kiểm tra kết quả** (local + VM2 + nội dung archive):

   ```bash
   sudo ls -lh /var/backups/labapp/
   sudo ssh -i /root/.ssh/backup_ed25519 backupuser@100.90.249.39 'ls -lh /srv/backup/lab-web01/'
   sudo bash -c 'tar -tzf "$(ls -t /var/backups/labapp/labapp_*.tar.gz | head -n 1)"'
   ```

   Chỉ ra: file `labapp_<timestamp>.tar.gz` mới trên cả hai VM; file giả 2020 đã biến mất; archive chứa `labdb.dump`, `web/status`, `web/labapp`, `backup_info.txt`.

   Xem nhanh `backup_info.txt` để lấy `NOTES_ROWS` (đối chiếu với số bản ghi đếm trong DB) và kiểm tra file checksum độc lập:

   ```bash
   sudo bash -c 'tar -xzOf "$(ls -t /var/backups/labapp/labapp_*.tar.gz | head -n 1)" ./backup_info.txt'
   sudo ls -l /var/backups/labapp/.checksums/
   ```

4. **Mô phỏng nhánh ngưỡng phần trăm** (đã rehearsal; không làm đầy đĩa thật):

   ```bash
   sudo env DISK_THRESHOLD=1 /opt/ops-toolkit/backup.sh -v; echo "rc=$?"
   ```

   Ghi lại log, mã thoát và email thực tế; theo thiết kế, nhánh không đủ dung lượng phải từ chối tạo backup và trả mã `3`.

5. **[Chuẩn bị trước, không chạy live] Mô phỏng riêng nhánh `MIN_FREE_MB`** bằng ngưỡng rất lớn; không làm đầy ổ đĩa thật:

   ```bash
   sudo env MIN_FREE_MB=999999999 DISK_THRESHOLD=100 \
     /opt/ops-toolkit/backup.sh --local-only --no-alert -v
   echo "rc=$?"
   ```

   Source xác nhận biến môi trường được ưu tiên hơn `ops.conf`; `DISK_THRESHOLD=100` làm nhánh phần trăm không kích hoạt, để phép thử tập trung vào `MIN_FREE_MB`. Mong đợi theo code: báo dung lượng trống nhỏ hơn mức yêu cầu và `rc=3`. `--local-only` bỏ qua rsync; `--no-alert` tránh gửi email trong lần test ngưỡng này. Nhánh kiểm tra dung lượng nằm trong `validate()`, trước khi tạo thư mục staging và archive, nên lần test này **không** kiểm tra cleanup `.partial`.

6. **[Chuẩn bị trước, không chạy live] Kiểm tra cơ chế dọn `.partial` khi có lỗi sau lúc tạo file tạm:**

   Source hiện tại đã đăng ký cả thư mục staging và `${archive_path}.partial` vào `_TEMP_PATHS` trong `backup.sh`. `lib_on_exit()` gọi `_cleanup_temp()`, và `_cleanup_temp()` dùng `rm -rf` cho các đường dẫn đã đăng ký. Do đó luồng thoát bình thường do lỗi (ERR/EXIT) hoặc tín hiệu INT/TERM sẽ dọn file `.partial`; không thể bảo đảm cleanup nếu bị `SIGKILL` hoặc mất điện đột ngột.

   Có thể kiểm tra lại các điểm trong source đã deploy:

   ```bash
   grep -n '_TEMP_PATHS+=("${partial_path}")' /opt/ops-toolkit/backup.sh
   grep -n -A8 '^_cleanup_temp()' /opt/ops-toolkit/lib.sh
   grep -n -A14 '^lib_on_exit()' /opt/ops-toolkit/lib.sh
   sudo find /var/backups/labapp -maxdepth 1 -type f -name '*.partial' -ls
   ```

   Ở rehearsal, cần quan sát một lần lỗi có kiểm soát **sau khi** file `.partial` đã được tạo, rồi chạy `find` lại và xác nhận file của lần chạy đó không còn. Không dùng lỗi `MIN_FREE_MB` ở bước 5 để tuyên bố đã kiểm thử cleanup, vì nó dừng trước giai đoạn tạo `.partial`. Không tự gây lỗi trên bản backup duy nhất hoặc dữ liệu ngoài lab.

> **Quan trọng:** sau bước 2 (backup thành công) **không POST thêm dữ liệu** vào app. Nếu thêm, lúc khôi phục số bản ghi sẽ ít hơn trước khi phá hủy và gây hiểu nhầm.

### Phần B — Khôi phục dữ liệu (khoảng 90 giây)

1. **Ghi nhận trạng thái trước khi phá hủy:**

   ```bash
   cd /tmp
   sudo -u postgres psql -d labdb -tAc "SELECT count(*) FROM notes;"
   sudo -u postgres psql -d labdb -tAc "SELECT md5(string_agg(content, '|' ORDER BY id)) FROM notes;"
   sha256sum /var/www/status/index.html
   curl -sk https://status.lab.local/ | head -n 5
   ```

   Ghi lại 3 giá trị: số bản ghi (phải bằng `NOTES_ROWS` trong `backup_info.txt`), `md5` dữ liệu, `sha256` trang web.

2. **Xác nhận lại** đang ở VM lab (`hostname`) và database lab (`labdb`).

3. **Tạo lỗi có kiểm soát:**

   ```bash
   sudo -u postgres psql -d labdb -c 'DROP TABLE notes;'
   echo 'HONG' | sudo tee /var/www/status/index.html >/dev/null
   ```

   Không thêm `CASCADE`.

4. **Chứng minh lỗi xuất hiện:**

   ```bash
   curl -sk -o /dev/null -w 'GET /notes -> HTTP %{http_code}\n' https://app.lab.local/notes
   curl -sk https://status.lab.local/
   ```

   Mong đợi: HTTP 500 và trang chỉ còn chữ `HONG`.

5. **Chạy restore**, kiểm tra script hiển thị đúng archive và đích rồi mới gõ `RESTORE`:

   ```bash
   sudo /opt/ops-toolkit/restore.sh -v
   ```

6. **Kiểm tra sau khôi phục:** chạy lại 4 lệnh của bước 1 và so sánh:

   ```bash
   cd /tmp
   sudo -u postgres psql -d labdb -tAc "SELECT count(*) FROM notes;"
   sudo -u postgres psql -d labdb -tAc "SELECT md5(string_agg(content, '|' ORDER BY id)) FROM notes;"
   sha256sum /var/www/status/index.html
   curl -sk https://app.lab.local/health
   curl -sk https://status.lab.local/ | head -n 5
   ```

   Mong đợi: số bản ghi, `md5` và `sha256` **trùng** với bước 1; `/health` 200; trang status trở lại như cũ.

7. **Quyền tối thiểu vẫn được giữ sau restore:**

   ```bash
   sudo -u postgres psql -d labdb -c '\dp notes'
   ```

   Mong đợi: `labapp=ar/postgres` (`a` = INSERT, `r` = SELECT, **không** có `w`/`d`). Nếu thấy `arwd`, `grants.sql` đang cấp thừa quyền (UPDATE/DELETE) và phải sửa về `SELECT, INSERT` trước demo.

8. **(Tùy chọn, nếu còn thời gian và đã rehearsal)** khôi phục từ VM2:

   ```bash
   sudo /opt/ops-toolkit/restore.sh --from-remote -v
   ```

   Dùng đúng cú pháp theo `--help` của phiên bản đang cài.

## 5. Bằng chứng cần lưu

| Tên ảnh | Nội dung phải nhìn thấy |
|---|---|
| `backup-ket-qua.png` | Log backup, `rc=0`, archive có timestamp trên VM1, file giả đã bị dọn, archive có trên VM2 |
| `backup-noi-dung-tar.png` | `tar -tzf` thấy `labdb.dump`, `web/status`, `web/labapp`, `backup_info.txt`; kèm nội dung `backup_info.txt` (`NOTES_ROWS`, `DB_DUMP_SHA256`) |
| `backup-timer.png` | `systemctl cat lab-backup.timer` và `list-timers` |
| `disk-full.png` | Mô phỏng ngưỡng thấp: log ERROR/ALERT và `rc=3` |
| `restore-truoc-sau.png` | Ba khối: (1) trước: số bản ghi, md5, sha256; (2) lỗi: HTTP 500, trang `HONG`; (3) sau restore: giá trị trùng khớp |
| `restore-lan-2.png` | Lần restore `--from-remote` (nếu thực hiện), thấy kéo file từ `100.90.249.39` |

Ngoài ảnh, ghi lại thời gian, tên archive đã dùng và kết quả đối chiếu vào bảng "Nhật ký kiểm thử khôi phục" (2 lần) trong báo cáo.

## 6. Khôi phục sau demo

- [ ] Bảng `notes` và dữ liệu đã phục hồi; `/notes` đọc được; `https://app.lab.local/health` trả 200.
- [ ] `status.lab.local` hoạt động bình thường.
- [ ] `labapp` đang `active` (restore dừng rồi khởi động lại service).
- [ ] Archive backup vẫn còn trên VM2.
- [ ] Xóa file giả `labapp_20200101_*.tar.gz` nếu còn sót.
- [ ] Không xóa bản backup hợp lệ để dọn chỗ.
- [ ] Nếu restore thất bại: **dừng, không thử lệnh ghi đè lặp lại**. Rollback snapshot VM1 đã chụp trước demo.

## 7. Câu hỏi người trình bày phải trả lời được

| # | Câu hỏi | Gợi ý trả lời |
|---|---|---|
| 1 | Backup gồm dữ liệu nào, vì sao chọn? | DB `labdb` (dữ liệu nghiệp vụ), web `/var/www/status` và mã nguồn app (dựng lại dịch vụ), `backup_info.txt` (checksum để kiểm toàn vẹn). Bí mật `.env` không đưa vào archive. |
| 2 | Vì sao cần timestamp và nén? | Timestamp để phân biệt, sắp xếp và áp dụng retention theo thời gian; nén giảm dung lượng và thời gian truyền. |
| 3 | Retention ở đâu, tránh xóa nhầm bản mới thế nào? | Trong `backup.sh`, trên VM1 và VM2; chỉ khớp `labapp_*.tar.gz` cũ hơn 7 ngày, thư mục cố định, có chốt chặn đường dẫn trước khi xóa nên không đụng bản mới hay file khác. |
| 4 | Vì sao gửi sang VM2? | Một bản sao nằm cùng máy sẽ mất cùng máy; VM2 độc lập, mount riêng, chỉ `backupuser` được ghi. Nguyên tắc nhiều bản sao ở nhiều nơi. |
| 5 | Đĩa đầy lúc 02:00 thì sao? | Script kiểm tra dung lượng trước khi dump; không đủ thì ghi log ERROR, gửi cảnh báo email và thoát mã 3 mà không tạo archive hỏng. Archive được ghi ra file `.partial` rồi mới đổi tên, và file tạm được dọn qua trap khi có lỗi hoặc tín hiệu INT/TERM (không bảo đảm khi bị `SIGKILL` hay mất điện). |
| 6 | Restore theo trình tự nào? | Chọn archive → giải nén vào thư mục tạm → kiểm SHA256 của gói (so với `.checksums`) và của `labdb.dump` → dừng `labapp` → nạp DB (`pg_restore`) → cấp lại quyền tối thiểu → khôi phục web/app → khởi động `labapp` → kiểm `/health` và `COUNT(*)`. |
| 7 | Chứng minh toàn vẹn bằng cách nào? | Hai lớp SHA256: gói so với file `.checksums` độc lập, `labdb.dump` so với `backup_info.txt`; sau restore, số bản ghi so với `NOTES_ROWS`, cùng `md5` dữ liệu và `sha256` trang web trước/sau trùng nhau. |
| 8 | VM1 hỏng hoàn toàn thì lấy backup từ VM2 thế nào? | Dựng lại VM1, cài bộ công cụ, rồi `restore.sh --from-remote` kéo archive từ VM2 bằng khóa SSH; hoặc `scp/rsync` thủ công rồi `restore.sh -b FILE`. |

## 8. Tiêu chí hoàn thành

- [ ] Archive có timestamp và nén.
- [ ] Nội dung archive đúng thiết kế.
- [ ] Có bản backup trên VM2.
- [ ] Retention kiểm chứng bằng một bản cũ bị xóa.
- [ ] Restore phục hồi được dữ liệu thật trong lab.
- [ ] Có bằng chứng trước/sau: số bản ghi, md5, sha256 trùng khớp.
- [ ] Role `labapp` vẫn chỉ có `SELECT, INSERT` sau restore.
- [ ] Hệ thống hoạt động lại bình thường sau demo.

## 9. Sự cố thường gặp

| Hiện tượng | Nguyên nhân thường gặp | Xử lý |
|---|---|---|
| `tar: ... No such file` khi dùng glob | Glob được mở rộng bằng user thường | Dùng `sudo bash -c '...'` như mục 2.3 |
| Số bản ghi sau restore ít hơn trước | Có POST sau lúc backup | Chạy lại backup rồi mới phá hủy; không POST xen giữa |
| `Permission denied` khi `psql` đọc file | Thư mục tạm quyền 700 của root | Script đã xử lý bằng chuyển hướng stdin; không tự chạy `psql -f` thủ công |
| rsync thất bại (VM1 → VM2) | VM2 tắt/mất kết nối, SSH phía VM2 không sẵn sàng, khóa hoặc quyền `backupuser` sai, đường dẫn đích không ghi được | Từ VM1 kiểm tra kết nối SSH tới `backupuser@100.90.249.39`, khóa đang dùng, quyền thư mục đích và log rsync. Không quy nguyên nhân cho IP VM1 bị fail2ban ban khi fail2ban chỉ chạy trên VM1 và kết nối rsync đi từ VM1 sang VM2 |
| `\dp notes` thấy `arwd` | `grants.sql` cấp thừa quyền | Sửa `configs/db/grants.sql` về `SELECT, INSERT`, áp lại, test restore lần nữa |
| Restore báo `Thiếu file checksum độc lập ...` | Thiếu `.checksums/<archive>.sha256` (ví dụ đã xóa thư mục `.checksums` hoặc archive không do `backup.sh` tạo) | Dùng archive do bộ công cụ tạo; với `--from-remote`, script tự kéo `.checksums` từ VM2, kiểm tra thư mục này trên VM2 |
| Restore báo `Gói sao lưu không khớp SHA256` | Archive bị sửa/hỏng hoặc chọn nhầm file | Dừng, dùng bản backup khác; không bỏ qua kiểm tra |
| Restore hỏi xác nhận nhưng archive không đúng | Chọn nhầm bản | Gõ sai chuỗi để hủy, chạy lại với `-b FILE` hoặc `-l` để liệt kê |

**Đối chiếu đề:** PDF đồ án, mục 2.3, mục 5.1–5.2, mục 8 (bước 4), mục 9 (câu hỏi vấn đáp), mục 10.1 (lỗi bị trừ điểm) và bảng kiểm trang 10–11.
