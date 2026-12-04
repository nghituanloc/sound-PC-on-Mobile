using System.IO;
using System.Net;
using System.Net.Sockets;
using Sounds.Protocol;

namespace SoundsHost.Services;

public sealed class CameraReceiver : IDisposable
{
    private readonly VirtualCamWriter _cam = new();
    private TcpListener? _listener;
    private CancellationTokenSource? _cts;
    private Task? _task;
    private SoundsCrypto? _crypto;
    private TcpClient? _activeClient;
    private readonly object _clientLock = new();

    public bool IsRunning { get; private set; }
    public long FramesReceived { get; private set; }
    public string CamStatus => _cam.Status;
    public VirtualCamWriter Writer => _cam;
    public event Action<string>? StatusChanged;

    public void SetCrypto(SoundsCrypto crypto) => _crypto = crypto;

    public bool Start()
    {
        Stop();
        _cam.TryOpen();

        try
        {
            _listener = new TcpListener(IPAddress.Any, SoundsProtocol.CameraPort);
            _listener.Server.NoDelay = true;
            _listener.Start();
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[CameraReceiver] Listen {SoundsProtocol.CameraPort} lỗi: {ex.Message}");
            StatusChanged?.Invoke($"Camera: không mở cổng {SoundsProtocol.CameraPort}");
            return false;
        }

        _cts = new CancellationTokenSource();
        IsRunning = true;
        FramesReceived = 0;
        _task = Task.Run(() => AcceptLoopAsync(_cts.Token));
        StatusChanged?.Invoke($"Camera: lắng nghe TCP {SoundsProtocol.CameraPort}");
        Console.WriteLine($"[CameraReceiver] Start port={SoundsProtocol.CameraPort}");
        return true;
    }

    private async Task AcceptLoopAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try
            {
                var client = await _listener!.AcceptTcpClientAsync(ct);
                client.NoDelay = true;
                client.ReceiveBufferSize = 512 * 1024;
                client.SendBufferSize = 64 * 1024;
                Console.WriteLine($"[CameraReceiver] Client kết nối {client.Client.RemoteEndPoint}");
                StatusChanged?.Invoke("Camera: điện thoại đã kết nối");

                TcpClient? old;
                lock (_clientLock)
                {
                    old = _activeClient;
                    _activeClient = client;
                }
                try { old?.Close(); } catch { /* ignore */ }

                _ = Task.Run(() => HandleClientAsync(client, ct), ct);
            }
            catch (OperationCanceledException) { break; }
            catch (Exception ex)
            {
                if (!ct.IsCancellationRequested)
                {
                    Console.Error.WriteLine($"[CameraReceiver] Accept lỗi: {ex.Message}");
                    await Task.Delay(200, ct);
                }
            }
        }
        IsRunning = false;
        StatusChanged?.Invoke("Camera: đã dừng");
    }

    private async Task HandleClientAsync(TcpClient client, CancellationToken ct)
    {
        try
        {
            using (client)
            {
                var stream = client.GetStream();
                var header = new byte[SoundsProtocol.VideoHeaderSize];
                while (!ct.IsCancellationRequested && client.Connected)
                {
                    lock (_clientLock)
                    {
                        if (!ReferenceEquals(_activeClient, client))
                            break;
                    }

                    try
                    {
                        await ReadExactAsync(stream, header, ct);
                        if (BitConverter.ToUInt32(header, 0) != SoundsProtocol.Magic) break;
                        if (header[4] != SoundsProtocol.TypeVideoJpeg) continue;

                        var width = BitConverter.ToUInt16(header, 12);
                        var height = BitConverter.ToUInt16(header, 14);
                        var jpegLen = BitConverter.ToInt32(header, 16);
                        if (jpegLen <= 0 || jpegLen > 4_000_000) break;

                        var jpeg = new byte[jpegLen];
                        await ReadExactAsync(stream, jpeg, ct);
                        FramesReceived++;
                        // Chỉ giữ frame mới nhất cho preview/driver — tránh backlog UI.
                        _cam.PushJpeg(jpeg, width, height);
                    }
                    catch (OperationCanceledException) { break; }
                    catch (Exception ex)
                    {
                        Console.Error.WriteLine($"[CameraReceiver] Frame lỗi: {ex.Message}");
                        break;
                    }
                }
            }
        }
        finally
        {
            lock (_clientLock)
            {
                if (ReferenceEquals(_activeClient, client))
                    _activeClient = null;
            }
            StatusChanged?.Invoke("Camera: mất kết nối điện thoại");
        }
    }

    private static async Task ReadExactAsync(NetworkStream stream, byte[] buffer, CancellationToken ct)
    {
        var offset = 0;
        while (offset < buffer.Length)
        {
            var n = await stream.ReadAsync(buffer.AsMemory(offset, buffer.Length - offset), ct);
            if (n <= 0) throw new EndOfStreamException("TCP đóng");
            offset += n;
        }
    }

    public void Stop()
    {
        try { _cts?.Cancel(); } catch { /* ignore */ }
        lock (_clientLock)
        {
            try { _activeClient?.Close(); } catch { /* ignore */ }
            _activeClient = null;
        }
        try { _listener?.Stop(); } catch { /* ignore */ }
        try { _task?.Wait(500); } catch { /* ignore */ }
        _listener = null;
        _cts?.Dispose();
        _cts = null;
        _task = null;
        IsRunning = false;
        _cam.Close();
    }

    public void Dispose()
    {
        Stop();
        _cam.Dispose();
    }
}
