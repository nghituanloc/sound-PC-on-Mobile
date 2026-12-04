#include "common.h"

static PSOUNDS_ADAPTER g_Adapter = NULL;

PSOUNDS_ADAPTER
SoundsGetAdapter(VOID)
{
    return g_Adapter;
}

VOID
SoundsOnRenderPcm(
    _In_reads_bytes_(Length) const VOID* Data,
    _In_ SIZE_T Length,
    _In_ BOOLEAN Active
    )
{
    if (g_Adapter == NULL) {
        return;
    }
    SoundsRingSetActive(&g_Adapter->Ring, Active);
    if (Active && Data != NULL && Length > 0) {
        SoundsRingWrite(&g_Adapter->Ring, Data, Length);
    }
}

static NTSTATUS
SoundsControlDispatchCreate(
    _In_ PDEVICE_OBJECT DeviceObject,
    _Inout_ PIRP Irp
    )
{
    UNREFERENCED_PARAMETER(DeviceObject);
    Irp->IoStatus.Status = STATUS_SUCCESS;
    Irp->IoStatus.Information = 0;
    IoCompleteRequest(Irp, IO_NO_INCREMENT);
    return STATUS_SUCCESS;
}

static NTSTATUS
SoundsControlDispatchClose(
    _In_ PDEVICE_OBJECT DeviceObject,
    _Inout_ PIRP Irp
    )
{
    UNREFERENCED_PARAMETER(DeviceObject);
    Irp->IoStatus.Status = STATUS_SUCCESS;
    Irp->IoStatus.Information = 0;
    IoCompleteRequest(Irp, IO_NO_INCREMENT);
    return STATUS_SUCCESS;
}

static NTSTATUS
SoundsControlDispatchDeviceControl(
    _In_ PDEVICE_OBJECT DeviceObject,
    _Inout_ PIRP Irp
    )
{
    UNREFERENCED_PARAMETER(DeviceObject);
    PIO_STACK_LOCATION stack = IoGetCurrentIrpStackLocation(Irp);
    NTSTATUS status = STATUS_INVALID_DEVICE_REQUEST;
    ULONG_PTR info = 0;
    PSOUNDS_ADAPTER adapter = g_Adapter;

    if (adapter == NULL) {
        status = STATUS_DEVICE_NOT_READY;
        goto Done;
    }

    switch (stack->Parameters.DeviceIoControl.IoControlCode) {
    case IOCTL_SOUNDS_GET_FORMAT: {
        if (stack->Parameters.DeviceIoControl.OutputBufferLength < sizeof(SOUNDS_AUDIO_FORMAT)) {
            status = STATUS_BUFFER_TOO_SMALL;
            break;
        }
        PSOUNDS_AUDIO_FORMAT fmt = (PSOUNDS_AUDIO_FORMAT)Irp->AssociatedIrp.SystemBuffer;
        fmt->SampleRate = SOUNDS_SAMPLE_RATE;
        fmt->Channels = SOUNDS_CHANNELS;
        fmt->BitsPerSample = SOUNDS_BITS_PER_SAMPLE;
        fmt->BytesPerSecond = SOUNDS_SAMPLE_RATE * SOUNDS_BYTES_PER_SAMPLE;
        info = sizeof(SOUNDS_AUDIO_FORMAT);
        status = STATUS_SUCCESS;
        break;
    }
    case IOCTL_SOUNDS_GET_STATS: {
        if (stack->Parameters.DeviceIoControl.OutputBufferLength < sizeof(SOUNDS_STATS)) {
            status = STATUS_BUFFER_TOO_SMALL;
            break;
        }
        SoundsRingGetStats(&adapter->Ring, (PSOUNDS_STATS)Irp->AssociatedIrp.SystemBuffer);
        info = sizeof(SOUNDS_STATS);
        status = STATUS_SUCCESS;
        break;
    }
    case IOCTL_SOUNDS_READ_PCM: {
        if (Irp->MdlAddress == NULL) {
            status = STATUS_INVALID_PARAMETER;
            break;
        }
        PVOID out = MmGetSystemAddressForMdlSafe(Irp->MdlAddress, NormalPagePriority | MdlMappingNoExecute);
        if (out == NULL) {
            status = STATUS_INSUFFICIENT_RESOURCES;
            break;
        }
        ULONG length = stack->Parameters.DeviceIoControl.OutputBufferLength;
        SIZE_T read = SoundsRingRead(&adapter->Ring, out, length);
        info = read;
        status = STATUS_SUCCESS;
        break;
    }
    default:
        status = STATUS_INVALID_DEVICE_REQUEST;
        break;
    }

Done:
    Irp->IoStatus.Status = status;
    Irp->IoStatus.Information = info;
    IoCompleteRequest(Irp, IO_NO_INCREMENT);
    return status;
}

NTSTATUS
SoundsCreateControlDevice(
    _In_ PDRIVER_OBJECT DriverObject,
    _In_ PSOUNDS_ADAPTER Adapter
    )
{
    NTSTATUS status;
    UNICODE_STRING deviceName;
    UNICODE_STRING symlink;
    PDEVICE_OBJECT controlDevice = NULL;

    g_Adapter = Adapter;

    RtlInitUnicodeString(&deviceName, SOUNDS_DEVICE_NAME);
    RtlInitUnicodeString(&symlink, SOUNDS_SYMLINK_NAME);

    status = IoCreateDevice(
        DriverObject,
        0,
        &deviceName,
        FILE_DEVICE_UNKNOWN,
        FILE_DEVICE_SECURE_OPEN,
        FALSE,
        &controlDevice);
    if (!NT_SUCCESS(status)) {
        DbgPrint("SoundsPhone: IoCreateDevice failed 0x%08X\n", status);
        return status;
    }

    status = IoCreateSymbolicLink(&symlink, &deviceName);
    if (!NT_SUCCESS(status)) {
        DbgPrint("SoundsPhone: IoCreateSymbolicLink failed 0x%08X\n", status);
        IoDeleteDevice(controlDevice);
        return status;
    }

    DriverObject->MajorFunction[IRP_MJ_CREATE] = SoundsControlDispatchCreate;
    DriverObject->MajorFunction[IRP_MJ_CLOSE] = SoundsControlDispatchClose;
    DriverObject->MajorFunction[IRP_MJ_DEVICE_CONTROL] = SoundsControlDispatchDeviceControl;

    controlDevice->Flags |= DO_BUFFERED_IO;
    controlDevice->Flags &= ~DO_DEVICE_INITIALIZING;

    Adapter->ControlDevice = controlDevice;
    Adapter->ControlSymlink = symlink;
    Adapter->ControlCreated = TRUE;
    return STATUS_SUCCESS;
}

VOID
SoundsDeleteControlDevice(
    _In_ PSOUNDS_ADAPTER Adapter
    )
{
    if (Adapter->ControlCreated) {
        IoDeleteSymbolicLink(&Adapter->ControlSymlink);
        if (Adapter->ControlDevice != NULL) {
            IoDeleteDevice(Adapter->ControlDevice);
            Adapter->ControlDevice = NULL;
        }
        Adapter->ControlCreated = FALSE;
    }
    g_Adapter = NULL;
}
