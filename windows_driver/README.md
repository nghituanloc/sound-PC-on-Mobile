# Sounds Phone Virtual Audio Driver

Tạo endpoint render **Sounds Phone** (loa) và capture **Sounds Phone Mic**, giao tiếp user-mode qua `\\.\SoundsPhone`:
- `IOCTL_SOUNDS_READ_PCM` — Host đọc loa
- `IOCTL_SOUNDS_WRITE_MIC` — Host ghi mic

## Cấu trúc

- `include/sounds_ioctl.h` — IOCTL / format dùng chung kernel + Host
- `src/ringbuffer.*` — vòng đệm PCM
- `src/control_device.c` — device IOCTL (tham khảo)
- `src/adapter.c` — khung PortCls (tham khảo)
- `sysvad_overlay/` — hook gắn vào Microsoft SYSVAD
- `scripts/fetch_and_patch.ps1` — clone SYSVAD và áp overlay tự động
- `scripts/ci-build.ps1` — patch + MSBuild + đóng gói
- `scripts/install-local.ps1` — test-signing + cài ROOT device
- `SoundsPhone.inf` — INF stub (ưu tiên INF từ package CI)

## Build CI / local

```powershell
cd scripts
powershell -ExecutionPolicy Bypass -File .\ci-build.ps1
```

GitHub Actions: `.github/workflows/build-driver.yml` upload artifact `SoundsPhone-driver`.

Chi tiết: [../docs/cai-dat-driver.md](../docs/cai-dat-driver.md)

## IOCTL

| Code | Mô tả |
|------|--------|
| `IOCTL_SOUNDS_GET_FORMAT` | 48 kHz / 2 ch / 16-bit |
| `IOCTL_SOUNDS_READ_PCM` | Đọc PCM từ ring buffer |
| `IOCTL_SOUNDS_GET_STATS` | Thống kê ring / underrun |
| `IOCTL_SOUNDS_WRITE_MIC` | Ghi PCM mic vào ring |
