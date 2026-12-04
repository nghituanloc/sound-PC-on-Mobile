# Cài đặt driver Sounds Phone (Windows)

Driver tạo thiết bị output **Sounds Phone** và input **Sounds Phone Mic**.

## Cách nhanh: tải artifact CI (khuyến nghị)

1. Vào GitHub Actions workflow **Build Sounds Phone driver**, tải artifact `SoundsPhone-driver` (hoặc `SoundsPhone-driver-bin-zip`).
2. Giải nén vào một thư mục.
3. Mở **PowerShell Administrator**:

```powershell
bcdedit /set testsigning on
```

4. Khởi động lại máy (màn hình có thể hiện "Test Mode").
5. Trong thư mục artifact (Admin):

```powershell
powershell -ExecutionPolicy Bypass -File .\install-local.ps1
```

6. Vào **Settings → System → Sound**, chọn **Sounds Phone** / **Sounds Phone Mic**.

CI không thay được bước cắm tai nghe / mở Sound settings / Zoom trên máy thật.

> Production cần chứng chỉ EV Code Signing để tắt test-signing.

## Cách build tay (WDK trên máy)

### Yêu cầu

- Windows 10/11 x64
- Visual Studio 2022 (Desktop development with C++)
- [Windows Driver Kit (WDK)](https://learn.microsoft.com/windows-hardware/drivers/download-the-wdk) khớp SDK
- Git
- Quyền Administrator

### Build

```powershell
cd windows_driver\scripts
powershell -ExecutionPolicy Bypass -File .\ci-build.ps1
```

Hoặc chỉ chuẩn bị nguồn rồi mở VS:

```powershell
powershell -ExecutionPolicy Bypass -File .\fetch_and_patch.ps1
```

Script tự ghép: `ringbuffer`, `SoundsSaveHook`, DriverEntry, ReadBytes/WriteBytes, brand INF.

Kết quả: `windows_driver\build\package\` và `dist\SoundsPhone-driver-bin.zip`.

### Cài

```powershell
cd ..\build\package
powershell -ExecutionPolicy Bypass -File .\install-local.ps1
```

Hardware ID: `ROOT\SoundsPhone`

## Kiểm tra

1. Output: **Speakers (Sounds Phone)** — bản mới chỉ còn 1 loa + 1 mic (không còn Headphones/SPDIF/…)
2. Input: Settings → Sound → Input → **Sounds Phone Mic**
3. Host: `\\.\SoundsPhone` (`IOCTL_SOUNDS_READ_PCM` / `IOCTL_SOUNDS_WRITE_MIC`)
4. Zoom/Teams chọn Sounds Phone Mic làm microphone

Nếu vẫn thấy nhiều endpoint cũ: gỡ driver cũ (`pnputil /enum-drivers` rồi `/delete-driver … /uninstall /force`) rồi cài lại artifact mới.

## Gỡ cài

```bat
pnputil /enum-drivers
pnputil /delete-driver OEMXX.inf /uninstall /force
```

Tắt test-signing khi không còn cần:

```bat
bcdedit /set testsigning off
```

## Lưu ý

- Overlay SYSVAD là đường đi khuyến nghị; stub `SoundsPhone.inf` trong repo không đủ topology nếu thiếu bản build CI.
- Firewall UDP **51200–51203**, TCP **51204**.
- Webcam: [cai-dat-camera.md](cai-dat-camera.md)
