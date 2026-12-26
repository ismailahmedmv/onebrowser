using System.Text.RegularExpressions;
using Microsoft.UI.Xaml;
using Microsoft.Windows.AppLifecycle;

namespace OneBrowser;

public partial class App : Application
{
    private MainWindow? _window;
    /// <summary>Links from other launches that came before the first tab opened.</summary>
    private readonly List<string?> _pending = [];
    private bool _ready;

    public App()
    {
        InitializeComponent();
        UnhandledException += (_, e) =>
        {
            // Keep the browser open; a bad page or a failed call shouldn't close every tab.
            Services.Current?.LogError(e.Exception);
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
        catch (Exception)
        {
            // Couldn't hand over: close rather than linger without a window.
            Exit();
            return;
        }
        main.Activated += (_, e) =>
        {
            var url = UrlFrom(e);
            lock (_pending)
            {
                if (!_ready)
                {
                    _pending.Add(url);
                    return;
                }
            }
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
            Quit();
            return;
        }
        var start = UrlFrom(AppInstance.GetCurrent().GetActivatedEventArgs())
            ?? Environment.GetCommandLineArgs().Skip(1).FirstOrDefault(a => a.StartsWith("http", StringComparison.OrdinalIgnoreCase));
        await _window.OpenFirstTabAsync(start);
        string?[] waiting;
        lock (_pending)
        {
            _ready = true;
            waiting = [.. _pending];
            _pending.Clear();
        }
        foreach (var url in waiting) _window.OpenFromOtherLaunch(url);
    }

    /// <summary>Gives up the one-copy key and closes, so the next launch starts fresh.</summary>
    private void Quit()
    {
        try { AppInstance.GetCurrent().UnregisterKey(); }
        catch (Exception) { }
        Exit();
    }

    /// <summary>
    /// What a launch asks to open: a web link clicked in another app (One
    /// Browser as the default browser), a .htm/.html file, or an address on
    /// the command line.
    /// </summary>
    private static string? UrlFrom(AppActivationArguments args)
    {
        try
        {
            switch (args.Data)
            {
                case Windows.ApplicationModel.Activation.IProtocolActivatedEventArgs p
                    when p.Uri.Scheme is "http" or "https":
                    return p.Uri.AbsoluteUri;
                case Windows.ApplicationModel.Activation.IFileActivatedEventArgs f
                    when f.Files.Count > 0 && f.Files[0] is Windows.Storage.IStorageFile file && file.Path.Length > 0:
                    return new Uri(file.Path).AbsoluteUri;
                case Windows.ApplicationModel.Activation.ILaunchActivatedEventArgs l:
                    return FirstUrl(l.Arguments);
            }
        }
        catch (Exception e) when (e is InvalidCastException or UriFormatException or System.Runtime.InteropServices.COMException)
        {
        }
        return null;
    }

    /// <summary>The first web address in a command line, if any.</summary>
    internal static string? FirstUrl(string? commandLine) =>
        commandLine == null ? null : Regex.Match(commandLine, @"https?://[^\s""]+", RegexOptions.IgnoreCase) is { Success: true } m ? m.Value : null;
}
