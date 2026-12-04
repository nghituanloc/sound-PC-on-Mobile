# Sounds

Biến điện thoại **Android** thành **loa ngoài**, **mic** và **webcam** của máy tính Windows qua **WiFi LAN** hoặc **USB tethering** (cắm dây, bật chia sẻ mạng USB).

## Thành phần

| Thư mục | Vai trò |
|---------|---------|
| `protocol/` | Discovery / loa / mic / camera |
| `windows_driver/` | **Sounds Phone** (loa) + **Sounds Phone Mic** |
| `windows_camera/` | **Sounds Phone Cam** (webcam ảo) |
| `windows_host/` | Host tray: stream loa, nhận mic/cam |
| `mobile/` | App Flutter Android (3 kênh độc lập/đồng thời) |
| `docs/` | Cài đặt và hướng dẫn |

## Luồng

```
PC apps → Sounds Phone (loa) → Host → UDP → Android loa ngoài
Android mic → UDP → Host → Sounds Phone Mic → Zoom/Teams
Android cam → TCP → Host → Sounds Phone Cam → Zoom/Teams
```

Ba kênh bật độc lập hoặc đồng thời. Ghép cặp bằng mã 8 ký tự / QR (chặn thiết bị lạ). Media không mã hóa để giữ độ trễ thấp. Mã ghép và session được lưu để khởi động lại không phải thiết lập lại.

### Kết nối USB tethering

1. Cắm USB giữa điện thoại và PC.
2. Trên điện thoại: chọn **USB** trong app → **Mở USB tethering** → bật chia sẻ mạng USB.
3. Trên Host: bật **Ưu tiên kết nối USB tethering** (mặc định); khi thấy dòng `USB sẵn sàng: ...` và điện thoại trong danh sách (nhãn USB), tự kết nối nếu đã bật tự kết nối.
4. Firewall Windows: cho phép Sounds Host trên mạng Private/Public của adapter USB nếu bị chặn.

WiFi vẫn dùng như cũ (cùng LAN).

## Bản đóng gói

Thư mục [`dist/`](dist/):

- `Sounds-1.0.0.apk` — cài app Android
- `SoundsPhone-driver.zip` — gói INF/icon/nguồn driver (build tay bằng WDK)
- `SoundsPhone-driver-bin.zip` — binary từ GitHub Actions (sau khi workflow **Build Sounds Phone driver** chạy xong)

Cài thử driver: bật test-signing → tải artifact → `install-local.ps1`. Chi tiết: [docs/cai-dat-driver.md](docs/cai-dat-driver.md) · [dist/README.md](dist/README.md)

## Chạy nhanh (dev)

### Windows Host

```bat
cd windows_host
dotnet run -c Release
```

### Android

```bat
cd mobile
flutter pub get
flutter run
```

## Driver

- Loa + Mic: [docs/cai-dat-driver.md](docs/cai-dat-driver.md)
- Camera: [docs/cai-dat-camera.md](docs/cai-dat-camera.md)

## Tài liệu

- [Hướng dẫn sử dụng](docs/huong-dan-su-dung.md)
- [Protocol](protocol/SOUNDS_PROTOCOL.md)

## Giới hạn

- Chỉ Android.
- Webcam/mic ảo cần build + test-signing (WDK); Host vẫn preview cam và nhận mic khi chưa cài driver.
- Cam mặc định 640x480 @ ~15 fps JPEG.
