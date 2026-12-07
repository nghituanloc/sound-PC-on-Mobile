using System.Drawing;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;
using System.Windows.Threading;
using SoundsHost.Services;
using Forms = System.Windows.Forms;

namespace SoundsHost;

public partial class MainWindow : Window
{
    private readonly DiscoveryService _discovery = new();
    private readonly AudioStreamer _streamer = new();
    private readonly MicReceiver _mic = new();
    private readonly CameraReceiver _camera = new();
    private readonly PairingService _pairing = new();
    private readonly DriverPcmReader _driver = new();
    private readonly LoopbackPcmReader _loopback = new();
    private readonly float[] _micWave = new float[MicReceiver.WaveHistoryLength];
    private readonly System.Windows.Shapes.Rectangle[] _micBars =
        new System.Windows.Shapes.Rectangle[MicReceiver.WaveHistoryLength];
    private IPcmSource? _activeSource;
    private readonly DispatcherTimer _uiTimer;
    private readonly AppSettings _settings;
    private Forms.NotifyIcon? _tray;
    private Icon? _ownedTrayIcon;
    private bool _forceClose;
    private bool _suppressSettingsEvent;
    private PhoneEndpoint? _connectedPhone;
    private int _uiTick;
    private int _camPreviewQueued;
    private int _camPreviewShownVersion;

    public MainWindow()
    {
        InitializeComponent();
        _settings = AppSettings.Load();
        var restored = _pairing.RestoreOrKeep(_settings.PairCode);
        if (!string.Equals(_settings.PairCode, restored, StringComparison.Ordinal))
        {
            _settings.PairCode = restored;
            _settings.Save();
        }

        _streamer.SetCrypto(_pairing.Crypto);
        _mic.SetCrypto(_pairing.Crypto);
        _camera.SetCrypto(_pairing.Crypto);
        _discovery.SetCrypto(_pairing.Crypto);

        _streamer.StatusChanged += msg => Dispatcher.Invoke(() =>
        {
            StreamStatusText.Text = msg;
            UpdateTrayTip(msg);
        });
        _mic.StatusChanged += msg => Dispatcher.Invoke(() => MicStatusText.Text = FriendlyMicStatus(msg));
        _camera.StatusChanged += msg => Dispatcher.Invoke(() => CamStatusText.Text = FriendlyCamStatus(msg));
        // BeginInvoke + bỏ frame thừa: tránh Dispatcher.Invoke đồng bộ làm tắc TCP cam (~30s đơ).
        _camera.Writer.FrameUpdated += ScheduleCameraPreview;
        _discovery.PhonesChanged += () => Dispatcher.Invoke(OnPhonesChanged);
        _discovery.AuthFailed += ip => Dispatcher.Invoke(() =>
        {
            if (!_streamer.IsStreaming)
                StreamStatusText.Text = "Sai mã ghép cặp";
        });

        _uiTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(50) };
        _uiTimer.Tick += (_, _) =>
        {
            UpdateMicWaveUi();
            if (++_uiTick % 20 == 0)
            {
                _discovery.PruneStale(TimeSpan.FromSeconds(10));
                RefreshUsbStatus();
            }
        };
        _uiTimer.Start();

        Loaded += (_, _) =>
        {
            InitMicWaveBars();
            OnLoaded();
        };
    }

    private void InitMicWaveBars()
    {
        MicWaveCanvas.Children.Clear();
        for (var i = 0; i < _micBars.Length; i++)
        {
            var bar = new System.Windows.Shapes.Rectangle
            {
                Width = 4,
                RadiusX = 1,
                RadiusY = 1,
                Fill = new SolidColorBrush(System.Windows.Media.Color.FromRgb(0x3E, 0xBD, 0x93))
            };
            _micBars[i] = bar;
            MicWaveCanvas.Children.Add(bar);
        }
    }

    private void UpdateMicWaveUi()
    {
        if (!_settings.EnableMic || !_mic.IsRunning)
        {
            MicLevelText.Text = "";
            foreach (var bar in _micBars)
            {
                if (bar == null) continue;
                bar.Height = 2;
                Canvas.SetTop(bar, (MicWaveCanvas.ActualHeight > 0 ? MicWaveCanvas.ActualHeight : 36) - 2);
            }
            return;
        }

        _mic.CopyWaveHistory(_micWave);
        var peak = _mic.DisplayPeak;
        var w = MicWaveCanvas.ActualWidth;
        var h = MicWaveCanvas.ActualHeight;
        if (w <= 1 || h <= 1)
        {
            w = 400;
            h = 36;
        }

        var gap = 2.0;
        var barW = Math.Max(2.0, (w - gap * (_micBars.Length - 1)) / _micBars.Length);
        for (var i = 0; i < _micBars.Length; i++)
        {
            var bar = _micBars[i];
            if (bar == null) continue;
            var level = Math.Clamp(_micWave[i], 0f, 1f);
            var bh = Math.Max(2.0, level * (h - 2));
            bar.Width = barW;
            bar.Height = bh;
            Canvas.SetLeft(bar, i * (barW + gap));
            Canvas.SetTop(bar, h - bh);
            bar.Fill = level > 0.7f
                ? new SolidColorBrush(System.Windows.Media.Color.FromRgb(0xF0, 0xB4, 0x29))
                : level > 0.05f
                    ? new SolidColorBrush(System.Windows.Media.Color.FromRgb(0x3E, 0xBD, 0x93))
                    : new SolidColorBrush(System.Windows.Media.Color.FromRgb(0x33, 0x4E, 0x68));
        }

        MicLevelText.Text = peak < 0.02f
            ? (_mic.FramesReceived > 0 ? "Im" : "")
            : $"{(int)(peak * 100)}%";
    }

    private void OnLoaded()
    {
        ApplySettingsToUi();
        RefreshPairUi();
        ApplyWindowIcon();
        InitTray();
        AutostartHelper.SetEnabled(_settings.StartWithWindows);
        SyncHostCaps();

        try
        {
            OpenPcmSource();
            _discovery.Start();
            ApplyChannelServices();
            RefreshPhoneList();
            StreamStatusText.Text = "Đang tìm...";
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[MainWindow] Start lỗi: {ex}");
            System.Windows.MessageBox.Show($"Không khởi động được: {ex.Message}", "Sounds Host");
        }

        if (App.StartMinimized || _settings.StartMinimized)
        {
            HideToTray();
        }
    }

    private void ApplySettingsToUi()
    {
        _suppressSettingsEvent = true;
        StartWithWindowsCheck.IsChecked = _settings.StartWithWindows;
        StartMinimizedCheck.IsChecked = _settings.StartMinimized;
        AutoConnectCheck.IsChecked = _settings.AutoConnect;
        PreferUsbCheck.IsChecked = _settings.PreferUsb;
        CloseToTrayCheck.IsChecked = _settings.CloseToTray;
        EnableSpeakerCheck.IsChecked = _settings.EnableSpeaker;
        EnableMicCheck.IsChecked = _settings.EnableMic;
        EnableCameraCheck.IsChecked = _settings.EnableCamera;
        _suppressSettingsEvent = false;
        RefreshUsbStatus();
    }

    private void Settings_Changed(object sender, RoutedEventArgs e)
    {
        if (_suppressSettingsEvent) return;
        _settings.StartWithWindows = StartWithWindowsCheck.IsChecked == true;
        _settings.StartMinimized = StartMinimizedCheck.IsChecked == true;
        _settings.AutoConnect = AutoConnectCheck.IsChecked == true;
        _settings.PreferUsb = PreferUsbCheck.IsChecked == true;
        _settings.CloseToTray = CloseToTrayCheck.IsChecked == true;
        _settings.Save();
        AutostartHelper.SetEnabled(_settings.StartWithWindows);
        RefreshUsbStatus();
    }

    private void RefreshUsbStatus()
    {
        try
        {
            UsbStatusText.Text = UsbLinkHelper.StatusText();
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[MainWindow] USB status lỗi: {ex.Message}");
            UsbStatusText.Text = "USB: lỗi kiểm tra";
        }
    }

    private void Channel_Changed(object sender, RoutedEventArgs e)
    {
        if (_suppressSettingsEvent) return;
        _settings.EnableSpeaker = EnableSpeakerCheck.IsChecked == true;
        _settings.EnableMic = EnableMicCheck.IsChecked == true;
        _settings.EnableCamera = EnableCameraCheck.IsChecked == true;
        _settings.Save();
        SyncHostCaps();
        ApplyChannelServices();
        ChannelStatusText.Text = BuildChannelHint();
    }

    private string BuildChannelHint() => "";

    private static string FriendlyMicStatus(string raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return "Tắt";
        if (raw.Contains("chưa cài", StringComparison.OrdinalIgnoreCase) ||
            raw.Contains("Win32=", StringComparison.OrdinalIgnoreCase) ||
            raw.Contains("Không mở được", StringComparison.OrdinalIgnoreCase))
            return "Mic ảo chưa cài";
        if (raw.Contains("sẵn sàng", StringComparison.OrdinalIgnoreCase))
            return "Sẵn sàng";
        if (raw.Contains("đang nhận", StringComparison.OrdinalIgnoreCase))
            return "Đang nhận";
        if (raw.Contains("đã dừng", StringComparison.OrdinalIgnoreCase))
            return "Đã dừng";
        return raw.Length > 48 ? raw[..48] : raw;
    }

    private static string FriendlyCamStatus(string raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return "Tắt";
        if (raw.Contains("sẵn sàng", StringComparison.OrdinalIgnoreCase))
            return "Sẵn sàng";
        if (raw.Contains("kết nối", StringComparison.OrdinalIgnoreCase))
            return "Đã kết nối";
        if (raw.Contains("tắt", StringComparison.OrdinalIgnoreCase))
            return "Tắt";
        return raw.Length > 40 ? raw[..40] : raw;
    }

    private static string FriendlySourceStatus(string name)
    {
        if (string.IsNullOrWhiteSpace(name)) return "Chưa sẵn sàng";
        if (name.Contains("thử nghiệm", StringComparison.OrdinalIgnoreCase) ||
            name.Contains("hệ thống", StringComparison.OrdinalIgnoreCase))
            return "Vòng lặp hệ thống";
        if (name.Contains("Sounds Phone", StringComparison.OrdinalIgnoreCase))
            return "Sounds Phone";
        return name;
    }

    private void SyncHostCaps()
    {
        _discovery.SetHostCaps(_settings.EnableSpeaker, _settings.EnableMic, _settings.EnableCamera);
    }

    private void ApplyChannelServices()
    {
        if (_settings.EnableMic)
        {
            if (!_mic.IsRunning) _mic.Start();
            MicStatusText.Text = FriendlyMicStatus(_mic.DriverStatus);
        }
        else if (_mic.IsRunning)
        {
            _mic.Stop();
            MicStatusText.Text = "Tắt";
        }

        if (_settings.EnableCamera)
        {
            if (!_camera.IsRunning) _camera.Start();
        }
        else if (_camera.IsRunning)
        {
            _camera.Stop();
            CamStatusText.Text = "Tắt";
            CameraPreview.Source = null;
        }

        if (!_settings.EnableSpeaker && _streamer.IsStreaming)
        {
            _streamer.Stop();
            ConnectButton.IsEnabled = true;
            DisconnectButton.IsEnabled = false;
        }

        ChannelStatusText.Text = BuildChannelHint();
        MicStatusText.Text = _settings.EnableMic ? FriendlyMicStatus(_mic.DriverStatus) : "Tắt";
        CamStatusText.Text = _settings.EnableCamera ? FriendlyCamStatus(_camera.CamStatus) : "Tắt";
    }

    private void ScheduleCameraPreview()
    {
        if (Interlocked.Exchange(ref _camPreviewQueued, 1) != 0) return;
        Dispatcher.BeginInvoke(() =>
        {
            Interlocked.Exchange(ref _camPreviewQueued, 0);
            UpdateCameraPreview();
        }, DispatcherPriority.Background);
    }

    private void UpdateCameraPreview()
    {
        var ver = _camera.Writer.PreviewVersion;
        if (ver == _camPreviewShownVersion) return;
        _camPreviewShownVersion = ver;
        var bmp = _camera.Writer.TryGetPreviewBitmap();
        if (bmp != null) CameraPreview.Source = bmp;
    }

    private void InitTray()
    {
        try
        {
            _ownedTrayIcon = LoadAppIcon();
            _tray = new Forms.NotifyIcon
            {
                Text = "Sounds Host đang chạy nền",
                Visible = true,
                Icon = _ownedTrayIcon ?? SystemIcons.Application
            };
            _tray.DoubleClick += (_, _) => ShowFromTray();
            var menu = new Forms.ContextMenuStrip();
            menu.Items.Add("Mở Sounds Host", null, (_, _) => ShowFromTray());
            menu.Items.Add("Kết nối lại", null, (_, _) => Dispatcher.Invoke(TryAutoConnect));
            menu.Items.Add(new Forms.ToolStripSeparator());
            menu.Items.Add("Thoát", null, (_, _) => Dispatcher.Invoke(ExitApp));
            _tray.ContextMenuStrip = menu;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[MainWindow] InitTray lỗi: {ex.Message}");
        }
    }

    private void UpdateTrayTip(string text)
    {
        if (_tray == null) return;
        _tray.Text = text.Length > 60 ? text[..60] : (string.IsNullOrWhiteSpace(text) ? "Sounds Host" : text);
    }

    private static string? FindAppIconPath()
    {
        var candidates = new[]
        {
            System.IO.Path.Combine(AppContext.BaseDirectory, "Assets", "app.ico"),
            System.IO.Path.Combine(AppContext.BaseDirectory, "app.ico"),
        };
        foreach (var path in candidates)
        {
            if (File.Exists(path)) return path;
        }
        return null;
    }

    private static Icon? LoadAppIcon()
    {
        try
        {
            var path = FindAppIconPath();
            if (path == null) return null;
            return new Icon(path);
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[MainWindow] LoadAppIcon lỗi: {ex.Message}");
            return null;
        }
    }

    private void ApplyWindowIcon()
    {
        try
        {
            var path = FindAppIconPath();
            if (path == null) return;
            Icon = BitmapFrame.Create(new Uri(path, UriKind.Absolute));
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[MainWindow] ApplyWindowIcon lỗi: {ex.Message}");
        }
    }

    private void HideToTray()
    {
        ShowInTaskbar = false;
        Hide();
        if (_tray != null) _tray.Visible = true;
    }

    private void ShowFromTray()
    {
        Show();
        WindowState = WindowState.Normal;
        ShowInTaskbar = true;
        Activate();
    }

    private void Window_StateChanged(object sender, EventArgs e)
    {
        if (WindowState == WindowState.Minimized && _settings.CloseToTray) HideToTray();
    }

    private void Window_Closing(object sender, System.ComponentModel.CancelEventArgs e)
    {
        if (_forceClose) return;
        if (_settings.CloseToTray)
        {
            e.Cancel = true;
            HideToTray();
        }
        else
        {
            ShutdownServices();
            System.Windows.Application.Current.Shutdown();
        }
    }

    private void ExitApp()
    {
        _forceClose = true;
        ShutdownServices();
        System.Windows.Application.Current.Shutdown();
    }

    private void OpenPcmSource()
    {
        _activeSource?.Dispose();
        _activeSource = null;
        // Driver trước (có tín hiệu thật trên Speakers ảo). Host tự resample → 48 kHz.
        // Loopback SYSVAD thường im lặng nên chỉ dùng khi không mở được driver.
        if (_driver.TryOpen())
        {
            _activeSource = _driver;
            SourceStatusText.Text = FriendlySourceStatus(_driver.Name);
            return;
        }
        if (_loopback.TryOpen())
        {
            _activeSource = _loopback;
            SourceStatusText.Text = FriendlySourceStatus(_loopback.Name);
            return;
        }
        SourceStatusText.Text = "Chưa sẵn sàng";
    }

    private void OnPhonesChanged()
    {
        RefreshPhoneList();
        if (_settings.AutoConnect) TryAutoConnect();
    }

    private void RefreshPhoneList()
    {
        var selected = PhoneList.SelectedItem as PhoneEndpoint;
        PhoneList.ItemsSource = null;
        PhoneList.ItemsSource = _discovery.Phones;
        if (selected != null)
        {
            PhoneList.SelectedItem = _discovery.Phones.FirstOrDefault(p =>
                p.AudioEndPoint.Address.Equals(selected.AudioEndPoint.Address));
        }
        if (_discovery.Phones.Count == 0)
            StreamStatusText.Text = "Chưa thấy điện thoại";
        else if (!_streamer.IsStreaming)
            StreamStatusText.Text = $"{_discovery.Phones.Count} thiết bị";
    }

    private void TryAutoConnect()
    {
        if (_discovery.Phones.Count == 0) return;

        PhoneEndpoint? preferred = null;
        if (_settings.PreferUsb)
            preferred = _discovery.Phones.FirstOrDefault(p => p.IsUsbLink);
        if (preferred == null && !string.IsNullOrWhiteSpace(_settings.LastPhoneIp))
        {
            preferred = _discovery.Phones.FirstOrDefault(p =>
                p.AudioEndPoint.Address.ToString() == _settings.LastPhoneIp);
        }
        preferred ??= PhoneList.SelectedItem as PhoneEndpoint ?? _discovery.Phones[0];
        PhoneList.SelectedItem = preferred;

        // Đã stream đúng máy → không kết nối lại (tránh giật)
        if (_streamer.IsStreaming &&
            _connectedPhone != null &&
            _connectedPhone.AudioEndPoint.Address.Equals(preferred.AudioEndPoint.Address))
        {
            return;
        }

        ConnectButton_Click(this, new RoutedEventArgs());
    }

    private void RefreshPairUi()
    {
        PairCodeText.Text = _pairing.PairCode;
        try
        {
            PairQrImage.Source = _pairing.CreateQrBitmap();
            PairHintText.Text = $"Quét QR IP {_pairing.GetLocalIp()}";
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[MainWindow] QR lỗi: {ex.Message}");
            PairHintText.Text = "Nhập mã trên điện thoại";
        }
    }

    private void RegeneratePair_Click(object sender, RoutedEventArgs e)
    {
        _streamer.Stop();
        _connectedPhone = null;
        ConnectButton.IsEnabled = true;
        DisconnectButton.IsEnabled = false;
        _settings.PairCode = _pairing.Regenerate();
        _settings.Save();
        RefreshPairUi();
        StreamStatusText.Text = "Đã tạo mã mới";
        UpdateTrayTip("Mã ghép cặp mới");
    }

    private void PairCodeText_Click(object sender, System.Windows.Input.MouseButtonEventArgs e)
    {
        CopyPairCode();
    }

    private void CopyPairCode_Click(object sender, RoutedEventArgs e)
    {
        CopyPairCode();
    }

    private void CopyPairCode()
    {
        var code = _pairing.PairCode?.Trim() ?? "";
        if (string.IsNullOrEmpty(code) || code.Contains('·'))
        {
            StreamStatusText.Text = "Chưa có mã để sao chép";
            return;
        }

        try
        {
            System.Windows.Clipboard.SetText(code);
            StreamStatusText.Text = "Đã sao chép mã";
            Console.WriteLine($"[MainWindow] Đã sao chép mã ghép len={code.Length}");
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[MainWindow] Sao chép mã lỗi: {ex.Message}");
            StreamStatusText.Text = "Không sao chép được mã";
        }
    }

    private void RefreshButton_Click(object sender, RoutedEventArgs e)
    {
        OpenPcmSource();
        ApplyChannelServices();
        RefreshPhoneList();
    }

    private void ConnectButton_Click(object sender, RoutedEventArgs e)
    {
        if (PhoneList.SelectedItem is not PhoneEndpoint phone)
        {
            if (_discovery.Phones.Count >= 1)
            {
                phone = _discovery.Phones[0];
                PhoneList.SelectedItem = phone;
            }
            else
            {
                StreamStatusText.Text = "Chưa thấy điện thoại";
                return;
            }
        }

        _connectedPhone = phone;
        _settings.LastPhoneIp = phone.AudioEndPoint.Address.ToString();
        _settings.LastPhoneName = phone.Name;
        if (string.IsNullOrWhiteSpace(_settings.PairCode))
            _settings.PairCode = _pairing.PairCode;
        _settings.Save();
        ApplyChannelServices();

        if (_settings.EnableSpeaker)
        {
            if (_activeSource == null || !_activeSource.IsAvailable)
            {
                OpenPcmSource();
                if (_activeSource == null)
                {
                    if (IsVisible)
                        System.Windows.MessageBox.Show("Chưa có nguồn loa.", "Sounds Host");
                }
                else
                {
                    _streamer.Start(_activeSource, phone.AudioEndPoint);
                }
            }
            else if (!_streamer.IsStreaming)
            {
                _streamer.Start(_activeSource, phone.AudioEndPoint);
            }
        }

        ConnectButton.IsEnabled = false;
        DisconnectButton.IsEnabled = true;
        StreamStatusText.Text = $"Đã liên kết {phone.Name}";
        UpdateTrayTip($"Liên kết {phone.Name}");
    }

    private void DisconnectButton_Click(object sender, RoutedEventArgs e)
    {
        _streamer.Stop();
        _connectedPhone = null;
        ConnectButton.IsEnabled = true;
        DisconnectButton.IsEnabled = false;
        StreamStatusText.Text = "Đã ngắt";
        UpdateTrayTip("Sounds Host đang chạy nền");
    }

    private void ShutdownServices()
    {
        _uiTimer.Stop();
        _streamer.Dispose();
        _mic.Dispose();
        _camera.Dispose();
        _discovery.Dispose();
        _driver.Dispose();
        _loopback.Dispose();
        if (_tray != null)
        {
            _tray.Visible = false;
            _tray.Dispose();
            _tray = null;
        }
        _ownedTrayIcon?.Dispose();
        _ownedTrayIcon = null;
    }
}
