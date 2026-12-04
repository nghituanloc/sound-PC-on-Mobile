/*++
  Lock-free-ish single-producer single-consumer PCM ring buffer (kernel)
--*/

#pragma once

#include "../include/sounds_ioctl.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct _SOUNDS_RING_BUFFER {
    PUCHAR Buffer;
    SIZE_T Capacity;
    volatile LONG WritePos;
    volatile LONG ReadPos;
    volatile LONG Fill;
    KSPIN_LOCK Lock;
    UINT64 BytesWritten;
    UINT64 BytesRead;
    UINT32 Overruns;
    UINT32 Underruns;
    BOOLEAN Active;
} SOUNDS_RING_BUFFER, *PSOUNDS_RING_BUFFER;

NTSTATUS SoundsRingInit(_Out_ PSOUNDS_RING_BUFFER Ring, _In_ SIZE_T Capacity);
VOID SoundsRingDestroy(_Inout_ PSOUNDS_RING_BUFFER Ring);
SIZE_T SoundsRingWrite(_Inout_ PSOUNDS_RING_BUFFER Ring, _In_reads_bytes_(Length) const VOID* Data, _In_ SIZE_T Length);
SIZE_T SoundsRingRead(_Inout_ PSOUNDS_RING_BUFFER Ring, _Out_writes_bytes_(Length) VOID* Data, _In_ SIZE_T Length);
VOID SoundsRingGetStats(_In_ PSOUNDS_RING_BUFFER Ring, _Out_ PSOUNDS_STATS Stats);
VOID SoundsRingSetActive(_Inout_ PSOUNDS_RING_BUFFER Ring, _In_ BOOLEAN Active);
VOID SoundsRingReset(_Inout_ PSOUNDS_RING_BUFFER Ring);

#ifdef __cplusplus
}
#endif
