using System.Net;
using System.Net.Sockets;
using System.Text;
using Sounds.Protocol;

namespace SoundsHost.Services;

public sealed class PhoneEndpoint
{
    public required string Name { get; init; }
    public required IPEndPoint AudioEndPoint { get; init; }
    public byte Caps { get; init; }
    public bool Authenticated { get; init; }
    public DateTime LastSeenUtc { get; set; }

    public bool HasSpeaker => (Caps & SoundsProtocol.CapSpeaker) != 0 || Caps == 0;
    public bool HasMic => (Caps & SoundsProtocol.CapMic) != 0;
    public bool HasCamera => (Caps & SoundsProtocol.CapCamera) != 0;

    public bool IsUsbLink => UsbLinkHelper.IsOnUsbSubnet(AudioEndPoint.Address);

    public override string ToString()
    {
        var parts = new List<string>();
        if (HasSpeaker) parts.Add("Loa");
        if (HasMic) parts.Add("Mic");
        if (HasCamera) parts.Add("Cam");
        var caps = parts.Count > 0 ? string.Join("+", parts) : "?";
        var auth = Authenticated ? "OK" : "?";
        var via = IsUsbLink ? " USB" : "";
        return $"{Name} [{caps}]{via} ({AudioEndPoint.Address}) {auth}";
    }
}

public sealed class DiscoveryService : IDisposable
{
    private UdpClient? _udp;
    private CancellationTokenSource? _cts;
    private Task? _loop;
    private readonly object _lock = new();
    private readonly Dictionary<string, PhoneEndpoint> _phones = new();
    private byte _hostCaps = SoundsProtocol.CapSpeaker | SoundsProtocol.CapMic | SoundsProtocol.CapCamera;
    private SoundsCrypto? _crypto;

    public event Action? PhonesChanged;
    public event Action<string>? AuthFailed;

    public void SetCrypto(SoundsCrypto crypto) => _crypto = crypto;

    public void SetHostCaps(bool speaker, bool mic, bool camera)
    {
        byte caps = 0;
        if (speaker) caps |= SoundsProtocol.CapSpeaker;
        if (mic) caps |= SoundsProtocol.CapMic;
        if (camera) caps |= SoundsProtocol.CapCamera;
        _hostCaps = caps;
    }

    public IReadOnlyList<PhoneEndpoint> Phones
    {
        get
        {
            lock (_lock)
            {
                // Một máy có cả USB + WiFi → chỉ giữ một endpoint (ưu tiên USB)
                return _phones.Values
                    .GroupBy(p => p.Name, StringComparer.OrdinalIgnoreCase)
                    .Select(PickPreferred)
                    .OrderBy(p => p.Name)
                    .ToList();
            }
        }
    }

    private static PhoneEndpoint PickPreferred(IGrouping<string, PhoneEndpoint> group)
    {
        var usb = group.Where(p => p.IsUsbLink).OrderByDescending(p => p.LastSeenUtc).FirstOrDefault();
        if (usb != null) return usb;
        return group.OrderByDescending(p => p.LastSeenUtc).First();
    }

    public void Start()
    {
        Stop();
        _cts = new CancellationTokenSource();
        _udp = new UdpClient(new IPEndPoint(IPAddress.Any, SoundsProtocol.DiscoveryPort))
        {
            EnableBroadcast = true
        };
        _udp.Client.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
        _loop = Task.Run(() => ListenAsync(_cts.Token));
        Console.WriteLine($"[Discovery] Lắng nghe UDP {SoundsProtocol.DiscoveryPort} (yêu cầu mã ghép cặp)");
    }

    private async Task ListenAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try
            {
                var result = await _udp!.ReceiveAsync(ct);
                HandlePacket(result.Buffer, result.RemoteEndPoint);
            }
            catch (OperationCanceledException) { break; }
            catch (Exception ex)
            {
                Console.Error.WriteLine($"[Discovery] Nhận gói lỗi: {ex.Message}");
                await Task.Delay(200, ct);
            }
        }
    }

    private void HandlePacket(byte[] buffer, IPEndPoint remote)
    {
        if (buffer.Length < SoundsProtocol.DiscoveryHeaderSize) return;
        if (BitConverter.ToUInt32(buffer, 0) != SoundsProtocol.Magic) return;
        var type = buffer[4];
        var version = buffer[5];
        if (version < 1 || version > SoundsProtocol.Version) return;

        if (type == SoundsProtocol.TypeHello)
        {
            if (buffer.Length < 16) return;
            var audioPort = BitConverter.ToUInt16(buffer, 6);
            var nameLen = BitConverter.ToUInt16(buffer, 8);
            var caps = buffer[10];
            if (buffer.Length < 16 + nameLen) return;
            var name = Encoding.UTF8.GetString(buffer, 16, nameLen);
            if (string.IsNullOrWhiteSpace(name)) name = remote.Address.ToString();
            if (audioPort == 0) audioPort = SoundsProtocol.DefaultAudioPort;

            var authOk = false;
            if (version >= 3 && _crypto != null)
            {
                var authOffset = 16 + nameLen;
                if (buffer.Length >= authOffset + SoundsProtocol.AuthTokenLength)
                {
                    authOk = _crypto.VerifyAuthToken(
                        buffer.AsSpan(authOffset, SoundsProtocol.AuthTokenLength));
                }
                if (!authOk)
                {
                    Console.Error.WriteLine(
                        $"[Discovery] Từ chối {remote.Address} ({name}): sai mã ghép cặp");
                    AuthFailed?.Invoke(remote.Address.ToString());
                    return;
                }
            }
            else if (version < 3)
            {
                Console.Error.WriteLine($"[Discovery] Từ chối {remote.Address}: app quá cũ (cần v3 + mã)");
                AuthFailed?.Invoke(remote.Address.ToString());
                return;
            }

            var key = remote.Address.ToString();
            var endpoint = new PhoneEndpoint
            {
                Name = name,
                AudioEndPoint = new IPEndPoint(remote.Address, audioPort),
                Caps = caps,
                Authenticated = authOk,
                LastSeenUtc = DateTime.UtcNow
            };

            var changed = false;
            lock (_lock)
            {
                if (!_phones.TryGetValue(key, out var old) ||
                    old.Name != endpoint.Name ||
                    old.Caps != endpoint.Caps ||
                    old.AudioEndPoint.Port != endpoint.AudioEndPoint.Port)
                {
                    changed = true;
                    Console.WriteLine($"[Discovery] HELLO OK từ {endpoint}");
                }
                _phones[key] = endpoint;
            }

            SendAck(remote);
            if (changed) PhonesChanged?.Invoke();
        }
        else if (type == SoundsProtocol.TypeBye)
        {
            lock (_lock)
            {
                var remove = _phones.Where(kv => Equals(kv.Value.AudioEndPoint.Address, remote.Address))
                    .Select(kv => kv.Key).ToList();
                foreach (var k in remove) _phones.Remove(k);
            }
            PhonesChanged?.Invoke();
        }
    }

    private void SendAck(IPEndPoint remote)
    {
        try
        {
            var hostName = Environment.MachineName;
            var nameBytes = Encoding.UTF8.GetBytes(hostName);
            var packet = new byte[10 + nameBytes.Length + SoundsProtocol.AuthTokenLength];
            BitConverter.TryWriteBytes(packet.AsSpan(0, 4), SoundsProtocol.Magic);
            packet[4] = SoundsProtocol.TypeAck;
            packet[5] = SoundsProtocol.Version;
            packet[6] = _hostCaps;
            packet[7] = 0;
            BitConverter.TryWriteBytes(packet.AsSpan(8, 2), (ushort)nameBytes.Length);
            Buffer.BlockCopy(nameBytes, 0, packet, 10, nameBytes.Length);
            if (_crypto != null)
            {
                var token = _crypto.ComputeAuthToken();
                Buffer.BlockCopy(token, 0, packet, 10 + nameBytes.Length, token.Length);
            }
            _udp?.Send(packet, packet.Length, new IPEndPoint(remote.Address, SoundsProtocol.DiscoveryPort));
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[Discovery] Gửi ACK lỗi: {ex.Message}");
        }
    }

    public void PruneStale(TimeSpan maxAge)
    {
        var now = DateTime.UtcNow;
        lock (_lock)
        {
            var stale = _phones.Where(kv => now - kv.Value.LastSeenUtc > maxAge).Select(kv => kv.Key).ToList();
            foreach (var k in stale) _phones.Remove(k);
            if (stale.Count > 0) PhonesChanged?.Invoke();
        }
    }

    public void Stop()
    {
        try { _cts?.Cancel(); } catch { /* ignore */ }
        try { _udp?.Close(); } catch { /* ignore */ }
        _udp?.Dispose();
        _udp = null;
        _cts?.Dispose();
        _cts = null;
    }

    public void Dispose() => Stop();
}
