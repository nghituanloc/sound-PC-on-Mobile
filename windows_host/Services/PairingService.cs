using System.IO;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Windows.Media.Imaging;
using QRCoder;
using Sounds.Protocol;

namespace SoundsHost.Services;

public sealed class PairingService
{
    private readonly SoundsCrypto _crypto = new();
    private string _pairCode = SoundsCrypto.GeneratePairCode();

    public SoundsCrypto Crypto => _crypto;
    public string PairCode => _pairCode;

    public PairingService()
    {
        _crypto.SetPairCode(_pairCode);
    }

    /// <summary>Khôi phục mã đã lưu; nếu trống/không hợp lệ thì giữ mã hiện tại.</summary>
    public string RestoreOrKeep(string? savedCode)
    {
        var normalized = SoundsCrypto.NormalizeCode(savedCode ?? "");
        if (normalized.Length >= SoundsProtocol.PairCodeLength)
        {
            _pairCode = normalized;
            _crypto.SetPairCode(_pairCode);
            Console.WriteLine($"[Pairing] Khôi phục mã đã lưu: {_pairCode}");
        }
        else
        {
            _crypto.SetPairCode(_pairCode);
            Console.WriteLine($"[Pairing] Chưa có mã lưu, dùng: {_pairCode}");
        }
        return _pairCode;
    }

    public string Regenerate()
    {
        _pairCode = SoundsCrypto.GeneratePairCode();
        _crypto.SetPairCode(_pairCode);
        Console.WriteLine($"[Pairing] Mã mới: {_pairCode}");
        return _pairCode;
    }

    public string GetLocalIp()
    {
        try
        {
            foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (ni.OperationalStatus != OperationalStatus.Up) continue;
                if (ni.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
                foreach (var ua in ni.GetIPProperties().UnicastAddresses)
                {
                    if (ua.Address.AddressFamily != AddressFamily.InterNetwork) continue;
                    if (IPAddress.IsLoopback(ua.Address)) continue;
                    var ip = ua.Address.ToString();
                    // Bỏ APIPA 169.254.x.x (không dùng được trên LAN)
                    if (ip.StartsWith("169.254.", StringComparison.Ordinal)) continue;
                    return ip;
                }
            }
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[Pairing] Lấy IP lỗi: {ex.Message}");
        }
        return "127.0.0.1";
    }

    public string GetPairUri() =>
        SoundsProtocol.BuildPairUri(_pairCode, GetLocalIp());

    public BitmapImage CreateQrBitmap(int pixelsPerModule = 6)
    {
        var uri = GetPairUri();
        using var generator = new QRCodeGenerator();
        using var data = generator.CreateQrCode(uri, QRCodeGenerator.ECCLevel.Q);
        var qr = new PngByteQRCode(data);
        var png = qr.GetGraphic(pixelsPerModule);
        var bmp = new BitmapImage();
        using var ms = new MemoryStream(png);
        bmp.BeginInit();
        bmp.CacheOption = BitmapCacheOption.OnLoad;
        bmp.StreamSource = ms;
        bmp.EndInit();
        bmp.Freeze();
        return bmp;
    }
}
