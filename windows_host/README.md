# Sounds Host (Windows)

App tray/WPF: đọc PCM từ driver **Sounds Phone** (hoặc WASAPI loopback dự phòng), gửi UDP tới app Android.

## Chạy

```bat
dotnet restore
dotnet run -c Release
```

Hoặc mở `SoundsHost.csproj` bằng Visual Studio.

## Nguồn âm thanh

1. **Sounds Phone (driver)** — `\\.\SoundsPhone` + IOCTL (ưu tiên)
2. **Sounds Phone (WASAPI loopback)** — nếu thấy endpoint tên chứa "Sounds Phone"
3. **Vòng lặp hệ thống (thử nghiệm)** — loopback thiết bị mặc định khi chưa có driver

## USB tethering

Host nhận diện adapter RNDIS / USB Ethernet. Checkbox **Ưu tiên kết nối USB tethering** chọn điện thoại trên subnet USB trước khi tự kết nối. Trạng thái: `USB sẵn sàng: x.x.x.x` hoặc hướng dẫn bật tethering.

## UI

- Tiếng Việt: trạng thái nguồn, sóng mic, danh sách điện thoại (nhãn USB nếu có), Kết nối / Ngắt / Làm mới
- Log lỗi ra console kèm ngữ cảnh
