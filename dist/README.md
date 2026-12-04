# Bản đóng gói Sounds

| File | Mô tả |
|------|--------|
| `Sounds-1.0.0.apk` | App Android (cài trực tiếp) |
| `SoundsPhone-driver.zip` | Gói nguồn driver + INF + icon (build tay bằng WDK) |
| `SoundsPhone-driver-bin.zip` | Gói binary từ CI (sys + inf + install-local.ps1) khi workflow chạy xong |

## App Android

Cài APK trên điện thoại (cho phép nguồn không xác định nếu cần).

## Driver Windows (cài thử)

1. Tải artifact Actions **SoundsPhone-driver** hoặc `SoundsPhone-driver-bin.zip` sau khi workflow xanh.
2. Admin: `bcdedit /set testsigning on` → khởi động lại.
3. Trong thư mục giải nén: `powershell -ExecutionPolicy Bypass -File .\install-local.ps1`
4. Chọn **Sounds Phone** trong Sound settings.

Chi tiết: [docs/cai-dat-driver.md](../docs/cai-dat-driver.md)
