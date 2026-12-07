using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
using NAudio.CoreAudioApi;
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
/// Đọc PCM từ driver Sounds Phone qua DeviceIoControl, resample về 48 kHz stereo.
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
    private int _sourceRate = SoundsProtocol.SampleRate;
    private int _sourceChannels = SoundsProtocol.Channels;
    private readonly List<byte> _pendingOut = new();
    private readonly List<byte> _pendingIn = new();
    private readonly byte[] _rawBuf = new byte[SoundsProtocol.PcmBytesPerFrame * 8];

    public string Name => _sourceRate == SoundsProtocol.SampleRate
        ? "Sounds Phone (driver)"
        : $"Sounds Phone (driver {_sourceRate}→48k)";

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

        DetectSourceFormat();
        Console.WriteLine($"[DriverPcmReader] Đã kết nối driver, nguồn {_sourceRate} Hz {_sourceChannels} ch");
        return true;
    }

    private void DetectSourceFormat()
    {
        _sourceRate = SoundsProtocol.SampleRate;
        _sourceChannels = SoundsProtocol.Channels;

        // 1) MixFormat của Speakers (Sounds Phone) — đúng rate Audio Engine đang dùng
        try
        {
            using var enumerator = new MMDeviceEnumerator();
            foreach (var device in enumerator.EnumerateAudioEndPoints(DataFlow.Render, DeviceState.Active))
            {
                var name = device.FriendlyName;
                if (!name.Contains("Sounds Phone", StringComparison.OrdinalIgnoreCase))
                    continue;
                if (!name.Contains("Speaker", StringComparison.OrdinalIgnoreCase))
                    continue;

                var mix = device.AudioClient?.MixFormat;
                if (mix != null && mix.SampleRate > 0)
                {
                    _sourceRate = mix.SampleRate;
                    _sourceChannels = Math.Max(1, mix.Channels);
                    Console.WriteLine($"[DriverPcmReader] MixFormat Speakers: {_sourceRate} Hz, {_sourceChannels} ch, {mix.Encoding}");
                    return;
                }
            }
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[DriverPcmReader] Đọc MixFormat lỗi: {ex.Message}");
        }

        // 2) IOCTL (driver thường hardcode 48k — chỉ dùng nếu MixFormat không có)
        if (TryGetFormat(out var fmt) && fmt.SampleRate >= 8000)
        {
            _sourceRate = (int)fmt.SampleRate;
            _sourceChannels = Math.Max(1, (int)fmt.Channels);
            Console.WriteLine($"[DriverPcmReader] GET_FORMAT: {_sourceRate} Hz, {_sourceChannels} ch");
        }
        else
        {
            // SYSVAD Speakers default engine thường 44100
            _sourceRate = 44100;
            _sourceChannels = 2;
            Console.WriteLine("[DriverPcmReader] Không đọc được format — giả định 44100 Hz stereo");
        }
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

        // Trả phần đã resample còn pending trước
        if (_pendingOut.Count > 0)
        {
            var n = Math.Min(count, _pendingOut.Count);
            n -= n % 4;
            if (n > 0)
            {
                _pendingOut.CopyTo(0, buffer, offset, n);
                _pendingOut.RemoveRange(0, n);
                return n;
            }
        }

        var rawWant = _rawBuf.Length;
        var pinned = GCHandle.Alloc(_rawBuf, GCHandleType.Pinned);
        int returned;
        try
        {
            if (!DeviceIoControl(_handle!, IoctlReadPcm, IntPtr.Zero, 0, pinned.AddrOfPinnedObject(), (uint)rawWant, out var ret, IntPtr.Zero))
            {
                var err = Marshal.GetLastWin32Error();
                if (err != 0)
                {
                    Console.Error.WriteLine($"[DriverPcmReader] READ_PCM lỗi Win32={err}");
                }
                return 0;
            }
            returned = (int)ret;
        }
        finally
        {
            pinned.Free();
        }

        if (returned <= 0) return 0;

        // Ghép pending input (căn frame nguồn)
        var frameBytes = 2 * Math.Max(1, _sourceChannels);
        if (_pendingIn.Count > 0)
        {
            _pendingIn.AddRange(_rawBuf.AsSpan(0, returned).ToArray());
            var total = _pendingIn.Count;
            var usable = total - (total % frameBytes);
            if (usable <= 0) return 0;
            var chunk = _pendingIn.GetRange(0, usable).ToArray();
            _pendingIn.RemoveRange(0, usable);
            EnqueueResampled(chunk, chunk.Length);
        }
        else
        {
            var usable = returned - (returned % frameBytes);
            if (usable <= 0)
            {
                _pendingIn.AddRange(_rawBuf.AsSpan(0, returned).ToArray());
                return 0;
            }
            if (usable < returned)
            {
                _pendingIn.AddRange(_rawBuf.AsSpan(usable, returned - usable).ToArray());
            }
            EnqueueResampled(_rawBuf, usable);
        }

        if (_pendingOut.Count == 0) return 0;
        var take = Math.Min(count, _pendingOut.Count);
        take -= take % 4;
        if (take <= 0) return 0;
        _pendingOut.CopyTo(0, buffer, offset, take);
        _pendingOut.RemoveRange(0, take);
        return take;
    }

    private void EnqueueResampled(byte[] src, int bytes)
    {
        byte[] converted;
        if (_sourceRate == SoundsProtocol.SampleRate && _sourceChannels == SoundsProtocol.Channels)
        {
            converted = new byte[bytes];
            Buffer.BlockCopy(src, 0, converted, 0, bytes);
            PcmResampler.ApplyGainInPlace(converted, bytes, 0.85f);
        }
        else
        {
            converted = PcmResampler.Pcm16To48kStereo(src, bytes, _sourceRate, _sourceChannels);
        }

        for (var i = 0; i < converted.Length; i++)
            _pendingOut.Add(converted[i]);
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
        _pendingOut.Clear();
        _pendingIn.Clear();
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
