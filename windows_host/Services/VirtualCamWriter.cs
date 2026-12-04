using System.IO;
using System.IO.MemoryMappedFiles;
using System.Windows.Media.Imaging;

namespace SoundsHost.Services;

/// <summary>
/// Ghi frame JPEG vào shared memory Local\SoundsPhoneCamFrames cho driver Sounds Phone Cam.
/// Đồng thời giữ frame mới nhất để preview UI.
/// </summary>
public sealed class VirtualCamWriter : IDisposable
{
    private const uint Magic = 0x4D414353; // SCAM
    private const int MaxFrame = 1280 * 720 * 3 / 2;
    private const int HeaderSize = 36;

    private MemoryMappedFile? _mmf;
    private MemoryMappedViewAccessor? _view;
    private EventWaitHandle? _readyEvent;
    private readonly object _lock = new();
    private byte[]? _lastJpeg;
    private int _lastW;
    private int _lastH;
    private uint _seq;
    private int _previewVersion;

    public bool IsAvailable { get; private set; }
    public string Status { get; private set; } = "Chưa mở shared memory cam";
    public event Action? FrameUpdated;
    /// <summary>Tăng mỗi lần có JPEG mới — UI chỉ vẽ khi version đổi.</summary>
    public int PreviewVersion => Volatile.Read(ref _previewVersion);

    public bool TryOpen()
    {
        Close();
        try
        {
            var capacity = HeaderSize + MaxFrame;
            _mmf = MemoryMappedFile.CreateOrOpen("Local\\SoundsPhoneCamFrames", capacity);
            _view = _mmf.CreateViewAccessor(0, capacity, MemoryMappedFileAccess.ReadWrite);
            try
            {
                _readyEvent = new EventWaitHandle(false, EventResetMode.AutoReset, "Local\\SoundsPhoneCamFrameReady");
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine($"[VirtualCamWriter] Event: {ex.Message}");
            }
            IsAvailable = true;
            Status = "Shared memory Sounds Phone Cam sẵn sàng";
            Console.WriteLine("[VirtualCamWriter] MMF mở OK");
            return true;
        }
        catch (Exception ex)
        {
            Status = $"Không mở MMF cam: {ex.Message}";
            Console.Error.WriteLine($"[VirtualCamWriter] {Status}");
            Close();
            return false;
        }
    }

    public void PushJpeg(byte[] jpeg, int width, int height)
    {
        lock (_lock)
        {
            _lastJpeg = jpeg;
            _lastW = width;
            _lastH = height;
        }
        Interlocked.Increment(ref _previewVersion);

        if (_view != null && jpeg.Length <= MaxFrame)
        {
            try
            {
                _view.Write(0, Magic);
                _view.Write(4, 1u); // version
                _view.Write(8, _seq++);
                _view.Write(12, (uint)width);
                _view.Write(16, (uint)height);
                _view.Write(20, 1u); // JPEG
                _view.Write(24, (uint)jpeg.Length);
                _view.Write(28, (uint)Environment.TickCount64);
                _view.Write(32, 0u);
                _view.WriteArray(HeaderSize, jpeg, 0, jpeg.Length);
                _readyEvent?.Set();
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine($"[VirtualCamWriter] Push lỗi: {ex.Message}");
            }
        }

        // Không block luồng TCP — UI tự poll / BeginInvoke.
        try { FrameUpdated?.Invoke(); }
        catch (Exception ex) { Console.Error.WriteLine($"[VirtualCamWriter] FrameUpdated: {ex.Message}"); }
    }

    public BitmapImage? TryGetPreviewBitmap()
    {
        byte[]? jpeg;
        lock (_lock)
        {
            jpeg = _lastJpeg;
            if (jpeg == null || jpeg.Length == 0) return null;
            // Copy để decode không giữ lock lâu và không đụng mảng đang bị ghi đè.
            jpeg = (byte[])jpeg.Clone();
        }
        try
        {
            var bmp = new BitmapImage();
            using var ms = new MemoryStream(jpeg);
            bmp.BeginInit();
            bmp.CacheOption = BitmapCacheOption.OnLoad;
            bmp.CreateOptions = BitmapCreateOptions.IgnoreColorProfile;
            bmp.StreamSource = ms;
            bmp.EndInit();
            bmp.Freeze();
            return bmp;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[VirtualCamWriter] Preview lỗi: {ex.Message}");
            return null;
        }
    }

    public void Close()
    {
        IsAvailable = false;
        _view?.Dispose();
        _view = null;
        _mmf?.Dispose();
        _mmf = null;
        _readyEvent?.Dispose();
        _readyEvent = null;
    }

    public void Dispose() => Close();
}
