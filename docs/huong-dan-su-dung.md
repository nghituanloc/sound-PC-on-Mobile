# Hướng dẫn sử dụng Sounds

Biến điện thoại Android thành **loa ngoài**, **mic** và **webcam** của máy tính qua WiFi LAN hoặc USB tethering.

## Chuẩn bị

1. Kết nối mạng:
   - **WiFi:** PC và điện thoại cùng LAN (tránh guest WiFi isolation), hoặc
   - **USB:** cắm dây, trên điện thoại bật **USB tethering** (chia sẻ mạng USB).
2. Cài driver **Sounds Phone** (loa + mic) — xem [cai-dat-driver.md](cai-dat-driver.md).
3. Cài **Sounds Phone Cam** — xem [cai-dat-camera.md](cai-dat-camera.md).
4. Chạy **Sounds Host** trên PC; cài app **Sounds** trên Android.
5. Firewall: UDP **51200–51203**, TCP **51204** (cả adapter WiFi và USB).

## Ghép cặp (bắt buộc)

1. Trên **Sounds Host**, xem **Mã ghép cặp** 8 ký tự và mã QR.
2. Trên Android: nhập mã hoặc chạm **Quét QR**.
3. Sau khi ghép đúng, discovery mới được chấp nhận. Media không mã hóa (ưu tiên độ trễ thấp).
4. Nút **Tạo mã mới** trên PC hủy phiên cũ — cần nhập lại trên điện thoại.

## Trên Windows

1. Chạy Sounds Host (có thể chạy nền / khởi động cùng Windows).
2. Bật kênh cần dùng: **Loa**, **Mic**, **Camera**.
3. Sound output (`Win + Ctrl + V`): chọn **Sounds Phone** khi dùng loa.
4. Sound input / Microphone: chọn **Sounds Phone Mic**.
5. Camera (Settings hoặc Zoom/Teams): chọn **Sounds Phone Cam**.
6. Khi điện thoại hiện trong danh sách → **Kết nối** (hoặc tự kết nối).

## Trên Android

1. Mở app **Sounds**.
2. Nhập mã ghép cặp (hoặc quét QR) từ PC (đã lưu thì bỏ qua).
3. Chọn **WiFi** hoặc **USB**. Với USB: chạm **Mở USB tethering** và bật chia sẻ mạng USB.
4. Bật từng kênh độc lập: **Loa ngoài**, **Mic**, **Camera** (có thể đồng thời).
5. Bật **Khởi động cùng máy** nếu muốn chạy sau boot (cần đã lưu mã).
6. Chạm **Bắt đầu**, cho phép Mic/Camera/Thông báo khi hệ thống hỏi.
7. Đóng app vẫn giữ service nền.

## USB tethering (tóm tắt)

1. Cắm USB → app chọn **USB** → bật tethering.
2. Host hiện `USB sẵn sàng: ...` và điện thoại có nhãn **USB**.
3. Bật **Ưu tiên kết nối USB tethering** + tự kết nối trên Host.

## Kiểm tra nhanh

| Triệu chứng | Cách xử lý |
|-------------|------------|
| Host không thấy phone | Cùng subnet / USB tether đã bật; đúng mã; app đã Bắt đầu; tắt VPN; kiểm tra firewall adapter USB |
| Không thấy mạng USB trên Host | Bật USB tethering (không chỉ sạc); thử cáp data; xem Device Manager RNDIS |
| Từ chối ghép cặp | So khớp mã 8 ký tự / quét lại QR; thử Tạo mã mới |
| Zoom không thấy mic/cam | Cài driver; restart Zoom; kiểm tra Settings → Sound/Camera |
| Camera đen | Cho phép CAMERA; Host đã bật kênh Camera; TCP 51204 |
| Mic im | Cho phép RECORD_AUDIO; chọn Sounds Phone Mic trong app họp |
| Trễ loa cao | WiFi 5GHz; giảm khoảng cách |

## Gỡ kết nối

- Android: **Dừng**
- Host: **Ngắt** hoặc khay → Thoát
