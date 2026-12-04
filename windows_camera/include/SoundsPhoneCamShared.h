/*++
  Shared memory layout: Host ghi frame → Virtual Camera driver/service đọc.
  Mapping name: Local\SoundsPhoneCamFrames
--*/

#pragma once

#ifdef _KERNEL_MODE
#include <ntddk.h>
#else
#include <windows.h>
#include <stdint.h>
#endif

#define SOUNDS_CAM_MAPPING_NAME L"Local\\SoundsPhoneCamFrames"
#define SOUNDS_CAM_EVENT_NAME   L"Local\\SoundsPhoneCamFrameReady"
#define SOUNDS_CAM_DEVICE_PATH  L"\\\\.\\SoundsPhoneCam"
#define SOUNDS_CAM_FRIENDLY     L"Sounds Phone Cam"

#define SOUNDS_CAM_MAX_WIDTH  1280
#define SOUNDS_CAM_MAX_HEIGHT 720
#define SOUNDS_CAM_MAX_FRAME  (SOUNDS_CAM_MAX_WIDTH * SOUNDS_CAM_MAX_HEIGHT * 3 / 2) /* NV12 */

#define SOUNDS_CAM_FMT_JPEG 1
#define SOUNDS_CAM_FMT_NV12 2

#pragma pack(push, 1)
typedef struct _SOUNDS_CAM_HEADER {
    UINT32 Magic;       /* 'SCAM' 0x4D414353 */
    UINT32 Version;     /* 1 */
    UINT32 Seq;
    UINT32 Width;
    UINT32 Height;
    UINT32 Format;      /* SOUNDS_CAM_FMT_* */
    UINT32 DataSize;
    UINT32 TimestampMs;
    UINT32 Reserved;
} SOUNDS_CAM_HEADER;

typedef struct _SOUNDS_CAM_SHARED {
    SOUNDS_CAM_HEADER Header;
    UINT8 Data[SOUNDS_CAM_MAX_FRAME];
} SOUNDS_CAM_SHARED;
#pragma pack(pop)

#define SOUNDS_CAM_MAGIC 0x4D414353u

#define SOUNDS_CAM_DEVICE_TYPE 0x8001
#define IOCTL_SOUNDS_CAM_PUSH_FRAME CTL_CODE(SOUNDS_CAM_DEVICE_TYPE, 0x900, METHOD_BUFFERED, FILE_WRITE_ACCESS)
#define IOCTL_SOUNDS_CAM_GET_INFO   CTL_CODE(SOUNDS_CAM_DEVICE_TYPE, 0x901, METHOD_BUFFERED, FILE_READ_ACCESS)
