using System.Text.RegularExpressions;
using Microsoft.UI.Xaml;
using Microsoft.Windows.AppLifecycle;

namespace OneBrowser;

public partial class App : Application
{
    private MainWindow? _window;

    public App()
    {
        InitializeComponent();
        UnhandledException += (_, e) =>
        {
            // Keep the browser open; a bad page or a failed call shouldn't close every tab.
            Services.Current?.LogError(e.Exception);
            CrashReporting.Report(e.Exception);
            e.Handled = true;
            // With no window yet there is nothing to keep open, and a process
            // without one would still hold the one-copy key: later launches
            // would hand themselves to it and close.
            if (_window == null) Quit();
        };
    }

    protected override async void OnLaunched(LaunchActivatedEventArgs args)
    {
        // One copy only: a second one would start a second engine and fight over
        // the browsers' data folders. A second launch hands its link to the first.
        AppInstance main;
        try
        {
            main = AppInstance.FindOrRegisterForKey("one-browser");
            if (!main.IsCurrent)
            {
                var activation = AppInstance.GetCurrent().GetActivatedEventArgs();
                await Task.Run(() => main.RedirectActivationToAsync(activation).AsTask());
                Exit();
                return;
            }
        }
        catch (Exception e)
        {
            // Couldn't hand over: close rather than linger without a window.
            CrashReporting.Report(e);
            Exit();
            return;
        }
        main.Activated += (_, e) =>
        {
            var url = e.Data is Windows.ApplicationModel.Activation.ILaunchActivatedEventArgs launch ? FirstUrl(launch.Arguments) : null;
            _window?.DispatcherQueue.TryEnqueue(() => _window.OpenFromOtherLaunch(url));
        };

        try
        {
            var services = await Services.CreateAsync();
            _window = new MainWindow(services);
            _window.Activate();
        }
        catch (Exception e)
        {
            Services.Current?.LogError(e);
            CrashReporting.Report(e);
            Quit();
            return;
        }
        var start = Environment.GetCommandLineArgs().Skip(1).FirstOrDefault(a => a.StartsWith("http", StringComparison.OrdinalIgnoreCase));
        await _window.OpenFirstTabAsync(start);
    }

    /// <summary>Gives up the one-copy key and closes, so the next launch starts fresh.</summary>
    private void Quit()
    {
        try { AppInstance.GetCurrent().UnregisterKey(); }
        catch (Exception) { }
        Exit();
    }

    /// <summary>The first web address in a command line, if any.</summary>
    internal static string? FirstUrl(string? commandLine) =>
        commandLine == null ? null : Regex.Match(commandLine, @"https?://[^\s""]+", RegexOptions.IgnoreCase) is { Success: true } m ? m.Value : null;
}
