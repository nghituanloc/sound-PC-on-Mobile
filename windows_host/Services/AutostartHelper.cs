using Microsoft.Win32;

namespace SoundsHost.Services;

public static class AutostartHelper
{
    private const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string AppName = "SoundsHost";

    public static bool IsEnabled()
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(RunKey, false);
            return key?.GetValue(AppName) != null;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[Autostart] Đọc registry lỗi: {ex.Message}");
            return false;
        }
    }

    public static void SetEnabled(bool enabled)
    {
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(RunKey, true)
                ?? Registry.CurrentUser.CreateSubKey(RunKey, true);
            if (key == null)
            {
                Console.Error.WriteLine("[Autostart] Không mở được Run key");
                return;
            }

            if (enabled)
            {
                var exe = Environment.ProcessPath;
                if (string.IsNullOrWhiteSpace(exe))
                {
                    exe = System.Diagnostics.Process.GetCurrentProcess().MainModule?.FileName;
                }
                if (string.IsNullOrWhiteSpace(exe))
                {
                    Console.Error.WriteLine("[Autostart] Không lấy được đường dẫn exe");
                    return;
                }
                // Khởi động thu nhỏ vào khay
                key.SetValue(AppName, $"\"{exe}\" --minimized");
                Console.WriteLine($"[Autostart] Đã bật: {exe}");
            }
            else
            {
                key.DeleteValue(AppName, false);
                Console.WriteLine("[Autostart] Đã tắt");
            }
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"[Autostart] Ghi registry lỗi: {ex.Message}");
        }
    }
}
