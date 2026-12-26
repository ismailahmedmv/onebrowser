using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace OneBrowser;

/// <summary>Small builders for the settings dialogs, which are made in code.</summary>
internal static class Ui
{
    public static ContentDialog Dialog(XamlRoot root, string title, UIElement content, string close = "Done") => new()
    {
        XamlRoot = root,
        Title = title,
        Content = new ScrollViewer { Content = content, MaxHeight = 640, Padding = new Thickness(0, 0, 16, 0) },
        CloseButtonText = close,
        DefaultButton = ContentDialogButton.Close,
    };

    public static StackPanel Stack(double spacing = 8) => new() { Spacing = spacing, MinWidth = 560 };

    public static TextBlock Heading(string text) => new()
    {
        Text = text,
        Style = (Style)Application.Current.Resources["SubtitleTextBlockStyle"],
        Margin = new Thickness(0, 14, 0, 2),
    };

    public static TextBlock Note(string text) => new()
    {
        Text = text,
        TextWrapping = TextWrapping.Wrap,
        Opacity = 0.75,
    };

    public static ToggleSwitch Toggle(string header, bool value, Action<bool> changed)
    {
        var t = new ToggleSwitch { Header = header, IsOn = value };
        t.Toggled += (_, _) => changed(t.IsOn);
        return t;
    }

    public static Button Button(string text, Action click, bool accent = false)
    {
        var b = new Button { Content = text };
        if (accent) b.Style = (Style)Application.Current.Resources["AccentButtonStyle"];
        b.Click += (_, _) => click();
        return b;
    }

    public static StackPanel Row(params UIElement[] children)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        foreach (var c in children) row.Children.Add(c);
        return row;
    }

    public static ComboBox Combo<T>(string header, IReadOnlyList<T> items, Func<T, string> label, T? selected, Action<T> changed)
    {
        var c = new ComboBox { Header = header, MinWidth = 260 };
        foreach (var i in items) c.Items.Add(new ComboBoxItem { Content = label(i), Tag = i });
        for (var i = 0; i < items.Count; i++)
            if (EqualityComparer<T>.Default.Equals(items[i], selected)) c.SelectedIndex = i;
        c.SelectionChanged += (_, _) => { if (c.SelectedItem is ComboBoxItem { Tag: T v }) changed(v); };
        return c;
    }

    /// <summary>Shows a dialog on top of the one that is open (WinUI shows one at a time).</summary>
    public static async Task<ContentDialogResult> ShowNestedAsync(ContentDialog parent, ContentDialog child)
    {
        parent.Hide();
        var result = await child.ShowAsync();
        return result;
    }
}
