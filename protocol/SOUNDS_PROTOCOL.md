# Sounds LAN Protocol

Phiên bản: **3** (bắt buộc mã ghép cặp; media không mã hóa để giảm latency)

## Cổng

| Vai trò | Giao thức | Cổng |
|---------|-----------|------|
| Discovery | UDP broadcast | 51200 |
| Speaker audio (Host → Phone) | UDP unicast | 51201 |
| Control | TCP | 51202 |
| Mic audio (Phone → Host) | UDP unicast | 51203 |
| Camera (Phone → Host) | TCP | 51204 |

## Ghép cặp & mã hóa

- PC tạo mã ngẫu nhiên **8 ký tự** (hoặc QR `sounds:v3:CODE:HOST_IP`).
- Khóa AES-256 = `SHA256("SoundsPairV3|" + CODE)`.
- Discovery: HMAC-SHA256 token 8 byte sau tên thiết bị (`HMAC(key, "SNDS-PAIR-V3")` cắt 8 byte).
- Media (loa/mic/cam): **không mã hóa AES** (ưu tiên latency). Bảo vệ truy cập bằng mã ghép cặp ở discovery.
- `flags` bit1 = `FlagEncrypted` (dự phòng tương thích; Host hiện không bật).

## Discovery (UDP 51200)

### SOUNDS_HELLO (Phone → LAN) — version 3

```
Offset  Size  Field
0       4     magic = 0x534E4453 ("SNDS" little-endian)
4       1     type = 1 (HELLO)
5       1     version = 3
6       2     speaker_port (uint16 LE)
8       2     name_len (uint16 LE)
10      1     caps flags
11      1     reserved = 0
12      2     mic_port
14      2     camera_port
16      N     name UTF-8
16+N    8     auth_token (HMAC-SHA256 cắt 8 byte)
```

Host **từ chối** HELLO thiếu/sai token hoặc version < 3.

### SOUNDS_ACK (Host → Phone)

```
Offset  Size  Field
0       4     magic
4       1     type = 2 (ACK)
5       1     version = 3
6       1     host_caps
7       1     reserved = 0
8       2     name_len
10      N     host name UTF-8
10+N    8     auth_token
```

## Speaker / Mic (UDP)

Cùng layout header 22 byte. `flags`: bit0 = PCM16, bit1 = encrypted.

Khi encrypted, `payload` = nonce(12) + AES-GCM(cipher||tag). Channel id trong nonce: AUDIO=10, MIC=11.

## Camera (TCP 51204)

```
Offset  Size  Field
0       4     magic
4       1     type = 20 (VIDEO_JPEG)
5       1     version = 3
6       1     flags (bit1 = encrypted)
7       1     reserved
8       4     seq
12      2     width
14      2     height
16      4     payload_len
20      L     JPEG hoặc AES-GCM(JPEG) — channel id VIDEO=20
```

## Caps flags

| Bit | Ý nghĩa |
|-----|---------|
| 0 | Speaker |
| 1 | Mic |
| 2 | Camera |

## Tham số

- Speaker: 48 kHz stereo, frame 10 ms
- Mic: 48 kHz mono, frame 10 ms
- Camera: JPEG 640x480, ~15 fps
- Ba kênh độc lập / đồng thời
