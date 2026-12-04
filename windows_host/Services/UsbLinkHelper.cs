using System.Net;
using System.Net.NetworkInformation;

namespace SoundsHost.Services;

public sealed record UsbLinkInfo(string AdapterName, IPAddress Address, IPAddress? Mask);

/// <summary>
/// Nhận diện adapter USB tethering / RNDIS trên Windows để ưu tiên kết nối điện thoại.
/// </summary>
public static class UsbLinkHelper
{
    private static readonly string[] UsbHints =
    [
        "rndis",
        "remote ndis",
        "usb ethernet",
        "usb network",
        "usbnet",
        "linux usb ethernet",
        "samsung",
        "android",
        "oneplus",
        "xiaomi",
        "huawei",
        "realtek usb",
        "remote ndis based internet sharing"
    ];

    public static IReadOnlyList<UsbLinkInfo> GetUsbLinks()
    {
        var list = new List<UsbLinkInfo>();
        try
        {
            foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (ni.OperationalStatus != OperationalStatus.Up) continue;
                if (ni.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
                var desc = $"{ni.Name} {ni.Description}".ToLowerInvariant();
                if (!UsbHints.Any(h => desc.Contains(h))) continue;

                var props = ni.GetIPProperties();
                foreach (var ua in props.UnicastAddresses)
                {
                    if (ua.Address.AddressFamily != System.Net.Sockets.AddressFamily.InterNetwork)
                        continue;
                    if (IPAddress.IsLoopback(ua.Address)) continue;
                    var ip = ua.Address.ToString();
                    if (ip.StartsWith("169.254.", StringComparison.Ordinal)) continue;
                    list.Add(new UsbLinkInfo(ni.Description, ua.Address, ua.IPv4Mask));
                }
            }
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[UsbLink] Liệt kê NIC lỗi: {ex.Message}");
        }
        return list;
    }

    public static string StatusText()
    {
        var links = GetUsbLinks();
        if (links.Count == 0)
            return "USB: chưa kết nối";
        var ips = string.Join(", ", links.Select(l => l.Address));
        return $"USB: {ips}";
    }

    public static bool IsOnUsbSubnet(IPAddress phoneIp)
    {
        foreach (var link in GetUsbLinks())
        {
            if (SameSubnet(phoneIp, link.Address, link.Mask))
                return true;
        }
        return false;
    }

    public static bool SameSubnet(IPAddress a, IPAddress b, IPAddress? mask)
    {
        if (mask == null) return false;
        var aa = a.GetAddressBytes();
        var bb = b.GetAddressBytes();
        var mm = mask.GetAddressBytes();
        if (aa.Length != 4 || bb.Length != 4 || mm.Length != 4) return false;
        for (var i = 0; i < 4; i++)
        {
            if ((aa[i] & mm[i]) != (bb[i] & mm[i])) return false;
        }
        return true;
    }
}
