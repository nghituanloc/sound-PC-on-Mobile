# Sounds Phone Cam

Virtual webcam hiện trong Windows Camera / Zoom / Teams với tên **Sounds Phone Cam**.

## Kiến trúc

1. **Sounds Host** nhận JPEG từ điện thoại → decode → ghi NV12/JPEG vào shared memory `Local\SoundsPhoneCamFrames`.
2. **Driver / Frame Server source** đọc shared memory (hoặc IOCTL) và expose endpoint camera.

## Build (WDK)

1. Bật test-signing (giống audio driver).
2. Clone mẫu Microsoft Virtual Camera / Frame Server:

```powershell
cd scripts
powershell -ExecutionPolicy Bypass -File .\fetch_vcam_sample.ps1
```

3. Overlay: đọc `SoundsPhoneCamShared.h`, đổi friendly name thành **Sounds Phone Cam**, poll shared memory mỗi frame.
4. Build `SoundsPhoneCam.sys`, cài:

```bat
pnputil /add-driver SoundsPhoneCam.inf /install
```

5. Kiểm tra: Settings → Bluetooth & devices → Cameras, hoặc Zoom → Camera.

## Shared memory (Host luôn ghi)

Xem `include/SoundsPhoneCamShared.h`. Host không cần đợi driver để preview; driver cần để Zoom thấy thiết bị.
