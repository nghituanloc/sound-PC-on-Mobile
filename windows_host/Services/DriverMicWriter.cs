using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
using Sounds.Protocol;

namespace SoundsHost.Services;

/// <summary>
/// Ghi PCM mic vào driver Sounds Phone Mic qua IOCTL_SOUNDS_WRITE_MIC.
/// </summary>
public sealed class DriverMicWriter : IDisposable
{
    private const uint FileDeviceSounds = 0x8000;
    private const uint MethodInDirect = 1;
    private const uint MethodBuffered = 0;
    private const uint FileWriteAccess = 2;
    private const uint FileReadAccess = 1;

    private static readonly uint IoctlGetMicFormat = CtlCode(FileDeviceSounds, 0x810, MethodBuffered, FileReadAccess);
    private static readonly uint IoctlWriteMic = CtlCode(FileDeviceSounds, 0x811, MethodInDirect, FileWriteAccess);

    private SafeFileHandle? _handle;

    public bool IsAvailable => _handle is { IsInvalid: false, IsClosed: false };
    public string Status { get; private set; } = "Chưa mở mic ảo";

    public bool TryOpen()
    {
        Close();
        _handle = CreateFile(
            @"\\.\SoundsPhone",
            0xC0000000, // GENERIC_READ | GENERIC_WRITE
            0,
            IntPtr.Zero,
            3,
            0,
            IntPtr.Zero);

        if (_handle.IsInvalid)
        {
            var err = Marshal.GetLastWin32Error();
            Status = $"Không mở được Sounds Phone Mic (Win32={err})";
            Console.Error.WriteLine($"[DriverMicWriter] {Status}");
            _handle.Dispose();
            _handle = null;
            return false;
        }

        Status = "Sounds Phone Mic sẵn sàng";
        Console.WriteLine("[DriverMicWriter] Đã mở IOCTL mic");
        return true;
    }

    public int Write(byte[] pcm, int offset, int count)
    {
        if (!IsAvailable || count <= 0) return 0;
        var pinned = GCHandle.Alloc(pcm, GCHandleType.Pinned);
        try
        {
            var ptr = IntPtr.Add(pinned.AddrOfPinnedObject(), offset);
            if (!DeviceIoControl(_handle!, IoctlWriteMic, ptr, (uint)count, IntPtr.Zero, 0, out var written, IntPtr.Zero))
            {
                var err = Marshal.GetLastWin32Error();
                if (err != 0)
                {
                    Console.Error.WriteLine($"[DriverMicWriter] WRITE_MIC lỗi Win32={err}");
                }
                return 0;
            }
            return (int)written;
        }
        finally
        {
            pinned.Free();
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
        string lpFileName, uint dwDesiredAccess, uint dwShareMode, IntPtr lpSecurityAttributes,
        uint dwCreationDisposition, uint dwFlagsAndAttributes, IntPtr hTemplateFile);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool DeviceIoControl(
        SafeFileHandle hDevice, uint dwIoControlCode,
        IntPtr lpInBuffer, uint nInBufferSize,
        IntPtr lpOutBuffer, uint nOutBufferSize,
        out uint lpBytesReturned, IntPtr lpOverlapped);
}
