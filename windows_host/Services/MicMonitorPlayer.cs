using NAudio.Wave;
using Sounds.Protocol;

namespace SoundsHost.Services;

/// <summary>
/// Phát thử PCM mic ra loa PC khi chưa có driver Sounds Phone Mic.
/// Không thay mic ảo cho Zoom/Teams — chỉ để nghe kiểm tra.
/// </summary>
public sealed class MicMonitorPlayer : IDisposable
{
    private readonly object _lock = new();
    private BufferedWaveProvider? _buffer;
    private WasapiOut? _out;
    private bool _started;

    public bool IsPlaying
    {
        get { lock (_lock) return _started; }
    }

    public string Status { get; private set; } = "Tắt";

    public void Start()
    {
        lock (_lock)
        {
            if (_started) return;
            try
            {
                var format = new WaveFormat(SoundsProtocol.SampleRate, 16, SoundsProtocol.MicChannels);
                _buffer = new BufferedWaveProvider(format)
                {
                    BufferDuration = TimeSpan.FromMilliseconds(200),
                    DiscardOnBufferOverflow = true
                };
                _out = new WasapiOut(NAudio.CoreAudioApi.AudioClientShareMode.Shared, 40);
                _out.Init(_buffer);
                _out.Play();
                _started = true;
                Status = "Nghe thử trên loa PC";
                Console.WriteLine("[MicMonitor] Đã bật phát thử mic");
            }
            catch (Exception ex)
            {
                Status = "Không mở loa nghe thử";
                Console.Error.WriteLine($"[MicMonitor] Start lỗi: {ex.Message}");
                StopUnlocked();
            }
        }
    }

    public void Write(byte[] pcm, int offset, int count)
    {
        lock (_lock)
        {
            if (!_started || _buffer == null || count <= 0) return;
            try
            {
                _buffer.AddSamples(pcm, offset, count);
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine($"[MicMonitor] Write lỗi: {ex.Message}");
            }
        }
    }

    public void Stop()
    {
        lock (_lock) StopUnlocked();
    }

    private void StopUnlocked()
    {
        _started = false;
        try { _out?.Stop(); } catch { /* ignore */ }
        try { _out?.Dispose(); } catch { /* ignore */ }
        _out = null;
        _buffer = null;
        Status = "Tắt";
    }

    public void Dispose() => Stop();
}
