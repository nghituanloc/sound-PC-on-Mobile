# Cài đặt Sounds Phone Cam

Virtual webcam **Sounds Phone Cam** để Zoom/Teams/Discord chọn được.

## Yêu cầu

- Windows 10/11 x64
- Visual Studio 2022 + WDK
- Test-signing (máy dev)

```bat
bcdedit /set testsigning on
```

## Build

```powershell
cd windows_camera\scripts
powershell -ExecutionPolicy Bypass -File .\fetch_vcam_sample.ps1
```

Ghép shared memory `Local\SoundsPhoneCamFrames` (xem `windows_camera\include\SoundsPhoneCamShared.h`), đặt FriendlyName **Sounds Phone Cam**, build `SoundsPhoneCam.sys`.

## Cài

```bat
pnputil /add-driver SoundsPhoneCam.inf /install
```

## Kiểm tra

1. Settings → Bluetooth & devices → Cameras → **Sounds Phone Cam**
2. Chạy Sounds Host (bật Camera) + app Android (bật Camera)
3. Mở Camera app / Zoom → chọn Sounds Phone Cam

## Lưu ý

- Host luôn ghi frame vào shared memory (preview Host vẫn chạy khi chưa có driver).
- Production cần chứng chỉ ký EV.
