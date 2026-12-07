using System.Diagnostics;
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
/// Đọc PCM từ driver Sounds Phone. Tự đo sample rate thật (tránh 44.1↔48 sai → tiếng khác + catch-up).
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
    private bool _rateLocked;
    private long _measureBytes;
    private readonly Stopwatch _measureSw = new();
    private readonly List<byte> _pendingOut = new();
    private readonly List<byte> _pendingIn = new();
    private readonly byte[] _rawBuf = new byte[SoundsProtocol.PcmBytesPerFrame * 8];

    public string Name => !_rateLocked
        ? "Sounds Phone (driver, đo rate…)"
        : _sourceRate == SoundsProtocol.SampleRate
            ? "Sounds Phone (driver 48k)"
            : $"Sounds Phone (driver {_sourceRate}→48k)";

    public bool IsAvailable => _handle is { IsInvalid: false, IsClosed: false };

    public bool TryOpen()
    {
        Close();
        _handle = CreateFile(
            @"\\.\SoundsPhone",
            0x80000000,
            0,
            IntPtr.Zero,
            3,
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

        // Mặc định 48k (đúng protocol). Chỉ đổi sau khi đo throughput thật.
        _sourceRate = SoundsProtocol.SampleRate;
        _sourceChannels = SoundsProtocol.Channels;
        _rateLocked = false;
        _measureBytes = 0;
        _measureSw.Restart();

        var hint = PeekMixFormatHint();
        if (hint > 0)
            Console.WriteLine($"[DriverPcmReader] MixFormat gợi ý {hint} Hz — sẽ xác nhận bằng đo tốc độ");

        Console.WriteLine("[DriverPcmReader] Đã kết nối, tạm 48 kHz, đang đo rate thực tế…");
        return true;
    }

    private static int PeekMixFormatHint()
    {
        try
        {
            using var enumerator = new MMDeviceEnumerator();
            foreach (var device in enumerator.EnumerateAudioEndPoints(DataFlow.Render, DeviceState.Active))
            {
                var name = device.FriendlyName;
                if (!name.Contains("Sounds Phone", StringComparison.OrdinalIgnoreCase)) continue;
                if (!name.Contains("Speaker", StringComparison.OrdinalIgnoreCase)) continue;
                var mix = device.AudioClient?.MixFormat;
                if (mix != null && mix.SampleRate >= 8000)
                {
                    Console.WriteLine($"[DriverPcmReader] MixFormat: {mix.SampleRate} Hz, {mix.Channels} ch, {mix.Encoding}");
                    return mix.SampleRate;
                }
            }
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[DriverPcmReader] MixFormat lỗi: {ex.Message}");
        }
        return 0;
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
                return false;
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

        var pinned = GCHandle.Alloc(_rawBuf, GCHandleType.Pinned);
        int returned;
        try
        {
            if (!DeviceIoControl(_handle!, IoctlReadPcm, IntPtr.Zero, 0, pinned.AddrOfPinnedObject(), (uint)_rawBuf.Length, out var ret, IntPtr.Zero))
            {
                var err = Marshal.GetLastWin32Error();
                if (err != 0)
                    Console.Error.WriteLine($"[DriverPcmReader] READ_PCM lỗi Win32={err}");
                return 0;
            }
            returned = (int)ret;
        }
        finally
        {
            pinned.Free();
        }

        if (returned <= 0) return 0;

        // Đo rate thật ~0.8s đầu (khi có nhạc)
        if (!_rateLocked)
        {
            _measureBytes += returned;
            var ms = _measureSw.ElapsedMilliseconds;
            if (ms >= 800 && _measureBytes > 8000)
            {
                var bytesPerSec = _measureBytes * 1000.0 / ms;
                var measured = (int)Math.Round(bytesPerSec / (2.0 * _sourceChannels));
                var snapped = SnapRate(measured);
                _sourceRate = snapped;
                _rateLocked = true;
                Console.WriteLine($"[DriverPcmReader] Đo ~{measured} Hz → dùng {snapped} Hz (bytes={_measureBytes}, {ms}ms)");
            }
        }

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
                _pendingIn.AddRange(_rawBuf.AsSpan(usable, returned - usable).ToArray());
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

    private static int SnapRate(int measured)
    {
        // Các rate phổ biến; lệch đo ±6%
        int[] candidates = { 16000, 22050, 24000, 32000, 44100, 48000, 88200, 96000 };
        var best = 48000;
        var bestErr = int.MaxValue;
        foreach (var c in candidates)
        {
            var err = Math.Abs(measured - c);
            if (err < bestErr)
            {
                bestErr = err;
                best = c;
            }
        }
        // Nếu đo gần 48k hơn 44.1 dù MixFormat nói 44.1 → giữ 48k (tránh upsample假)
        if (best == 44100 && measured > 46000) return 48000;
        if (bestErr > best * 0.12) return 48000; // đo kém tin cậy
        return best;
    }

    private void EnqueueResampled(byte[] src, int bytes)
    {
        // Trong lúc đo rate: passthrough 48k giả định (không upsample) để khỏi flood phone
        if (!_rateLocked || (_sourceRate == SoundsProtocol.SampleRate && _sourceChannels == SoundsProtocol.Channels))
        {
            for (var i = 0; i < bytes; i++)
                _pendingOut.Add(src[i]);
            return;
        }

        var converted = PcmResampler.Pcm16To48kStereo(src, bytes, _sourceRate, _sourceChannels);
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
                return false;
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
        _rateLocked = false;
        _measureBytes = 0;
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
