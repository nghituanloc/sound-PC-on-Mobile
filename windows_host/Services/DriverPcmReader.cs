using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
using Sounds.Protocol;

namespace SoundsHost.Services;

[StructLayout(LayoutKind.Sequential, Pack = 1)]
public struct SoundsAudioFormat
{
    public uint SampleRate;
    public ushort Channels;
    public ushort BitsPerSample;
    public uint BytesPerSecond;
}

[StructLayout(LayoutKind.Sequential, Pack = 1)]
public struct SoundsStats
{
    public ulong BytesWritten;
    public ulong BytesRead;
    public uint RingFillBytes;
    public uint RingCapacityBytes;
    public uint Underruns;
    public uint Overruns;
    public uint IsActive;
}

/// <summary>
/// Đọc PCM từ driver Sounds Phone qua DeviceIoControl.
/// </summary>
public sealed class DriverPcmReader : IPcmSource, IDisposable
{
    private const uint FileDeviceSounds = 0x8000;
    private const uint MethodOutDirect = 2;
    private const uint MethodBuffered = 0;
    private const uint FileReadAccess = 1;

    private static readonly uint IoctlGetFormat = CtlCode(FileDeviceSounds, 0x800, MethodBuffered, FileReadAccess);
    private static readonly uint IoctlReadPcm = CtlCode(FileDeviceSounds, 0x801, MethodOutDirect, FileReadAccess);
    private static readonly uint IoctlGetStats = CtlCode(FileDeviceSounds, 0x802, MethodBuffered, FileReadAccess);

    private SafeFileHandle? _handle;

    public string Name => "Sounds Phone (driver)";
    public bool IsAvailable => _handle is { IsInvalid: false, IsClosed: false };

    public bool TryOpen()
    {
        Close();
        _handle = CreateFile(
            @"\\.\SoundsPhone",
            0x80000000, // GENERIC_READ
            0,
            IntPtr.Zero,
            3, // OPEN_EXISTING
            0,
            IntPtr.Zero);

        if (_handle.IsInvalid)
        {
            var err = Marshal.GetLastWin32Error();
            Console.Error.WriteLine($"[DriverPcmReader] Không mở được \\\\.\\SoundsPhone, Win32={err}");
            _handle.Dispose();
            _handle = null;
            return false;
        }

        Console.WriteLine("[DriverPcmReader] Đã kết nối driver Sounds Phone");
        return true;
    }

    public bool TryGetFormat(out SoundsAudioFormat format)
    {
        format = default;
        if (!IsAvailable) return false;
        var size = Marshal.SizeOf<SoundsAudioFormat>();
        var buffer = Marshal.AllocHGlobal(size);
        try
        {
            if (!DeviceIoControl(_handle!, IoctlGetFormat, IntPtr.Zero, 0, buffer, (uint)size, out var returned, IntPtr.Zero))
            {
                Console.Error.WriteLine($"[DriverPcmReader] GET_FORMAT lỗi Win32={Marshal.GetLastWin32Error()}");
                return false;
            }
            format = Marshal.PtrToStructure<SoundsAudioFormat>(buffer);
            return returned >= size;
        }
        finally
        {
            Marshal.FreeHGlobal(buffer);
        }
    }

    public int Read(byte[] buffer, int offset, int count)
    {
        if (!IsAvailable || count <= 0) return 0;
        var pinned = GCHandle.Alloc(buffer, GCHandleType.Pinned);
        try
        {
            var ptr = IntPtr.Add(pinned.AddrOfPinnedObject(), offset);
            if (!DeviceIoControl(_handle!, IoctlReadPcm, IntPtr.Zero, 0, ptr, (uint)count, out var returned, IntPtr.Zero))
            {
                var err = Marshal.GetLastWin32Error();
                if (err != 0)
                {
                    Console.Error.WriteLine($"[DriverPcmReader] READ_PCM lỗi Win32={err}");
                }
                return 0;
            }
            return (int)returned;
        }
        finally
        {
            pinned.Free();
        }
    }

    public bool TryGetStats(out SoundsStats stats)
    {
        stats = default;
        if (!IsAvailable) return false;
        var size = Marshal.SizeOf<SoundsStats>();
        var buffer = Marshal.AllocHGlobal(size);
        try
        {
            if (!DeviceIoControl(_handle!, IoctlGetStats, IntPtr.Zero, 0, buffer, (uint)size, out _, IntPtr.Zero))
            {
                return false;
            }
            stats = Marshal.PtrToStructure<SoundsStats>(buffer);
            return true;
        }
        finally
        {
            Marshal.FreeHGlobal(buffer);
        }
    }

    public void Close()
    {
        _handle?.Dispose();
        _handle = null;
    }

    public void Dispose() => Close();

    private static uint CtlCode(uint deviceType, uint function, uint method, uint access) =>
        (deviceType << 16) | (access << 14) | (function << 2) | method;

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern SafeFileHandle CreateFile(
        string lpFileName,
        uint dwDesiredAccess,
        uint dwShareMode,
        IntPtr lpSecurityAttributes,
        uint dwCreationDisposition,
        uint dwFlagsAndAttributes,
        IntPtr hTemplateFile);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool DeviceIoControl(
        SafeFileHandle hDevice,
        uint dwIoControlCode,
        IntPtr lpInBuffer,
        uint nInBufferSize,
        IntPtr lpOutBuffer,
        uint nOutBufferSize,
        out uint lpBytesReturned,
        IntPtr lpOverlapped);
}

public interface IPcmSource : IDisposable
{
    string Name { get; }
    bool IsAvailable { get; }
    int Read(byte[] buffer, int offset, int count);
}
