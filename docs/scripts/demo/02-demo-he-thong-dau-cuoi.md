# DEMO 2 — HỆ THỐNG HOẠT ĐỘNG ĐẦU-CUỐI

| Mục | Nội dung |
|---|---|
| **Người trình bày** | **Người 1** (hạ tầng/SSH), trình bày một mình Phần A → B → C |
| **Phần được trình bày thuộc về** | Nginx (Người 2); Flask, systemd (Người 3); PostgreSQL (Người 4) |
| **Thời lượng mục tiêu** | 2–3 phút |
| **VM chính** | `lab-web01` |

> Demo 2 là phần **không phải của người trình bày**: Nginx (Người 2), Flask/systemd (Người 3), PostgreSQL (Người 4). Người 1 trình bày liền mạch theo luồng request: Phần A (Nginx/HTTPS/vhost) → Phần B (API/PostgreSQL) → Phần C (systemd tự restart).

## 1. Mục tiêu

Chứng minh một request đi từ client qua Nginx, tới ứng dụng, ứng dụng ghi/đọc PostgreSQL rồi trả kết quả. Đồng thời chứng minh: có ≥ 2 virtual host, HTTP chuyển hướng sang HTTPS, DB chỉ nghe localhost, và systemd tự khởi động lại ứng dụng khi bị kill.

**Luồng cần giải thích:**

`Client/curl → Nginx (80/443, virtual host, reverse proxy) → Flask/gunicorn (127.0.0.1:8000) → PostgreSQL (127.0.0.1:5432) → response`

## 2. Đọc hiểu trước khi bắt tay vào làm

### 2.0. Chuẩn bị hai cửa sổ

- **Cửa sổ Client** (laptop của người trình bày): chạy `curl` giống một client thật.
- **Cửa sổ VM1**: phiên SSH vào `lab-web01`, chạy `systemctl`, `ss`, `psql`.

Laptop cần dòng sau trong file hosts (theo `contract.md` mục 4):

```
100.113.123.14   app.lab.local status.lab.local lab-web01
```

Nếu không sửa được hosts, dùng `--resolve` hoặc `Host` header (xem Phần A bước 3).
Trên Windows PowerShell dùng `curl.exe` (không phải `curl`, vì `curl` là alias của `Invoke-WebRequest`) hoặc chạy trong Git Bash/WSL; JSON trong PowerShell phải được escape nên dễ nhất là dùng Git Bash.

### 2.1. Đọc cấu hình Nginx (VM1)

```bash
sudo nginx -t
sudo nginx -T 2>&1 | grep -nE 'server_name|listen|proxy_pass|proxy_set_header|ssl_certificate|return 301'
ls -l /etc/nginx/sites-enabled/
```

Cần hiểu:
- Có 2 `server_name`: `app.lab.local` (proxy tới app) và `status.lab.local` (trang HTML tĩnh ở `/var/www/status`).
- Mỗi vhost có 2 server block: cổng 80 chỉ `return 301 https://$host$request_uri;`, cổng 443 mới phục vụ nội dung.
- `proxy_pass http://127.0.0.1:8000;` và các header chuyển tiếp: `Host`, `X-Real-IP`, `X-Forwarded-For`, `X-Forwarded-Proto`.
- Dùng `nginx -T` để biết file **đang được nạp thật** (qua `sites-enabled`), không chỉ đọc file trong repository.

### 2.2. Đọc trạng thái ứng dụng và systemd (VM1)

```bash
systemctl cat labapp
systemctl show labapp -p MainPID -p ActiveState -p SubState -p UnitFileState
ls -l /etc/labapp/labapp.env
```

Cần hiểu:
- Trong unit: `User=labapp`, `EnvironmentFile=/etc/labapp/labapp.env`, `ExecStart=.../gunicorn --workers 2 --bind 127.0.0.1:8000 app:app`, `Restart=on-failure`, `RestartSec=3`.
- File env chứa mật khẩu DB nên phải hạn chế quyền (`-rw-------` hoặc `-rw-r-----` nhóm `labapp`). systemd đọc file này bằng root trước khi hạ quyền xuống user `labapp`.
- **Không** `cat` file env, không đưa nội dung vào ảnh.

### 2.3. Đọc API và dữ liệu

Theo `contract.md` mục 5 và mã nguồn `app.py`:

| Endpoint | Việc | Ghi chú |
|---|---|---|
| `GET /health` | Kiểm tra sống: chạy `SELECT 1` | Trả `{"db":"postgres","status":"ok"}`; `"db":"sqlite"` nghĩa là app đang chạy nhầm chế độ tạm |
| `GET /notes` | **Đọc** (100 bản ghi mới nhất) | Trả mảng JSON |
| `POST /notes` | **Ghi** | Body `{"content": "..."}`: chuỗi không rỗng, ≤ 1000 ký tự; thành công trả **201** kèm `id` |

Role DB của app là `labapp`, database `labdb`, bảng `notes(id, content, created_at)`.

### 2.4. Đọc cổng đang lắng nghe (VM1)

```bash
sudo ss -tlnp | grep -E ':(80|443|5432|8000)\s'
```

Cần giải thích: `0.0.0.0:80`/`0.0.0.0:443` (Nginx) mở ra ngoài; `127.0.0.1:8000` (gunicorn) và `127.0.0.1:5432` (PostgreSQL) chỉ nghe loopback. Nếu thấy `0.0.0.0:5432` hoặc `*:5432` thì DB đang lộ ra ngoài và phải sửa ngay.

## 3. Điều kiện trước demo

- [ ] `nginx -t` thành công; `nginx`, `labapp`, `postgresql@14-main` đang `active`.
- [ ] `app.lab.local` và `status.lab.local` phân giải đúng trên laptop (`getent hosts app.lab.local` hoặc `ping`), hoặc đã thử phương án `--resolve`.
- [ ] HTTP trả 301; HTTPS `/health` trả 200 với `"db":"postgres"`.
- [ ] POST tạo được bản ghi và GET đọc lại được.
- [ ] `status.lab.local` trả 200.
- [ ] Đã rehearsal Phần C ít nhất một lần.

## 4. Trình tự trình bày trực tiếp (2–3 phút)

### Phần A — Nginx, HTTPS và hai virtual host (khoảng 60–70 giây)

1. **Redirect HTTP → HTTPS** (cửa sổ Client):

   ```bash
   curl -sI http://app.lab.local | head -n 4
   ```

   Mong đợi: `HTTP/1.1 301 Moved Permanently` và `Location: https://app.lab.local/`.

2. **HTTPS + health** (`-k` vì chứng chỉ tự ký):

   ```bash
   curl -skI https://app.lab.local/health | head -n 1
   curl -sk https://app.lab.local/health
   ```

   Mong đợi: `HTTP/1.1 200 OK` và `{"db":"postgres","status":"ok"}`.

3. **Virtual host thứ hai** (và cách khác cho đúng gợi ý của đề):

   ```bash
   curl -skI https://status.lab.local/ | head -n 1
   # Nếu máy chưa có hosts, dùng Host header hoặc --resolve:
   curl -skI --resolve status.lab.local:443:100.113.123.14 https://status.lab.local/ | head -n 1
   # Đúng gợi ý của đề (mục 3.3): chọn vhost bằng Host header, gọi thẳng IP VM1:
   curl -skI -H 'Host: status.lab.local' https://100.113.123.14/ | head -n 1
   ```

   Mong đợi: 200. Nói rõ: cùng một IP và cùng cổng 443 nhưng nội dung khác nhau tùy `Host`.

4. **Header chuyển tiếp** (cửa sổ VM1): `sudo nginx -T 2>&1 | grep proxy_set_header`. Chỉ ra 4 header.

5. Nhắc ngắn: trình duyệt cảnh báo chứng chỉ tự ký là bình thường trong lab; lý do không dùng Let's Encrypt đã có trong báo cáo (mục TLS).

### Phần B — API, ứng dụng và PostgreSQL (khoảng 60–70 giây)

1. **POST** một bản ghi có đánh dấu riêng (cửa sổ Client):

   ```bash
   NOTE="demo-$(date +%H%M%S)"
   curl -sk -X POST https://app.lab.local/notes \
     -H 'Content-Type: application/json' \
     -d "{\"content\": \"$NOTE\"}" -w '\nHTTP %{http_code}\n'
   ```

   Mong đợi: `{"content":"demo-...","id":N}` và `HTTP 201`.

2. **GET** và chỉ ra bản ghi vừa tạo:

   ```bash
   curl -sk https://app.lab.local/notes | python3 -m json.tool | head -n 12
   ```

3. **Chứng minh dữ liệu thật nằm trong PostgreSQL** (cửa sổ VM1):

   ```bash
   cd /tmp && sudo -u postgres psql -d labdb -c "SELECT id, content, created_at FROM notes ORDER BY id DESC LIMIT 3;"
   sudo grep 'POST /notes' /var/log/nginx/access.log | tail -n 3
   ```

   Dòng access log cho thấy request `POST /notes` đã đi qua Nginx.

4. **`ss`**: chạy lệnh ở mục 2.4 và chỉ ra DB/app chỉ ở `127.0.0.1`.

5. Tóm tắt đường đi: Nginx → app → PostgreSQL → response.

### Phần C — systemd tự khởi động lại ứng dụng (khoảng 40–50 giây)

```bash
systemctl status labapp --no-pager | head -n 6
OLD_PID=$(systemctl show -p MainPID --value labapp)
echo "OLD_PID=$OLD_PID"

if [[ "$OLD_PID" =~ ^[1-9][0-9]*$ ]]; then
    if sudo kill -9 "$OLD_PID"; then
        sleep 6
        NEW_PID=$(systemctl show -p MainPID --value labapp)
        echo "NEW_PID=$NEW_PID"
        if [[ "$NEW_PID" =~ ^[1-9][0-9]*$ && "$NEW_PID" != "$OLD_PID" ]]; then
            echo "PID đổi: systemd đã khởi động lại app"
        else
            echo "CHƯA xác nhận restart: kiểm tra journalctl"
        fi
        systemctl is-active labapp || true
        sudo journalctl -u labapp -n 15 --no-pager || true
    else
        echo "SKIP restart verification: không gửi được SIGKILL tới PID $OLD_PID."
    fi
else
    echo "SKIP restart test: MainPID không hợp lệ ($OLD_PID); không kill tiến trình."
fi
```

Khi `systemctl status` hiện ra, **chỉ vào hai dòng**: `Loaded: ... enabled` (tự khởi động khi boot) và `Active: active (running)` (đang chạy); đề mục 4.2 yêu cầu thấy cả hai. Chỉ kill khi `OLD_PID` là số PID dương và lệnh `kill` thành công. Các lệnh đọc trạng thái được bảo vệ bằng `|| true` để không làm gián đoạn phiên terminal nếu output có mã thoát khác 0. Khi rehearsal thành công, ghi nhận `NEW_PID` khác `OLD_PID`, service trở lại `active` và journal có sự kiện restart. Nếu PID không hợp lệ hoặc kill thất bại, khối lệnh chỉ báo `SKIP`, không dùng `exit 1` trong phiên SSH.

Lưu ý: `RestartSec=3` nên đợi ≥ 5–6 giây. Sau khi kill, kiểm tra lại bằng `curl -sk https://app.lab.local/health` thấy 200.

## 5. Bằng chứng cần lưu

| Tên ảnh | Nội dung phải nhìn thấy |
|---|---|
| `https-redirect.png` | HTTP 301 + `Location` và HTTPS 200 (2 lệnh trong 1 ảnh) |
| `curl-2-vhost.png` | Cả `app.lab.local` và `status.lab.local` phản hồi (kèm biến thể `Host` header nếu dùng) |
| `ung-dung-dau-cuoi.png` | POST (HTTP 201) rồi GET thấy bản ghi, kèm truy vấn `psql` |
| `systemctl-status-labapp.png` | `active (running)`, `enabled`, và `systemctl cat labapp` thấy `Restart=on-failure` |
| `envfile-perm.png` | `ls -l /etc/labapp/labapp.env` (quyền hạn chế), **không** hiện nội dung |
| `ss-db-localhost.png` | 5432 và 8000 ở `127.0.0.1`; 80 và 443 ở `0.0.0.0` |
| `systemd-restart.png` | `OLD_PID` ≠ `NEW_PID` và journal có sự kiện restart |
| `trinh-duyet-tls.png` | (Tùy chọn) cảnh báo chứng chỉ tự ký và thông tin chứng chỉ |

## 6. Khôi phục sau demo

- [ ] `systemctl is-active labapp nginx postgresql@14-main` đều `active`.
- [ ] `curl -sk https://app.lab.local/health` trả 200.
- [ ] Không thay đổi certificate, cấu hình Nginx hay file env trong lúc demo.
- [ ] Bản ghi `demo-...` cứ **để nguyên** (role `labapp` chỉ có `SELECT, INSERT` nên app không xóa được; Demo 4 sẽ sao lưu cả bản ghi này). Nếu cần dọn sau toàn bộ buổi bảo vệ: `cd /tmp && sudo -u postgres psql -d labdb -c "DELETE FROM notes WHERE content LIKE 'demo-%';"`; chỉ xóa đúng bản ghi nhận diện được. Nên chỉ xóa đúng bản ghi được tạo trong lần demo bằng một giá trị nhận diện duy nhất, tránh xóa cả những dữ liệu khác có cùng prefix.
- [ ] Nếu service không tự phục hồi sau khi kill: dừng phần phá hoại, chạy `sudo systemctl start labapp`, xem `journalctl -u labapp`, và xử lý trước khi sang Demo 3.

## 7. Câu hỏi người trình bày phải trả lời được

| # | Câu hỏi | Gợi ý trả lời |
|---|---|---|
| 1 | `proxy_pass` có vai trò gì? Vì sao không cho client vào thẳng cổng app? | Nginx nhận request ở 80/443 rồi chuyển tới `127.0.0.1:8000`. App chỉ nghe localhost nên không bị truy cập trực tiếp; Nginx lo TLS, virtual host, header, và gunicorn không được thiết kế để đối mặt Internet. |
| 2 | Nginx chọn virtual host dựa vào đâu? | Khớp `Host` header (và SNI ở bước TLS) với `server_name`. Không khớp thì dùng server mặc định của cổng đó (block khai báo đầu tiên). |
| 3 | Vì sao HTTP được redirect sang HTTPS? | Tránh truyền dữ liệu không mã hóa; trả 301 để client dùng HTTPS từ lần sau. |
| 4 | Vì sao chứng chỉ tự ký làm trình duyệt cảnh báo? | Chứng chỉ không do CA mà trình duyệt tin cậy ký, nên không xác minh được chuỗi tin cậy. Dữ liệu vẫn được mã hóa; có thể dùng `curl -k` hoặc import chứng chỉ của nhóm vào trust store. |
| 5 | Vì sao DB chỉ bind localhost? `ss` chứng minh thế nào? | `listen_addresses = '127.0.0.1'`, `pg_hba.conf` chỉ cho 127.0.0.1/::1, UFW không mở 5432. `ss` thấy `127.0.0.1:5432` chứ không phải `0.0.0.0:5432`. |
| 6 | `Restart=on-failure` hoạt động khi nào? Vì sao PID đổi? | Khi tiến trình thoát mã ≠ 0, bị tín hiệu (như SIGKILL), hoặc timeout. Không restart khi `systemctl stop` hoặc thoát mã 0. PID đổi vì là tiến trình mới, sau `RestartSec=3`. |
| 7 | Bí mật DB đi vào app bằng cách nào? | `EnvironmentFile=/etc/labapp/labapp.env` được systemd nạp thành biến môi trường; `app.py` đọc bằng `os.environ`, không hard-code, file có quyền hạn chế và không đưa lên Git. |

## 8. Tiêu chí hoàn thành

- [ ] Hai virtual host phản hồi.
- [ ] HTTP chuyển hướng sang HTTPS.
- [ ] `/health` trả kết quả hợp lệ với `"db":"postgres"`.
- [ ] POST/GET chứng minh app giao tiếp DB.
- [ ] DB không lắng nghe trên địa chỉ ngoài (`ss`).
- [ ] systemd tự restart ứng dụng và có log trong `journalctl`.
- [ ] Một người trình bày liền mạch A → B → C, giải thích nhất quán luồng request.

## 9. Sự cố thường gặp

| Hiện tượng | Nguyên nhân thường gặp | Xử lý |
|---|---|---|
| `Could not resolve host` | Laptop chưa có dòng hosts | Dùng `--resolve` hoặc `-H 'Host: ...'` kèm IP VM1 |
| `/health` trả 503 | App không kết nối được DB (sai mật khẩu role, DB chưa chạy) | `journalctl -u labapp -n 30`, kiểm tra `postgresql@14-main` và `/etc/labapp/labapp.env` |
| `/health` trả `"db":"sqlite"` | Env thiếu `DB_HOST`, app chạy nhầm chế độ tạm | Sửa env theo mẫu PostgreSQL, restart `labapp` **trước demo** |
| POST trả 400 | JSON sai: thiếu `content`, rỗng, hoặc > 1000 ký tự | Kiểm tra lại body (PowerShell thường hỏng dấu `"`) |
| Sau `kill -9`, PID mới vẫn bằng 0 | Chưa đợi đủ `RestartSec=3` | `sleep 6` rồi kiểm tra lại; nếu vẫn lỗi xem `systemctl status labapp` |
| `502 Bad Gateway` ngay sau khi kill | App đang restart | Đợi vài giây, chạy lại `curl` |

**Đối chiếu đề:** PDF đồ án, mục 3.1–3.3, mục 4.1–4.2, mục 6 và bảng kiểm trang 10–11.
