namespace SoundsHost;

public partial class App : System.Windows.Application
{
    public static bool StartMinimized { get; private set; }

    protected override void OnStartup(System.Windows.StartupEventArgs e)
    {
        base.OnStartup(e);
        StartMinimized = e.Args.Any(a =>
            string.Equals(a, "--minimized", StringComparison.OrdinalIgnoreCase) ||
            string.Equals(a, "/minimized", StringComparison.OrdinalIgnoreCase) ||
            string.Equals(a, "--background", StringComparison.OrdinalIgnoreCase));
        Console.WriteLine($"[SoundsHost] Khởi động minimized={StartMinimized}");
    }

    protected override void OnExit(System.Windows.ExitEventArgs e)
    {
        Console.WriteLine("[SoundsHost] Thoát");
        base.OnExit(e);
    }
}
