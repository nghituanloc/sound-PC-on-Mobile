#include "ringbuffer.h"

NTSTATUS
SoundsRingInit(
    _Out_ PSOUNDS_RING_BUFFER Ring,
    _In_ SIZE_T Capacity
    )
{
    RtlZeroMemory(Ring, sizeof(*Ring));
    Ring->Buffer = (PUCHAR)ExAllocatePool2(POOL_FLAG_NON_PAGED, Capacity, 'dnSS');
    if (Ring->Buffer == NULL) {
        return STATUS_INSUFFICIENT_RESOURCES;
    }
    Ring->Capacity = Capacity;
    KeInitializeSpinLock(&Ring->Lock);
    return STATUS_SUCCESS;
}

VOID
SoundsRingDestroy(
    _Inout_ PSOUNDS_RING_BUFFER Ring
    )
{
    if (Ring->Buffer != NULL) {
        ExFreePoolWithTag(Ring->Buffer, 'dnSS');
        Ring->Buffer = NULL;
    }
}

SIZE_T
SoundsRingWrite(
    _Inout_ PSOUNDS_RING_BUFFER Ring,
    _In_reads_bytes_(Length) const VOID* Data,
    _In_ SIZE_T Length
    )
{
    KIRQL oldIrql;
    SIZE_T written = 0;
    const UCHAR* src = (const UCHAR*)Data;

    KeAcquireSpinLock(&Ring->Lock, &oldIrql);

    while (written < Length) {
        SIZE_T fill = (SIZE_T)Ring->Fill;
        if (fill >= Ring->Capacity) {
            Ring->Overruns++;
            break;
        }
        SIZE_T space = Ring->Capacity - fill;
        SIZE_T chunk = Length - written;
        if (chunk > space) {
            chunk = space;
        }
        SIZE_T writePos = (SIZE_T)Ring->WritePos;
        SIZE_T toEnd = Ring->Capacity - writePos;
        SIZE_T first = chunk < toEnd ? chunk : toEnd;
        RtlCopyMemory(Ring->Buffer + writePos, src + written, first);
        if (chunk > first) {
            RtlCopyMemory(Ring->Buffer, src + written + first, chunk - first);
        }
        Ring->WritePos = (LONG)((writePos + chunk) % Ring->Capacity);
        InterlockedAdd(&Ring->Fill, (LONG)chunk);
        Ring->BytesWritten += chunk;
        written += chunk;
    }

    KeReleaseSpinLock(&Ring->Lock, oldIrql);
    return written;
}

SIZE_T
SoundsRingRead(
    _Inout_ PSOUNDS_RING_BUFFER Ring,
    _Out_writes_bytes_(Length) VOID* Data,
    _In_ SIZE_T Length
    )
{
    KIRQL oldIrql;
    SIZE_T read = 0;
    UCHAR* dst = (UCHAR*)Data;

    KeAcquireSpinLock(&Ring->Lock, &oldIrql);

    while (read < Length) {
        SIZE_T fill = (SIZE_T)Ring->Fill;
        if (fill == 0) {
            Ring->Underruns++;
            break;
        }
        SIZE_T chunk = Length - read;
        if (chunk > fill) {
            chunk = fill;
        }
        SIZE_T readPos = (SIZE_T)Ring->ReadPos;
        SIZE_T toEnd = Ring->Capacity - readPos;
        SIZE_T first = chunk < toEnd ? chunk : toEnd;
        RtlCopyMemory(dst + read, Ring->Buffer + readPos, first);
        if (chunk > first) {
            RtlCopyMemory(dst + read + first, Ring->Buffer, chunk - first);
        }
        Ring->ReadPos = (LONG)((readPos + chunk) % Ring->Capacity);
        InterlockedAdd(&Ring->Fill, -(LONG)chunk);
        Ring->BytesRead += chunk;
        read += chunk;
    }

    KeReleaseSpinLock(&Ring->Lock, oldIrql);
    return read;
}

VOID
SoundsRingGetStats(
    _In_ PSOUNDS_RING_BUFFER Ring,
    _Out_ PSOUNDS_STATS Stats
    )
{
    KIRQL oldIrql;
    KeAcquireSpinLock(&Ring->Lock, &oldIrql);
    Stats->BytesWritten = Ring->BytesWritten;
    Stats->BytesRead = Ring->BytesRead;
    Stats->RingFillBytes = (UINT32)Ring->Fill;
    Stats->RingCapacityBytes = (UINT32)Ring->Capacity;
    Stats->Underruns = Ring->Underruns;
    Stats->Overruns = Ring->Overruns;
    Stats->IsActive = Ring->Active ? 1u : 0u;
    KeReleaseSpinLock(&Ring->Lock, oldIrql);
}

VOID
SoundsRingSetActive(
    _Inout_ PSOUNDS_RING_BUFFER Ring,
    _In_ BOOLEAN Active
    )
{
    KIRQL oldIrql;
    KeAcquireSpinLock(&Ring->Lock, &oldIrql);
    Ring->Active = Active;
    KeReleaseSpinLock(&Ring->Lock, oldIrql);
}

VOID
SoundsRingReset(
    _Inout_ PSOUNDS_RING_BUFFER Ring
    )
{
    KIRQL oldIrql;
    KeAcquireSpinLock(&Ring->Lock, &oldIrql);
    Ring->WritePos = 0;
    Ring->ReadPos = 0;
    Ring->Fill = 0;
    KeReleaseSpinLock(&Ring->Lock, oldIrql);
}
