/*++
  Sounds Phone — PortCls adapter entry.
  Builds with Windows Driver Kit (WDK). Exposes render endpoint "Sounds Phone"
  and mirrors PCM into the IOCTL ring buffer for windows_host.
--*/

#include "common.h"

static DRIVER_ADD_DEVICE SoundsAddDevice;
static DRIVER_UNLOAD SoundsUnload;
static NTSTATUS SoundsStartDevice(_In_ PDEVICE_OBJECT DeviceObject, _In_ PIRP Irp, _In_ PRESOURCELIST ResourceList);

static SOUNDS_ADAPTER g_SoundsAdapter;

/*
 * Topology / WaveRT miniport factories live in miniport_wave.c and miniport_topology.c.
 * Declared here for InstallSubdevice.
 */
NTSTATUS CreateSoundsTopologyMiniport(
    _Out_ PUNKNOWN* Unknown,
    _In_ REFCLSID ClassId,
    _In_opt_ PUNKNOWN UnknownOuter,
    _In_ POOL_TYPE PoolType);

NTSTATUS CreateSoundsWaveMiniport(
    _Out_ PUNKNOWN* Unknown,
    _In_ REFCLSID ClassId,
    _In_opt_ PUNKNOWN UnknownOuter,
    _In_ POOL_TYPE PoolType);

static NTSTATUS
SoundsInstallSubdevice(
    _In_ PDEVICE_OBJECT DeviceObject,
    _In_opt_ PWSTR Name,
    _In_ REFGUID PortClassId,
    _In_ REFGUID MiniportClassId,
    _In_ PFNCREATEINSTANCE MiniportCreate,
    _In_opt_ PUNKNOWN UnknownAdapter,
    _In_opt_ PRESOURCELIST ResourceList,
    _Out_opt_ PUNKNOWN* OutPortUnknown
    )
{
    NTSTATUS status;
    PUNKNOWN unknownMiniport = NULL;
    PUNKNOWN unknownPort = NULL;

    status = MiniportCreate(&unknownMiniport, MiniportClassId, NULL, NonPagedPoolNx);
    if (!NT_SUCCESS(status)) {
        DbgPrint("SoundsPhone: MiniportCreate failed 0x%08X\n", status);
        return status;
    }

    status = PcNewPort(&unknownPort, PortClassId);
    if (!NT_SUCCESS(status)) {
        unknownMiniport->lpVtbl->Release(unknownMiniport);
        DbgPrint("SoundsPhone: PcNewPort failed 0x%08X\n", status);
        return status;
    }

    PPORT port = NULL;
    status = unknownPort->lpVtbl->QueryInterface(unknownPort, &IID_IPort, (PVOID*)&port);
    if (!NT_SUCCESS(status)) {
        unknownPort->lpVtbl->Release(unknownPort);
        unknownMiniport->lpVtbl->Release(unknownMiniport);
        return status;
    }

    status = port->lpVtbl->Init(port, DeviceObject, PortClassId, UnknownAdapter, ResourceList);
    if (!NT_SUCCESS(status)) {
        port->lpVtbl->Release(port);
        unknownPort->lpVtbl->Release(unknownPort);
        unknownMiniport->lpVtbl->Release(unknownMiniport);
        DbgPrint("SoundsPhone: Port Init failed 0x%08X\n", status);
        return status;
    }

    status = port->lpVtbl->NewRegistryKey(port, NULL, NULL, 0, NULL, 0, NULL, NULL, NULL, NULL, NULL);
    /* NewRegistryKey optional for virtual — ignore failure */

    status = PcRegisterSubdevice(DeviceObject, Name, unknownPort);
    if (!NT_SUCCESS(status)) {
        DbgPrint("SoundsPhone: PcRegisterSubdevice failed 0x%08X\n", status);
    }

    if (NT_SUCCESS(status) && OutPortUnknown != NULL) {
        *OutPortUnknown = unknownPort;
        unknownPort->lpVtbl->AddRef(unknownPort);
    }

    port->lpVtbl->Release(port);
    unknownPort->lpVtbl->Release(unknownPort);
    unknownMiniport->lpVtbl->Release(unknownMiniport);
    return status;
}

static NTSTATUS
SoundsStartDevice(
    _In_ PDEVICE_OBJECT DeviceObject,
    _In_ PIRP Irp,
    _In_ PRESOURCELIST ResourceList
    )
{
    UNREFERENCED_PARAMETER(Irp);
    UNREFERENCED_PARAMETER(ResourceList);
    NTSTATUS status;

    DbgPrint("SoundsPhone: StartDevice\n");

    status = SoundsInstallSubdevice(
        DeviceObject,
        L"Topology",
        &CLSID_PortTopology,
        &CLSID_PortTopology,
        CreateSoundsTopologyMiniport,
        NULL,
        NULL,
        NULL);
    if (!NT_SUCCESS(status)) {
        return status;
    }

    status = SoundsInstallSubdevice(
        DeviceObject,
        L"Wave",
        &CLSID_PortWaveRT,
        &CLSID_PortWaveRT,
        CreateSoundsWaveMiniport,
        NULL,
        NULL,
        NULL);
    return status;
}

static NTSTATUS
SoundsAddDevice(
    _In_ PDRIVER_OBJECT DriverObject,
    _In_ PDEVICE_OBJECT PhysicalDeviceObject
    )
{
    UNREFERENCED_PARAMETER(DriverObject);
    return PcAddAdapterDevice(
        DriverObject,
        PhysicalDeviceObject,
        (PCPFNSTARTDEVICE)SoundsStartDevice,
        max(sizeof(SOUNDS_ADAPTER), PORT_CLASS_DEVICE_EXTENSION_SIZE),
        0);
}

static VOID
SoundsUnload(
    _In_ PDRIVER_OBJECT DriverObject
    )
{
    UNREFERENCED_PARAMETER(DriverObject);
    SoundsDeleteControlDevice(&g_SoundsAdapter);
    SoundsRingDestroy(&g_SoundsAdapter.Ring);
    DbgPrint("SoundsPhone: Unload\n");
}

NTSTATUS
DriverEntry(
    _In_ PDRIVER_OBJECT DriverObject,
    _In_ PUNICODE_STRING RegistryPath
    )
{
    NTSTATUS status;

    DbgPrint("SoundsPhone: DriverEntry\n");
    RtlZeroMemory(&g_SoundsAdapter, sizeof(g_SoundsAdapter));

    status = SoundsRingInit(&g_SoundsAdapter.Ring, SOUNDS_RING_BYTES);
    if (!NT_SUCCESS(status)) {
        DbgPrint("SoundsPhone: Ring init failed 0x%08X\n", status);
        return status;
    }

    status = SoundsCreateControlDevice(DriverObject, &g_SoundsAdapter);
    if (!NT_SUCCESS(status)) {
        SoundsRingDestroy(&g_SoundsAdapter.Ring);
        return status;
    }

    status = PcInitializeAdapterDriver(DriverObject, RegistryPath, SoundsAddDevice);
    if (!NT_SUCCESS(status)) {
        DbgPrint("SoundsPhone: PcInitializeAdapterDriver failed 0x%08X\n", status);
        SoundsDeleteControlDevice(&g_SoundsAdapter);
        SoundsRingDestroy(&g_SoundsAdapter.Ring);
        return status;
    }

    DriverObject->DriverUnload = SoundsUnload;
    return STATUS_SUCCESS;
}
