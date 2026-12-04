# Cài đặt driver Sounds Phone (Windows)

Driver tạo thiết bị output **Sounds Phone** trong menu Sound output (Win + Ctrl + V).

## Yêu cầu

- Windows 10/11 x64
- Visual Studio 2022 (Desktop development with C++)
- [Windows Driver Kit (WDK)](https://learn.microsoft.com/windows-hardware/drivers/download-the-wdk) khớp phiên bản SDK
- Git
- Quyền Administrator

## 1. Bật test-signing (máy dev)

Mở **Command Prompt / PowerShell Administrator**:

```bat
bcdedit /set testsigning on
```

Khởi động lại máy. Màn hình có thể hiện watermark "Test Mode".

> Production cần chứng chỉ EV Code Signing để tắt test-signing.

## 2. Lấy nguồn SYSVAD và áp overlay

```powershell
cd windows_driver\scripts
powershell -ExecutionPolicy Bypass -File .\fetch_and_patch.ps1
```

Thư mục build nằm tại `windows_driver\build\sysvad`.

## 3. Ghép hook PCM

Trong project SYSVAD (Visual Studio + WDK):

1. Thêm vào project: `ringbuffer.c`, `SoundsSaveHook.cpp`, `sounds_ioctl.h`, `ringbuffer.h`, `SoundsSaveHook.h`
2. Trong `DriverEntry` (sau init PortCls):
   - `SoundsHookInitRing()`
   - `SoundsHookCreateControl(DriverObject)`
3. Trong đường render PCM của WaveRT stream (khi Audio Engine đẩy buffer), gọi:
   - `SoundsHookOnRender(buffer, length, TRUE)`
4. Khi stream dừng: `SoundsHookOnRender(NULL, 0, FALSE)`
5. Capture mic: thay GenerateSine bằng `SoundsHookOnMicRead(buffer, length)` — xem `sysvad_overlay/MicCaptureHook.md`
6. Friendly name capture: **Sounds Phone Mic**
7. Trong unload: `SoundsHookDeleteControl()` rồi `SoundsHookDestroyRing()`

Build cấu hình **x64 / Release** → ra `SoundsPhone.sys` (đổi tên output nếu cần).

## 4. Cài driver

Copy `SoundsPhone.sys` cạnh `windows_driver\SoundsPhone.inf`, rồi (Admin):

```bat
pnputil /add-driver SoundsPhone.inf /install
```

Hoặc tạo thiết bị root:

```bat
devcon install SoundsPhone.inf ROOT\SoundsPhone
```

## 5. Kiểm tra

1. Output: **Win + Ctrl + V** → **Sounds Phone**
2. Input: Settings → Sound → Input → **Sounds Phone Mic**
3. Host ghi mic qua `IOCTL_SOUNDS_WRITE_MIC` trên `\\.\SoundsPhone`
4. Zoom/Teams chọn Sounds Phone Mic làm microphone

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

- Driver kernel là phần phức tạp nhất; overlay SYSVAD là đường đi khuyến nghị.
- Nếu chưa build được driver, Host vẫn nhận mic UDP (log) nhưng Zoom chưa thấy thiết bị mic.
- Firewall UDP **51200–51203**, TCP **51204**.
- Webcam: [cai-dat-camera.md](cai-dat-camera.md)
