using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using OneBrowser.Core.Network;

namespace OneBrowser;

/// <summary>
/// Tab groups: tabs that share cookies and logins with each other only,
/// with an optional country. Same model as the phone apps.
/// </summary>
internal static class GroupsDialog
{
    public static async Task ShowAsync(XamlRoot root, Services services, Action changed)
    {
        var store = services.Network.Store;
        var panel = Ui.Stack();
        panel.Children.Add(Ui.Note("Each group keeps its own cookies, logins and site data, so you can be signed in to different accounts side by side. A group can also go out through a country profile."));
        var list = new StackPanel { Spacing = 6 };
        panel.Children.Add(list);
        var form = new StackPanel { Spacing = 8 };
        panel.Children.Add(form);

        void Fill()
        {
            list.Children.Clear();
            if (store.Groups.Count == 0) list.Children.Add(Ui.Note("No groups yet."));
            foreach (var g in store.Groups.ToList())
            {
                var profile = store.ProfileFor(g);
                list.Children.Add(Ui.Row(
                    new Border { Width = 12, Height = 12, CornerRadius = new CornerRadius(6), VerticalAlignment = VerticalAlignment.Center, Background = new SolidColorBrush(MainWindow.ColorFromArgb(g.Argb)) },
                    new TextBlock { Text = $"{g.Name}   {(g.ProfileId == null ? "Default country" : profile.Flag + " " + profile.Name)}", VerticalAlignment = VerticalAlignment.Center, MinWidth = 320 },
                    Ui.Button("Edit", () => ShowForm(g)),
                    Ui.Button("Delete", () => { store.DeleteGroup(g.Id); DeleteData(services, g); _ = services.Network.ApplyAsync(); changed(); Fill(); })));
            }
        }

        void ShowForm(TabGroup? editing)
        {
            form.Children.Clear();
            form.Children.Add(Ui.Heading(editing == null ? "New group" : "Edit " + editing.Name));
            form.Children.Add(Editor(services, editing, saved =>
            {
                form.Children.Clear();
                changed();
                Fill();
            }));
        }

        Fill();
        panel.Children.Add(Ui.Button("New group", () => ShowForm(null), accent: true));
        await Ui.Dialog(root, "Tab groups", panel).ShowAsync();
    }

    /// <summary>A dialog for one new group, from the menu. Returns the group, or null.</summary>
    public static async Task<TabGroup?> EditAsync(XamlRoot root, Services services, TabGroup? editing)
    {
        TabGroup? result = null;
        ContentDialog? dialog = null;
        var editor = Editor(services, editing, saved => { result = saved; dialog?.Hide(); });
        dialog = Ui.Dialog(root, editing == null ? "New group" : "Edit group", editor, "Cancel");
        await dialog.ShowAsync();
        return result;
    }

    private static StackPanel Editor(Services services, TabGroup? editing, Action<TabGroup> saved)
    {
        var store = services.Network.Store;
        var panel = new StackPanel { Spacing = 8 };
        var name = new TextBox { Header = "Name", Text = editing?.Name ?? "", PlaceholderText = "Work, Shopping, Banking…" };
        panel.Children.Add(name);
        var colour = editing?.Colour ?? "teal";
        panel.Children.Add(Ui.Combo("Colour", TabGroup.Colours.Select(c => c.Key).ToList(), k => char.ToUpperInvariant(k[0]) + k[1..], colour, k => colour = k));
        string? profileId = editing?.ProfileId;
        var choices = new List<CountryProfile?> { null };
        choices.AddRange(store.Profiles);
        panel.Children.Add(Ui.Combo("Country", choices, p => p == null ? "Default (follows the app)" : p.Flag + " " + p.Name, store.Profile(profileId), p => profileId = p?.Id));
        var error = Ui.Note("");
        panel.Children.Add(error);
        panel.Children.Add(Ui.Button(editing == null ? "Create group" : "Save", () =>
        {
            var n = name.Text.Trim();
            if (n.Length == 0) { error.Text = "Give the group a name."; return; }
            TabGroup group;
            if (editing == null)
            {
                group = TabGroup.New(n, colour, profileId);
                store.AddGroup(group);
            }
            else
            {
                group = editing with { Name = n, Colour = colour, ProfileId = profileId };
                store.UpdateGroup(group);
            }
            _ = services.Network.ApplyAsync();
            saved(group);
        }, accent: true));
        return panel;
    }

    /// <summary>
    /// A deleted group's cookies go too: now if its browser never ran this
    /// time, otherwise at the next start (a running browser holds its folder).
    /// </summary>
    private static void DeleteData(Services services, TabGroup g)
    {
        // Also what its tabs kept on sites with a rule.
        List<string> users = [g.EngineUser];
        if (Directory.Exists(Services.WebDataFolder))
            users.AddRange(Directory.GetDirectories(Services.WebDataFolder, g.RuleUser("*")).Select(f => Path.GetFileName(f)));
        foreach (var user in users)
        {
            var running = services.Web.Users.Contains(user);
            if (running || !Services.TryDeleteFolder(Path.Combine(Services.WebDataFolder, user)))
                Services.ScheduleClear(user);
        }
    }
}
