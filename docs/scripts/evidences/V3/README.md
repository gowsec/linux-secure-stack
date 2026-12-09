### Một số ảnh trong V3 bị tách do được chụp trên các VM hay terminal khác nhau
Những ảnh trong thư mục này bao gồm:

STT | Tên ảnh | Nội dung |
|---|---|---|
| 1 | `fstab-mount.png` | `findmnt /srv/backup` và dòng `/etc/fstab` trên VM2 **sau reboot** |
| 2 | `https-allowed.png` | `nc` tới 443 thành công và HTTPS `/health` phản hồi |
| 3 | `ports-listening.png` | Output `ss -lntp` cho các cổng 22/80/443/8000/5432, nhìn rõ `Local Address:Port` |
| 4 | `postgre-auto-start.png` | Ảnh dự phòng, dùng để chứng minh dịch vụ `postgresql@14-main` được `enable`, vì trong ảnh `services-active.png` chỉ thể hiện `enable-runtime` (tức là chỉ áp dụng tạm thời trong phiên hiện tại, reboot sẽ mất) |
| 5 | `services-active.png` | Kết quả vòng lặp active/enabled |
| 6 | `timers.png` | Các timer `lab-*` và cột `NEXT` |
| 7 | `ufw-private-ports-1.png` | Thử `nc` tới 8000/5432 thất bại (chụp trên vm linux riêng) |
| 8 | `ufw-private-ports-2.png` | output `ss` chỉ bind `127.0.0.1` |
| 9 | `ufw-status.png` | `Status: active`, `Default: deny (incoming)`, toàn bộ rule thực tế |
| 10 | `ufw-test-port-blocked-1.png` | Listener tạm trên `18080`|
| 11 | `ufw-test-port-blocked-2.png` | Lệnh client thất bại (chụp trên vm linux riêng) |
| 12 | `ufw-test-port-blocked-3.png` | Log UFW BLOCK có source/destination port tương ứng |