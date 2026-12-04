# Sounds Mobile (Android)

App Flutter: điện thoại làm loa / mic / camera cho Sounds Host trên Windows.

## Kết nối

- **WiFi:** cùng mạng LAN với PC, nhập hoặc quét mã ghép cặp, Bắt đầu.
- **USB:** cắm dây → chọn **USB** → **Mở USB tethering** → bật chia sẻ mạng USB trên hệ thống → Bắt đầu. Host nhận HELLO qua mạng RNDIS (không cần WiFi).

Session (mã ghép, kênh, chế độ WiFi/USB) được lưu; mở lại app hoặc reboot có thể tự nối nếu lần trước chưa Dừng.

## Chạy

```bat
flutter pub get
flutter run
```

## Ghi chú

- Media không mã hóa để giảm trễ; ghép cặp HMAC vẫn bắt buộc.
- Khi vừa Loa vừa Mic: AEC + duck chống vọng loa vào mic.
