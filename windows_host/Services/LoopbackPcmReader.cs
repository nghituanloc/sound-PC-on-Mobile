using System.Buffers;
using NAudio.CoreAudioApi;
using NAudio.Wave;
using Sounds.Protocol;

namespace SoundsHost.Services;

/// <summary>
/// WASAPI loopback → PCM16 48k stereo, hàng đợi ngắn (~40ms) để giảm độ trễ.
/// </summary>
public sealed class LoopbackPcmReader : IPcmSource
{
    private WasapiLoopbackCapture? _capture;
    private readonly object _lock = new();
    private byte[] _ring = new byte[SoundsProtocol.PcmBytesPerFrame * SoundsProtocol.MaxQueueFrames];
    private int _head;
    private int _tail;
    private int _count;
    private bool _usingVirtualDevice;

    public string Name => _usingVirtualDevice
        ? "Sounds Phone (WASAPI loopback)"
        : "Vòng lặp hệ thống (thử nghiệm)";

    public bool IsAvailable => _capture != null;

    public bool TryOpen()
    {
        Close();
        try
        {
            MMDevice? target = FindSoundsPhoneRenderDevice();
            if (target != null)
            {
                _capture = new WasapiLoopbackCapture(target);
                _usingVirtualDevice = true;
                Console.WriteLine($"[LoopbackPcmReader] Loopback trên: {target.FriendlyName}");
            }
            else
            {
                _capture = new WasapiLoopbackCapture();
                _usingVirtualDevice = false;
                Console.WriteLine("[LoopbackPcmReader] Không thấy Sounds Phone, dùng loopback mặc định (thử nghiệm)");
            }

            var wf = _capture.WaveFormat;
            Console.WriteLine($"[LoopbackPcmReader] Format nguồn: {wf.SampleRate} Hz, {wf.Channels} ch, {wf.Encoding}");

            _capture.DataAvailable += OnData;
            _capture.RecordingStopped += (_, e) =>
            {
                if (e.Exception != null)
                {
                    Console.Error.WriteLine($"[LoopbackPcmReader] Dừng ghi lỗi: {e.Exception.Message}");
                }
            };
            _capture.StartRecording();
            return true;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[LoopbackPcmReader] Mở thất bại: {ex.Message}");
            Close();
            return false;
        }
    }

    private static MMDevice? FindSoundsPhoneRenderDevice()
    {
        try
        {
            using var enumerator = new MMDeviceEnumerator();
            MMDevice? headphones = null;
            MMDevice? speakers = null;
            MMDevice? any = null;
            foreach (var device in enumerator.EnumerateAudioEndPoints(DataFlow.Render, DeviceState.Active))
            {
                if (!device.FriendlyName.Contains("Sounds Phone", StringComparison.OrdinalIgnoreCase))
                    continue;
                any ??= device;
                // Ưu tiên Speakers (loopback ổn định hơn Headphones trên SYSVAD)
                if (device.FriendlyName.Contains("Speaker", StringComparison.OrdinalIgnoreCase))
                    speakers ??= device;
                else if (device.FriendlyName.Contains("Headphone", StringComparison.OrdinalIgnoreCase))
                    headphones ??= device;
            }
            return speakers ?? headphones ?? any;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[LoopbackPcmReader] Liệt kê thiết bị lỗi: {ex.Message}");
        }
        return null;
    }

    private void OnData(object? sender, WaveInEventArgs e)
    {
        if (e.BytesRecorded <= 0 || _capture == null) return;
        var wave = _capture.WaveFormat;
        try
        {
            byte[] pcm48;
            if (wave.Encoding == WaveFormatEncoding.IeeeFloat)
            {
                pcm48 = FloatToPcm16Resampled(e.Buffer, e.BytesRecorded, wave.SampleRate, wave.Channels);
            }
            else
            {
                pcm48 = Pcm16Resampled(e.Buffer, e.BytesRecorded, wave.SampleRate, wave.Channels);
            }

            if (pcm48.Length == 0) return;

            lock (_lock)
            {
                WriteRing(pcm48);
                // Bỏ frame cũ nếu vượt MaxQueueFrames — giữ latency thấp
                var maxBytes = SoundsProtocol.PcmBytesPerFrame * SoundsProtocol.MaxQueueFrames;
                while (_count > maxBytes)
                {
                    var drop = Math.Min(_count - maxBytes, SoundsProtocol.PcmBytesPerFrame);
                    // căn theo frame
                    drop = drop - (drop % 4);
                    if (drop <= 0) break;
                    _head = (_head + drop) % _ring.Length;
                    _count -= drop;
                }
            }
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[LoopbackPcmReader] OnData lỗi: {ex.Message}");
        }
    }

    public int Read(byte[] buffer, int offset, int count)
    {
        lock (_lock)
        {
            var n = Math.Min(count, _count);
            // căn chẵn sample (4 bytes = 1 stereo frame)
            n -= n % 4;
            if (n <= 0) return 0;

            var first = Math.Min(n, _ring.Length - _head);
            Buffer.BlockCopy(_ring, _head, buffer, offset, first);
            if (n > first)
            {
                Buffer.BlockCopy(_ring, 0, buffer, offset + first, n - first);
            }
            _head = (_head + n) % _ring.Length;
            _count -= n;
            return n;
        }
    }

    private void WriteRing(byte[] data)
    {
        var need = data.Length;
        if (need > _ring.Length)
        {
            // chỉ giữ phần cuối vừa ring
            var start = need - _ring.Length;
            need = _ring.Length;
            data = data.AsSpan(start).ToArray();
        }

        // đảm bảo ring đủ lớn
        var maxBytes = SoundsProtocol.PcmBytesPerFrame * SoundsProtocol.MaxQueueFrames;
        if (_ring.Length < maxBytes)
        {
            _ring = new byte[maxBytes];
            _head = _tail = _count = 0;
        }

        var first = Math.Min(need, _ring.Length - _tail);
        Buffer.BlockCopy(data, 0, _ring, _tail, first);
        if (need > first)
        {
            Buffer.BlockCopy(data, first, _ring, 0, need - first);
        }
        _tail = (_tail + need) % _ring.Length;
        _count = Math.Min(_count + need, _ring.Length);
    }

    /// <summary>Float32 → PCM16 với soft-clip, resample tuyến tính nếu cần.</summary>
    private byte[] FloatToPcm16Resampled(byte[] src, int bytesRecorded, int sampleRate, int channels)
    {
        var srcFrames = bytesRecorded / (4 * Math.Max(channels, 1));
        if (srcFrames <= 0) return Array.Empty<byte>();

        if (sampleRate == SoundsProtocol.SampleRate)
        {
            var dst = ArrayPool<byte>.Shared.Rent(srcFrames * SoundsProtocol.Channels * 2);
            var len = srcFrames * SoundsProtocol.Channels * 2;
            var outIdx = 0;
            for (var i = 0; i < srcFrames; i++)
            {
                float fl = BitConverter.ToSingle(src, (i * channels) * 4);
                float fr = channels >= 2
                    ? BitConverter.ToSingle(src, (i * channels + 1) * 4)
                    : fl;
                WriteSoftPcm16(dst, ref outIdx, fl);
                WriteSoftPcm16(dst, ref outIdx, fr);
            }
            var result = new byte[len];
            Buffer.BlockCopy(dst, 0, result, 0, len);
            ArrayPool<byte>.Shared.Return(dst);
            return result;
        }

        return ResampleLinearFloat(src, srcFrames, sampleRate, channels);
    }

    private byte[] Pcm16Resampled(byte[] src, int bytesRecorded, int sampleRate, int channels)
    {
        var srcFrames = bytesRecorded / (2 * Math.Max(channels, 1));
        if (srcFrames <= 0) return Array.Empty<byte>();

        if (sampleRate == SoundsProtocol.SampleRate && channels == SoundsProtocol.Channels)
        {
            var copy = new byte[bytesRecorded];
            Buffer.BlockCopy(src, 0, copy, 0, bytesRecorded);
            return copy;
        }

        // Đưa về float rồi resample
        var floatBuf = new byte[srcFrames * channels * 4];
        for (var i = 0; i < srcFrames; i++)
        {
            for (var c = 0; c < channels; c++)
            {
                var s = BitConverter.ToInt16(src, (i * channels + c) * 2);
                BitConverter.TryWriteBytes(floatBuf.AsSpan((i * channels + c) * 4), s / 32768f);
            }
        }
        return ResampleLinearFloat(floatBuf, srcFrames, sampleRate, channels);
    }

    private byte[] ResampleLinearFloat(byte[] srcFloat, int srcFrames, int sampleRate, int channels)
    {
        var ratio = (double)SoundsProtocol.SampleRate / sampleRate;
        var dstFrames = (int)(srcFrames * ratio);
        if (dstFrames <= 0) return Array.Empty<byte>();

        var result = new byte[dstFrames * SoundsProtocol.Channels * 2];
        var outIdx = 0;

        for (var i = 0; i < dstFrames; i++)
        {
            var srcPos = i / ratio;
            var i0 = (int)srcPos;
            var i1 = Math.Min(i0 + 1, srcFrames - 1);
            var t = srcPos - i0;

            float l0 = BitConverter.ToSingle(srcFloat, (i0 * channels) * 4);
            float l1 = BitConverter.ToSingle(srcFloat, (i1 * channels) * 4);
            float r0 = channels >= 2
                ? BitConverter.ToSingle(srcFloat, (i0 * channels + 1) * 4)
                : l0;
            float r1 = channels >= 2
                ? BitConverter.ToSingle(srcFloat, (i1 * channels + 1) * 4)
                : l1;

            var l = (float)(l0 + (l1 - l0) * t);
            var r = (float)(r0 + (r1 - r0) * t);
            WriteSoftPcm16(result, ref outIdx, l);
            WriteSoftPcm16(result, ref outIdx, r);
        }

        return result;
    }

    private static void WriteSoftPcm16(byte[] dst, ref int offset, float sample)
    {
        // Soft-clip tanh-ish: giảm méo khi đỉnh
        var x = Math.Clamp(sample, -1.5f, 1.5f);
        if (x > 1f) x = 1f - (x - 1f) * 0.3f;
        else if (x < -1f) x = -1f - (x + 1f) * 0.3f;
        x = Math.Clamp(x, -1f, 1f);
        var s = (short)Math.Round(x * 32767.0);
        dst[offset++] = (byte)(s & 0xff);
        dst[offset++] = (byte)((s >> 8) & 0xff);
    }

    public void Close()
    {
        try
        {
            if (_capture != null)
            {
                _capture.DataAvailable -= OnData;
                if (_capture.CaptureState != CaptureState.Stopped)
                {
                    _capture.StopRecording();
                }
                _capture.Dispose();
            }
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[LoopbackPcmReader] Close lỗi: {ex.Message}");
        }
        _capture = null;
        lock (_lock)
        {
            _head = _tail = _count = 0;
        }
    }

    public void Dispose() => Close();
}
