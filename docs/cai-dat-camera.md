# Cài đặt Sounds Phone Cam

Virtual webcam **Sounds Phone Cam** để Zoom/Teams chọn được.

## Cách nhanh (CI artifact)

1. Tải artifact Actions **SoundsPhoneCam-driver** (workflow Build Sounds Phone Cam).
2. Admin: `bcdedit /set testsigning on` → khởi động lại (nếu chưa).
3. Trong thư mục artifact:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-local.ps1
```

4. Settings → Bluetooth & devices → Cameras → **Sounds Phone Cam**

## Lưu ý

- Preview trong **Sounds Host** dùng shared memory — chạy được **trước** khi cài driver.
- Zoom/Teams/Settings Cameras chỉ thấy thiết bị sau khi cài `SoundsPhoneCam.sys`.
- Bản CI đầu dựa trên mẫu AvsCamera (có thể hiện hình mẫu); ghép frame từ điện thoại là bước tiếp.
- Camera thật (Rapoo, …) vẫn hiện bình thường bên cạnh.
