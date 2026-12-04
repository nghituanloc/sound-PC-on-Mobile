# Gắn mic ảo Sounds Phone Mic

Sau khi `fetch_and_patch.ps1`, trong SYSVAD capture stream (chỗ GenerateSine / WriteBytes của mic):

1. Thay sinh sine bằng:

```cpp
SoundsHookOnMicRead(buffer, length);
```

2. Friendly name capture endpoint / jack: **Sounds Phone Mic**

3. Host ghi PCM mono 48 kHz qua `IOCTL_SOUNDS_WRITE_MIC` trên `\\.\SoundsPhone`.

Zoom/Teams chọn **Sounds Phone Mic** làm microphone.
