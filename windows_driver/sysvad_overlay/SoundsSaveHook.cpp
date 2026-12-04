/*++
  Hook PCM SYSVAD:
  - Render → ring (Host READ)
  - Mic capture ← ring (Host WRITE); WaveRT capture đọc từ ring
  - Control device \\.\SoundsPhone (chain IRP với PortCls, không ghi đè dispatch)
--*/

#include "SoundsSaveHook.h"

static SOUNDS_RING_BUFFER g_RenderRing = {};
static SOUNDS_RING_BUFFER g_MicRing = {};
static BOOLEAN g_RenderReady = FALSE;
static BOOLEAN g_MicReady = FALSE;
static PDEVICE_OBJECT g_ControlDevice = NULL;
static UNICODE_STRING g_Symlink = {};
static BOOLEAN g_ControlReady = FALSE;

static PDRIVER_DISPATCH g_PrevCreate = NULL;
static PDRIVER_DISPATCH g_PrevClose = NULL;
static PDRIVER_DISPATCH g_PrevDeviceControl = NULL;

extern "C" DRIVER_DISPATCH SoundsControlCreate;
extern "C" DRIVER_DISPATCH SoundsControlClose;
extern "C" DRIVER_DISPATCH SoundsControlIoctl;

NTSTATUS
SoundsHookInitRing(VOID)
{
    NTSTATUS status = SoundsRingInit(&g_RenderRing, SOUNDS_RING_BYTES);
    if (!NT_SUCCESS(status)) {
        DbgPrint("SoundsPhone: SoundsRingInit render failed 0x%08X\n", status);
        return status;
    }
    g_RenderReady = TRUE;

    status = SoundsRingInit(&g_MicRing, SOUNDS_MIC_RING_BYTES);
    if (!NT_SUCCESS(status)) {
        DbgPrint("SoundsPhone: SoundsRingInit mic failed 0x%08X\n", status);
        SoundsRingDestroy(&g_RenderRing);
        g_RenderReady = FALSE;
        return status;
    }
    g_MicReady = TRUE;
    return STATUS_SUCCESS;
}

VOID
SoundsHookDestroyRing(VOID)
{
    if (g_RenderReady) {
        SoundsRingDestroy(&g_RenderRing);
        g_RenderReady = FALSE;
    }
    if (g_MicReady) {
        SoundsRingDestroy(&g_MicRing);
        g_MicReady = FALSE;
    }
}

VOID
SoundsHookOnRender(
    _In_reads_bytes_(Length) const VOID* Buffer,
    _In_ ULONG Length,
    _In_ BOOLEAN Active
    )
{
    if (!g_RenderReady) {
        return;
    }
    SoundsRingSetActive(&g_RenderRing, Active);
    if (Active && Buffer != NULL && Length > 0) {
        SoundsRingWrite(&g_RenderRing, Buffer, Length);
    }
}

VOID
SoundsHookOnMicWrite(
    _In_reads_bytes_(Length) const VOID* Buffer,
    _In_ ULONG Length
    )
{
    if (!g_MicReady || Buffer == NULL || Length == 0) {
        return;
    }
    SoundsRingSetActive(&g_MicRing, TRUE);
    SoundsRingWrite(&g_MicRing, Buffer, Length);
}

SIZE_T
SoundsHookOnMicRead(
    _Out_writes_bytes_(Length) VOID* Buffer,
    _In_ SIZE_T Length
    )
{
    if (!g_MicReady || Buffer == NULL || Length == 0) {
        return 0;
    }
    SIZE_T got = SoundsRingRead(&g_MicRing, Buffer, Length);
    if (got < Length) {
        RtlZeroMemory((PUCHAR)Buffer + got, Length - got);
    }
    return Length;
}

NTSTATUS
SoundsControlCreate(
    _In_ PDEVICE_OBJECT DeviceObject,
    _Inout_ PIRP Irp
    )
{
    if (DeviceObject == g_ControlDevice) {
        Irp->IoStatus.Status = STATUS_SUCCESS;
        Irp->IoStatus.Information = 0;
        IoCompleteRequest(Irp, IO_NO_INCREMENT);
        return STATUS_SUCCESS;
    }
    if (g_PrevCreate != NULL) {
        return g_PrevCreate(DeviceObject, Irp);
    }
    Irp->IoStatus.Status = STATUS_INVALID_DEVICE_REQUEST;
    Irp->IoStatus.Information = 0;
    IoCompleteRequest(Irp, IO_NO_INCREMENT);
    return STATUS_INVALID_DEVICE_REQUEST;
}

NTSTATUS
SoundsControlClose(
    _In_ PDEVICE_OBJECT DeviceObject,
    _Inout_ PIRP Irp
    )
{
    if (DeviceObject == g_ControlDevice) {
        Irp->IoStatus.Status = STATUS_SUCCESS;
        Irp->IoStatus.Information = 0;
        IoCompleteRequest(Irp, IO_NO_INCREMENT);
        return STATUS_SUCCESS;
    }
    if (g_PrevClose != NULL) {
        return g_PrevClose(DeviceObject, Irp);
    }
    Irp->IoStatus.Status = STATUS_SUCCESS;
    Irp->IoStatus.Information = 0;
    IoCompleteRequest(Irp, IO_NO_INCREMENT);
    return STATUS_SUCCESS;
}

NTSTATUS
SoundsControlIoctl(
    _In_ PDEVICE_OBJECT DeviceObject,
    _Inout_ PIRP Irp
    )
{
    if (DeviceObject != g_ControlDevice) {
        if (g_PrevDeviceControl != NULL) {
            return g_PrevDeviceControl(DeviceObject, Irp);
        }
        Irp->IoStatus.Status = STATUS_INVALID_DEVICE_REQUEST;
        Irp->IoStatus.Information = 0;
        IoCompleteRequest(Irp, IO_NO_INCREMENT);
        return STATUS_INVALID_DEVICE_REQUEST;
    }

    PIO_STACK_LOCATION sp = IoGetCurrentIrpStackLocation(Irp);
    NTSTATUS status = STATUS_INVALID_DEVICE_REQUEST;
    ULONG_PTR info = 0;

    switch (sp->Parameters.DeviceIoControl.IoControlCode) {
    case IOCTL_SOUNDS_GET_FORMAT: {
        if (sp->Parameters.DeviceIoControl.OutputBufferLength < sizeof(SOUNDS_AUDIO_FORMAT)) {
            status = STATUS_BUFFER_TOO_SMALL;
            break;
        }
        auto* fmt = (SOUNDS_AUDIO_FORMAT*)Irp->AssociatedIrp.SystemBuffer;
        fmt->SampleRate = SOUNDS_SAMPLE_RATE;
        fmt->Channels = SOUNDS_CHANNELS;
        fmt->BitsPerSample = SOUNDS_BITS_PER_SAMPLE;
        fmt->BytesPerSecond = SOUNDS_SAMPLE_RATE * SOUNDS_BYTES_PER_SAMPLE;
        info = sizeof(SOUNDS_AUDIO_FORMAT);
        status = STATUS_SUCCESS;
        break;
    }
    case IOCTL_SOUNDS_GET_MIC_FORMAT: {
        if (sp->Parameters.DeviceIoControl.OutputBufferLength < sizeof(SOUNDS_AUDIO_FORMAT)) {
            status = STATUS_BUFFER_TOO_SMALL;
            break;
        }
        auto* fmt = (SOUNDS_AUDIO_FORMAT*)Irp->AssociatedIrp.SystemBuffer;
        fmt->SampleRate = SOUNDS_SAMPLE_RATE;
        fmt->Channels = SOUNDS_MIC_CHANNELS;
        fmt->BitsPerSample = SOUNDS_BITS_PER_SAMPLE;
        fmt->BytesPerSecond = SOUNDS_SAMPLE_RATE * SOUNDS_MIC_BYTES_PER_SAMPLE;
        info = sizeof(SOUNDS_AUDIO_FORMAT);
        status = STATUS_SUCCESS;
        break;
    }
    case IOCTL_SOUNDS_GET_STATS: {
        if (!g_RenderReady || sp->Parameters.DeviceIoControl.OutputBufferLength < sizeof(SOUNDS_STATS)) {
            status = g_RenderReady ? STATUS_BUFFER_TOO_SMALL : STATUS_DEVICE_NOT_READY;
            break;
        }
        SoundsRingGetStats(&g_RenderRing, (SOUNDS_STATS*)Irp->AssociatedIrp.SystemBuffer);
        info = sizeof(SOUNDS_STATS);
        status = STATUS_SUCCESS;
        break;
    }
    case IOCTL_SOUNDS_GET_MIC_STATS: {
        if (!g_MicReady || sp->Parameters.DeviceIoControl.OutputBufferLength < sizeof(SOUNDS_STATS)) {
            status = g_MicReady ? STATUS_BUFFER_TOO_SMALL : STATUS_DEVICE_NOT_READY;
            break;
        }
        SoundsRingGetStats(&g_MicRing, (SOUNDS_STATS*)Irp->AssociatedIrp.SystemBuffer);
        info = sizeof(SOUNDS_STATS);
        status = STATUS_SUCCESS;
        break;
    }
    case IOCTL_SOUNDS_READ_PCM: {
        if (!g_RenderReady || Irp->MdlAddress == NULL) {
            status = g_RenderReady ? STATUS_INVALID_PARAMETER : STATUS_DEVICE_NOT_READY;
            break;
        }
        PVOID out = MmGetSystemAddressForMdlSafe(
            Irp->MdlAddress, NormalPagePriority | MdlMappingNoExecute);
        if (out == NULL) {
            status = STATUS_INSUFFICIENT_RESOURCES;
            break;
        }
        info = SoundsRingRead(&g_RenderRing, out, sp->Parameters.DeviceIoControl.OutputBufferLength);
        status = STATUS_SUCCESS;
        break;
    }
    case IOCTL_SOUNDS_WRITE_MIC: {
        if (!g_MicReady || Irp->MdlAddress == NULL) {
            status = g_MicReady ? STATUS_INVALID_PARAMETER : STATUS_DEVICE_NOT_READY;
            break;
        }
        PVOID inBuf = MmGetSystemAddressForMdlSafe(
            Irp->MdlAddress, NormalPagePriority | MdlMappingNoExecute);
        if (inBuf == NULL) {
            status = STATUS_INSUFFICIENT_RESOURCES;
            break;
        }
        ULONG length = sp->Parameters.DeviceIoControl.InputBufferLength;
        SIZE_T written = SoundsRingWrite(&g_MicRing, inBuf, length);
        SoundsRingSetActive(&g_MicRing, TRUE);
        info = written;
        status = STATUS_SUCCESS;
        break;
    }
    default:
        break;
    }

    Irp->IoStatus.Status = status;
    Irp->IoStatus.Information = info;
    IoCompleteRequest(Irp, IO_NO_INCREMENT);
    return status;
}

NTSTATUS
SoundsHookCreateControl(
    _In_ PDRIVER_OBJECT DriverObject
    )
{
    UNICODE_STRING deviceName;
    NTSTATUS status;

    RtlInitUnicodeString(&deviceName, SOUNDS_DEVICE_NAME);
    RtlInitUnicodeString(&g_Symlink, SOUNDS_SYMLINK_NAME);

    status = IoCreateDevice(
        DriverObject,
        0,
        &deviceName,
        FILE_DEVICE_UNKNOWN,
        FILE_DEVICE_SECURE_OPEN,
        FALSE,
        &g_ControlDevice);
    if (!NT_SUCCESS(status)) {
        DbgPrint("SoundsPhone: IoCreateDevice failed 0x%08X\n", status);
        return status;
    }

    status = IoCreateSymbolicLink(&g_Symlink, &deviceName);
    if (!NT_SUCCESS(status)) {
        DbgPrint("SoundsPhone: IoCreateSymbolicLink failed 0x%08X\n", status);
        IoDeleteDevice(g_ControlDevice);
        g_ControlDevice = NULL;
        return status;
    }

    /* Chain PortCls dispatch — không ghi đè hoàn toàn */
    g_PrevCreate = DriverObject->MajorFunction[IRP_MJ_CREATE];
    g_PrevClose = DriverObject->MajorFunction[IRP_MJ_CLOSE];
    g_PrevDeviceControl = DriverObject->MajorFunction[IRP_MJ_DEVICE_CONTROL];
    DriverObject->MajorFunction[IRP_MJ_CREATE] = SoundsControlCreate;
    DriverObject->MajorFunction[IRP_MJ_CLOSE] = SoundsControlClose;
    DriverObject->MajorFunction[IRP_MJ_DEVICE_CONTROL] = SoundsControlIoctl;

    g_ControlDevice->Flags &= ~DO_DEVICE_INITIALIZING;
    g_ControlReady = TRUE;
    DbgPrint("SoundsPhone: control device ready\n");
    return STATUS_SUCCESS;
}

VOID
SoundsHookDeleteControl(VOID)
{
    if (g_ControlReady) {
        IoDeleteSymbolicLink(&g_Symlink);
        if (g_ControlDevice) {
            IoDeleteDevice(g_ControlDevice);
            g_ControlDevice = NULL;
        }
        g_ControlReady = FALSE;
    }
}
