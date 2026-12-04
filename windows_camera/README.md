# Sounds Phone Cam

Virtual webcam hiện trong Windows Camera / Zoom / Teams với tên **Sounds Phone Cam**.

## Kiến trúc

1. **Sounds Host** nhận JPEG từ điện thoại → decode → ghi NV12/JPEG vào shared memory `Local\SoundsPhoneCamFrames`.
2. **Driver / Frame Server source** đọc shared memory (hoặc IOCTL) và expose endpoint camera.

## Build / CI

```powershell
cd scripts
powershell -ExecutionPolicy Bypass -File .\ci-build.ps1
```

GitHub Actions: `.github/workflows/build-camera.yml` → artifact `SoundsPhoneCam-driver`.

Cài: `install-local.ps1` (test-signing + ký cat). Chi tiết: [../docs/cai-dat-camera.md](../docs/cai-dat-camera.md)

## Shared memory (Host luôn ghi)

Xem `include/SoundsPhoneCamShared.h`. Host không cần đợi driver để preview; driver cần để Zoom thấy thiết bị.
