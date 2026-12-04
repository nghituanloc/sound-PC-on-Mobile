#pragma once

#include <ntddk.h>
#include <wdf.h>
#include <portcls.h>
#include <stdunk.h>
#include <ksdebug.h>
#include "../include/sounds_ioctl.h"
#include "ringbuffer.h"

#define SOUNDS_POOL_TAG 'dnSS'
#define SOUNDS_FRIENDLY_NAME L"Sounds Phone"

typedef struct _SOUNDS_ADAPTER {
    SOUNDS_RING_BUFFER Ring;
    PDEVICE_OBJECT ControlDevice;
    UNICODE_STRING ControlSymlink;
    BOOLEAN ControlCreated;
} SOUNDS_ADAPTER, *PSOUNDS_ADAPTER;

PSOUNDS_ADAPTER SoundsGetAdapter(VOID);
NTSTATUS SoundsCreateControlDevice(_In_ PDRIVER_OBJECT DriverObject, _In_ PSOUNDS_ADAPTER Adapter);
VOID SoundsDeleteControlDevice(_In_ PSOUNDS_ADAPTER Adapter);

/* Wave render hook: push PCM into ring when Audio Engine writes */
VOID SoundsOnRenderPcm(_In_reads_bytes_(Length) const VOID* Data, _In_ SIZE_T Length, _In_ BOOLEAN Active);
