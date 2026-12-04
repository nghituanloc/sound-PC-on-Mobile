# Bản đóng gói Sounds

| File | Mô tả |
|------|--------|
| `Sounds-1.0.0.apk` | App Android (cài trực tiếp) |
| `SoundsPhone-driver.zip` | Gói nguồn driver + INF + icon |

## App Android

Cài APK trên điện thoại (cho phép nguồn không xác định nếu cần).

## Driver Windows

1. Giải nén `SoundsPhone-driver.zip`
2. Build `SoundsPhone.sys` theo `cai-dat-driver.md` (cần WDK)
3. Copy `SoundsPhone.sys` cạnh `SoundsPhone.inf` và `SoundsPhone.ico`
4. Admin: `pnputil /add-driver SoundsPhone.inf /install`

Gói zip chưa chứa file `.sys` (cần máy có WDK để biên dịch kernel).
