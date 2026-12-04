#pragma once

#include <ntddk.h>

#if defined(SOUNDS_FLAT_INCLUDES)
#include "sounds_ioctl.h"
#include "ringbuffer.h"
#else
#include "../include/sounds_ioctl.h"
#include "../src/ringbuffer.h"
#endif

NTSTATUS SoundsHookInitRing(VOID);
VOID SoundsHookDestroyRing(VOID);

/* Render: Audio Engine → ring (Host đọc) */
VOID SoundsHookOnRender(_In_reads_bytes_(Length) const VOID* Buffer, _In_ ULONG Length, _In_ BOOLEAN Active);

/* Capture mic: Host ghi → ring → Audio Engine đọc */
VOID SoundsHookOnMicWrite(_In_reads_bytes_(Length) const VOID* Buffer, _In_ ULONG Length);
SIZE_T SoundsHookOnMicRead(_Out_writes_bytes_(Length) VOID* Buffer, _In_ SIZE_T Length);

NTSTATUS SoundsHookCreateControl(_In_ PDRIVER_OBJECT DriverObject);
VOID SoundsHookDeleteControl(VOID);
