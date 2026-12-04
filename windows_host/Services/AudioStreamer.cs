using System.Net;
using System.Net.Sockets;
using Sounds.Protocol;

namespace SoundsHost.Services;

public sealed class AudioStreamer : IDisposable
{
    private const int RingFrames = 16; // ~160ms

    private readonly OpusEncoderService _opus = new();
    private IPcmSource? _source;
    private UdpClient? _udp;
    private CancellationTokenSource? _cts;
    private Task? _task;
    private IPEndPoint? _target;
    private uint _seq;
    private readonly byte[] _ring = new byte[SoundsProtocol.PcmBytesPerFrame * RingFrames];
    private int _ringHead;
    private int _ringCount;
    private readonly object _ringLock = new();
    private readonly byte[] _frame = new byte[SoundsProtocol.PcmBytesPerFrame];
    private readonly byte[] _packet = new byte[SoundsProtocol.AudioHeaderSize + SoundsProtocol.PcmBytesPerFrame + 64];
    private readonly byte[] _opusOut = new byte[4000];
    private readonly short[] _pcmShorts = new short[SoundsProtocol.FrameSamples * SoundsProtocol.Channels];
    private SoundsCrypto? _crypto;

    public bool UseOpus { get; set; } = false;

    public bool IsStreaming { get; private set; }
    public long FramesSent { get; private set; }
    public string? SourceName => _source?.Name;
    public event Action<string>? StatusChanged;

    public void SetCrypto(SoundsCrypto crypto) => _crypto = crypto;

    public void Start(IPcmSource source, IPEndPoint target)
    {
        Stop();
        _source = source;
        _target = target;
        _udp = new UdpClient();
        try
        {
            _udp.Client.SendBufferSize = 512 * 1024;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[AudioStreamer] Cấu hình UDP: {ex.Message}");
        }

        _cts = new CancellationTokenSource();
        _seq = 0;
        lock (_ringLock)
        {
            _ringHead = 0;
            _ringCount = 0;
        }
        FramesSent = 0;
        IsStreaming = true;
        _task = Task.Factory.StartNew(
            () => Loop(_cts.Token),
            _cts.Token,
            TaskCreationOptions.LongRunning,
            TaskScheduler.Default);
        var mode = UseOpus ? "Opus" : "PCM";
        StatusChanged?.Invoke($"Đang phát tới {target} ({mode})");
        Console.WriteLine($"[AudioStreamer] Stream → {target}, codec={mode}");
    }

    private void Loop(CancellationToken ct)
    {
        Thread.CurrentThread.Name = "sounds-audio-tx";
        Thread.CurrentThread.Priority = ThreadPriority.Highest;
        var readBuf = new byte[SoundsProtocol.PcmBytesPerFrame * 4];

        while (!ct.IsCancellationRequested)
        {
            try
            {
                var read = _source!.Read(readBuf, 0, readBuf.Length);
                if (read > 0)
                {
                    PushRing(readBuf.AsSpan(0, read));
                }

                // Giữ ring ≤ ~80ms — tránh tích trễ rồi đơ sau vài giây
                if (_ringCount > SoundsProtocol.PcmBytesPerFrame * 8)
                {
                    var keep = SoundsProtocol.PcmBytesPerFrame * 4;
                    var dropFrames = (_ringCount - keep) / SoundsProtocol.PcmBytesPerFrame;
                    if (dropFrames > 0)
                    {
                        DropOldFrames(dropFrames);
                    }
                }

                var sent = 0;
                while (sent < 8 && TryPopFrame(_frame))
                {
                    SendFrame(_frame);
                    sent++;
                }

                if (sent == 0)
                {
                    Thread.Sleep(read > 0 ? 0 : 1);
                }
            }
            catch (OperationCanceledException)
            {
                break;
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine($"[AudioStreamer] Vòng lặp lỗi: {ex.Message}");
                StatusChanged?.Invoke($"Lỗi stream: {ex.Message}");
                Thread.Sleep(20);
            }
        }

        IsStreaming = false;
        StatusChanged?.Invoke("Đã dừng phát");
    }

    private void PushRing(ReadOnlySpan<byte> data)
    {
        lock (_ringLock)
        {
            var max = _ring.Length;
            var length = data.Length;
            // Nếu chunk lớn hơn ring, chỉ giữ phần cuối
            if (length > max)
            {
                data = data[^max..];
                length = max;
            }

            // Chừa chỗ: bỏ dữ liệu cũ theo block
            var need = length - (max - _ringCount);
            if (need > 0)
            {
                need += (SoundsProtocol.PcmBytesPerFrame - (need % SoundsProtocol.PcmBytesPerFrame))
                    % SoundsProtocol.PcmBytesPerFrame;
                need = Math.Min(need, _ringCount);
                _ringHead = (_ringHead + need) % max;
                _ringCount -= need;
            }

            var first = Math.Min(length, max - ((_ringHead + _ringCount) % max));
            // first tính theo đuôi trống liên tục
            var tail = (_ringHead + _ringCount) % max;
            first = Math.Min(length, max - tail);
            data[..first].CopyTo(_ring.AsSpan(tail));
            if (length > first)
            {
                data[first..].CopyTo(_ring.AsSpan(0));
            }
            _ringCount += length;
        }
    }

    private bool TryPopFrame(byte[] dest)
    {
        lock (_ringLock)
        {
            if (_ringCount < SoundsProtocol.PcmBytesPerFrame) return false;
            var first = Math.Min(SoundsProtocol.PcmBytesPerFrame, _ring.Length - _ringHead);
            Buffer.BlockCopy(_ring, _ringHead, dest, 0, first);
            if (SoundsProtocol.PcmBytesPerFrame > first)
            {
                Buffer.BlockCopy(_ring, 0, dest, first, SoundsProtocol.PcmBytesPerFrame - first);
            }
            _ringHead = (_ringHead + SoundsProtocol.PcmBytesPerFrame) % _ring.Length;
            _ringCount -= SoundsProtocol.PcmBytesPerFrame;
            return true;
        }
    }

    private void DropOldFrames(int frames)
    {
        lock (_ringLock)
        {
            var drop = frames * SoundsProtocol.PcmBytesPerFrame;
            drop = Math.Min(drop, _ringCount - (_ringCount % SoundsProtocol.PcmBytesPerFrame));
            if (drop <= 0) return;
            _ringHead = (_ringHead + drop) % _ring.Length;
            _ringCount -= drop;
        }
    }

    private void SendFrame(byte[] pcmFrame)
    {
        if (_target == null || _udp == null) return;

        byte[] plain = pcmFrame;
        byte flags = SoundsProtocol.FlagPcm;
        if (UseOpus)
        {
            for (var i = 0; i < _pcmShorts.Length; i++)
            {
                _pcmShorts[i] = BitConverter.ToInt16(pcmFrame, i * 2);
            }
            var opusLen = _opus.EncodeFrame(_pcmShorts, _opusOut);
            if (opusLen > 0)
            {
                plain = new byte[opusLen];
                Buffer.BlockCopy(_opusOut, 0, plain, 0, opusLen);
                flags = 0;
            }
        }

        var seq = _seq++;
        var payloadLen = plain.Length;
        BitConverter.TryWriteBytes(_packet.AsSpan(0, 4), SoundsProtocol.Magic);
        _packet[4] = SoundsProtocol.TypeAudio;
        _packet[5] = SoundsProtocol.Version;
        _packet[6] = flags;
        _packet[7] = 0;
        BitConverter.TryWriteBytes(_packet.AsSpan(8, 4), seq);
        BitConverter.TryWriteBytes(_packet.AsSpan(12, 4), (uint)Environment.TickCount64);
        BitConverter.TryWriteBytes(_packet.AsSpan(16, 2), (ushort)SoundsProtocol.Channels);
        BitConverter.TryWriteBytes(_packet.AsSpan(18, 2), (ushort)(SoundsProtocol.SampleRate / 100));
        BitConverter.TryWriteBytes(_packet.AsSpan(20, 2), (ushort)payloadLen);
        Buffer.BlockCopy(plain, 0, _packet, SoundsProtocol.AudioHeaderSize, payloadLen);

        try
        {
            _udp.Send(_packet, SoundsProtocol.AudioHeaderSize + payloadLen, _target);
            FramesSent++;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[AudioStreamer] Gửi UDP lỗi: {ex.Message}");
        }
    }

    public void Stop()
    {
        try { _cts?.Cancel(); } catch { /* ignore */ }
        try { _task?.Wait(800); } catch { /* ignore */ }
        _udp?.Dispose();
        _udp = null;
        _cts?.Dispose();
        _cts = null;
        _task = null;
        IsStreaming = false;
    }

    public void Dispose()
    {
        Stop();
        _opus.Dispose();
    }
}
