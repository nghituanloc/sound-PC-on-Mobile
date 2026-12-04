# Overlay trên Microsoft SYSVAD

Driver audio ảo đầy đủ (hiện trong Sound output) được xây bằng cách lấy mẫu [SYSVAD](https://github.com/microsoft/Windows-driver-samples/tree/main/audio/sysvad) rồi áp overlay trong thư mục này.

## Thay đổi chính

1. Đổi tên endpoint hiển thị thành **Sounds Phone**
2. PCM render ghi vào ring buffer thay vì (hoặc ngoài) file WAV
3. Thêm control device `\\.\SoundsPhone` + `IOCTL_SOUNDS_READ_PCM`

Chạy `..\scripts\fetch_and_patch.ps1` (tự ghép hook) rồi `..\scripts\ci-build.ps1`, hoặc lấy artifact từ GitHub Actions.
