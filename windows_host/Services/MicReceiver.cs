using System.Net;
using System.Net.Sockets;
using Sounds.Protocol;

namespace SoundsHost.Services;

public sealed class MicReceiver : IDisposable
{
    public const int WaveHistoryLength = 48;

    private readonly DriverMicWriter _writer = new();
    private readonly MicMonitorPlayer _monitor = new();
    private readonly object _levelLock = new();
    private readonly float[] _waveHistory = new float[WaveHistoryLength];
    private int _waveIndex;
    private float _displayPeak;
    private UdpClient? _udp;
    private CancellationTokenSource? _cts;
    private Task? _task;
    private uint _expectedSeq = uint.MaxValue;
    private SoundsCrypto? _crypto;

    public bool IsRunning { get; private set; }
    public long FramesReceived { get; private set; }
    public long FramesWritten { get; private set; }
    public bool DriverAvailable => _writer.IsAvailable;
    public string DriverStatus =>
        _writer.IsAvailable
            ? _writer.Status
            : "Mic ảo chưa cài (vẫn nhận sóng kiểm tra)";
    /// <summary>Mức đỉnh hiển thị 0..1 (có decay).</summary>
    public float DisplayPeak
    {
        get { lock (_levelLock) return _displayPeak; }
    }
    public event Action<string>? StatusChanged;

    public void SetCrypto(SoundsCrypto crypto) => _crypto = crypto;

    public bool Start()
    {
        Stop();
        _writer.TryOpen(); // có thể fail nếu chưa cài driver; vẫn nhận + nghe thử

        try
        {
            _udp = new UdpClient(SoundsProtocol.MicPort);
            _udp.Client.ReceiveBufferSize = 256 * 1024;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[MicReceiver] Bind UDP {SoundsProtocol.MicPort} lỗi: {ex.Message}");
            StatusChanged?.Invoke($"Mic: không mở cổng {SoundsProtocol.MicPort}");
            return false;
        }

        // Không phát thử ra loa PC: loopback sẽ bắt lại → vòng phản hồi → trễ/đơ sau vài giây.
        // Chỉ hiện sóng mic; Zoom/Teams cần driver Sounds Phone Mic.

        _cts = new CancellationTokenSource();
        IsRunning = true;
        FramesReceived = 0;
        FramesWritten = 0;
        _expectedSeq = uint.MaxValue;
        ResetLevels();
        _task = Task.Run(() => LoopAsync(_cts.Token));
        StatusChanged?.Invoke(DriverStatus);
        Console.WriteLine($"[MicReceiver] Start port={SoundsProtocol.MicPort} driver={_writer.IsAvailable}");
        return true;
    }

    private async Task LoopAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try
            {
                var result = await _udp!.ReceiveAsync(ct);
                var buf = result.Buffer;
                if (buf.Length < SoundsProtocol.AudioHeaderSize) continue;
                if (BitConverter.ToUInt32(buf, 0) != SoundsProtocol.Magic) continue;
                if (buf[4] != SoundsProtocol.TypeMic) continue;

                var flags = buf[6];
                var seq = BitConverter.ToUInt32(buf, 8);
                var payloadLen = BitConverter.ToUInt16(buf, 20);
                if (buf.Length < SoundsProtocol.AudioHeaderSize + payloadLen) continue;

                if (_expectedSeq != uint.MaxValue && seq > _expectedSeq + 1)
                {
                    // mất gói — bỏ qua, tiếp tục
                }
                _expectedSeq = seq;
                FramesReceived++;

                byte[]? pcm = null;
                int pcmOffset = 0;
                int pcmLen = 0;
                if ((flags & SoundsProtocol.FlagEncrypted) != 0)
                {
                    if (_crypto == null) continue;
                    pcm = _crypto.Decrypt(
                        seq,
                        SoundsProtocol.TypeMic,
                        buf.AsSpan(SoundsProtocol.AudioHeaderSize, payloadLen));
                    if (pcm == null) continue;
                    pcmLen = pcm.Length;
                }
                else
                {
                    pcm = buf;
                    pcmOffset = SoundsProtocol.AudioHeaderSize;
                    pcmLen = payloadLen;
                }

                UpdateLevel(pcm, pcmOffset, pcmLen);

                if (_writer.IsAvailable)
                {
                    var n = _writer.Write(pcm, pcmOffset, pcmLen);
                    if (n > 0) FramesWritten++;
                }
            }
            catch (OperationCanceledException) { break; }
            catch (Exception ex)
            {
                if (!ct.IsCancellationRequested)
                {
                    Console.Error.WriteLine($"[MicReceiver] Lỗi: {ex.Message}");
                    await Task.Delay(50, ct);
                }
            }
        }
        IsRunning = false;
        StatusChanged?.Invoke("Mic: đã dừng");
    }

    private void UpdateLevel(byte[] pcm, int offset, int length)
    {
        if (length < 2) return;
        var samples = length / 2;
        float peak = 0f;
        for (var i = 0; i < samples; i++)
        {
            var sample = BitConverter.ToInt16(pcm, offset + i * 2);
            var abs = Math.Abs(sample / 32768f);
            if (abs > peak) peak = abs;
        }

        lock (_levelLock)
        {
            _waveHistory[_waveIndex] = peak;
            _waveIndex = (_waveIndex + 1) % WaveHistoryLength;
            // Decay chậm để thanh mức dễ nhìn khi nói
            _displayPeak = Math.Max(peak, _displayPeak * 0.82f);
        }
    }

    public void CopyWaveHistory(float[] dest)
    {
        if (dest.Length < WaveHistoryLength) return;
        lock (_levelLock)
        {
            for (var i = 0; i < WaveHistoryLength; i++)
            {
                var src = (_waveIndex + i) % WaveHistoryLength;
                dest[i] = _waveHistory[src];
            }
            // Decay khi không có gói mới
            _displayPeak *= 0.9f;
            if (_displayPeak < 0.01f) _displayPeak = 0f;
        }
    }

    private void ResetLevels()
    {
        lock (_levelLock)
        {
            Array.Clear(_waveHistory);
            _waveIndex = 0;
            _displayPeak = 0f;
        }
    }

    public void Stop()
    {
        try { _cts?.Cancel(); } catch { /* ignore */ }
        try { _task?.Wait(500); } catch { /* ignore */ }
        _udp?.Dispose();
        _udp = null;
        _cts?.Dispose();
        _cts = null;
        _task = null;
        IsRunning = false;
        ResetLevels();
        _monitor.Stop();
        _writer.Close();
    }

    public void Dispose()
    {
        Stop();
        _monitor.Dispose();
        _writer.Dispose();
    }
}
