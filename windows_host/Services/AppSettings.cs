using System.IO;
using System.Text.Json;

namespace SoundsHost.Services;

public sealed class AppSettings
{
    private static readonly string FilePath = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "SoundsHost",
        "settings.json");

    public bool StartWithWindows { get; set; } = true;
    public bool StartMinimized { get; set; } = true;
    public bool AutoConnect { get; set; } = true;
    public bool CloseToTray { get; set; } = true;

    public bool EnableSpeaker { get; set; } = true;
    public bool EnableMic { get; set; } = true;
    public bool EnableCamera { get; set; } = true;

    /// <summary>Mã ghép cặp cố định giữa các lần khởi động Host.</summary>
    public string PairCode { get; set; } = "";

    /// <summary>IP điện thoại đã liên kết lần trước (ưu tiên tự kết nối).</summary>
    public string LastPhoneIp { get; set; } = "";

    public string LastPhoneName { get; set; } = "";

    /// <summary>Ưu tiên điện thoại trên subnet USB tethering khi tự kết nối.</summary>
    public bool PreferUsb { get; set; } = true;

    public static AppSettings Load()
    {
        try
        {
            if (File.Exists(FilePath))
            {
                var json = File.ReadAllText(FilePath);
                return JsonSerializer.Deserialize<AppSettings>(json) ?? new AppSettings();
            }
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[AppSettings] Load lỗi: {ex.Message}");
        }
        return new AppSettings();
    }

    public void Save()
    {
        try
        {
            var dir = Path.GetDirectoryName(FilePath)!;
            Directory.CreateDirectory(dir);
            var json = JsonSerializer.Serialize(this, new JsonSerializerOptions { WriteIndented = true });
            File.WriteAllText(FilePath, json);
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[AppSettings] Save lỗi: {ex.Message}");
        }
    }
}
