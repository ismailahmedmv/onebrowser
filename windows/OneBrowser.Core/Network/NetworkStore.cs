using System.Text.Json;
using System.Text.Json.Nodes;
using OneBrowser.Core.Browsing;
using OneBrowser.Core.Settings;

namespace OneBrowser.Core.Network;

/// <summary>How a profile reaches the internet. Keys match the network engine.</summary>
public sealed record ProfileKind(string Key, string DisplayName, int DefaultPort)
{
    public static readonly ProfileKind Direct = new("direct", "Direct", 0);
    public static readonly ProfileKind Socks5 = new("socks5", "SOCKS5 proxy", 1080);
    public static readonly ProfileKind Http = new("http", "HTTP proxy", 8080);
    public static readonly ProfileKind Https = new("https", "HTTPS proxy", 443);
    public static readonly ProfileKind Ssh = new("ssh", "SSH server", 22);
    public static readonly ProfileKind Vless = new("vless", "VLESS / Reality", 443);
    public static readonly ProfileKind Tor = new("tor", "Tor", 0);

    public static IReadOnlyList<ProfileKind> All { get; } = [Direct, Socks5, Http, Https, Ssh, Vless, Tor];
    /// <summary>Kinds the user can add by hand. Direct and Tor always exist.</summary>
    public static IReadOnlyList<ProfileKind> Addable { get; } = [Socks5, Http, Https, Ssh, Vless];

    public static ProfileKind FromKey(string? key) => All.FirstOrDefault(k => k.Key == key) ?? Direct;
}

/// <summary>A country to leave Tor from. Exits is null while Tor hasn't said how many it has there.</summary>
public sealed record TorExitCountry(string Code, string Name, int? Exits)
{
    public string Label => $"{CountryProfile.FlagFor(Code)} {Name}" + Exits switch
    {
        null => "",
        >= 50 => "   (many exits)",
        >= 10 => "   (some exits)",
        _ => "   (few, may be slow)",
    };

    /// <summary>The countries in the engine's answer by name, or all countries without one.</summary>
    public static IReadOnlyList<TorExitCountry> List(JsonNode? answer)
    {
        var known = new List<TorExitCountry>();
        if (answer is JsonArray array)
            foreach (var o in array.OfType<JsonObject>())
                if ((string?)o["code"] is { Length: 2 } code)
                    known.Add(new(code.ToUpperInvariant(), CountryProfile.CountryName(code), (int?)o["exits"]));
        if (known.Count == 0)
            known = System.Globalization.CultureInfo.GetCultures(System.Globalization.CultureTypes.SpecificCultures)
                .Select(c => { try { return new System.Globalization.RegionInfo(c.Name).TwoLetterISORegionName; } catch (ArgumentException) { return ""; } })
                .Where(c => c.Length == 2 && c.All(char.IsAsciiLetterUpper)).Distinct()
                .Select(c => new TorExitCountry(c, CountryProfile.CountryName(c), null)).ToList();
        return known.OrderBy(c => c.Name, StringComparer.CurrentCulture).ToList();
    }
}

/// <summary>
/// One way out to the internet: straight out, the user's own server, or Tor.
/// Kept as the engine's JSON so every field round-trips, VLESS settings included.
/// </summary>
public sealed class CountryProfile
{
    public const string DirectId = "direct";
    public const string TorId = "tor";

    public JsonObject Json { get; }

    public CountryProfile(JsonObject json) => Json = json;

    public string Id => Str("id") ?? "";
    public string Name => Str("name") is { Length: > 0 } n ? n : Kind.DisplayName;
    public string? Country => Str("country") is { Length: 2 } c ? c.ToUpperInvariant() : null;
    public ProfileKind Kind => ProfileKind.FromKey(Str("kind"));
    public string? Host => Str("host") is { Length: > 0 } h ? h : null;
    public int? Port => Json["port"] is JsonValue v && v.TryGetValue<int>(out var p) && p > 0 ? p : null;
    public string Flag => FlagFor(Country);

    public string Subtitle =>
        Kind == ProfileKind.Direct ? "No proxy" :
        Kind == ProfileKind.Tor ? (Country == null ? "The Tor network" : "The Tor network, leaving in this country only") :
        Host != null && Port != null ? $"{Kind.DisplayName} · {Host}:{Port}" : Kind.DisplayName;

    private string? Str(string key) => Json[key] is JsonValue v && v.TryGetValue<string>(out var s) ? s : null;

    public CountryProfile With(Action<JsonObject> edit)
    {
        var copy = (JsonObject)Json.DeepClone();
        edit(copy);
        return new CountryProfile(copy);
    }

    public static CountryProfile DirectProfile { get; } = new(new JsonObject { ["id"] = DirectId, ["name"] = "Direct", ["kind"] = "direct" });
    /// <summary>
    /// Tor leaving in one country, "tor-de" for Germany. Not saved anywhere:
    /// the id says it all, and the network engine knows every one of them
    /// (netcore/tor_countries.go). Several work at the same time.
    /// </summary>
    public static CountryProfile Tor(string code) => new(new JsonObject
    {
        ["id"] = $"{TorId}-{code.ToLowerInvariant()}",
        ["name"] = "Tor: " + CountryName(code),
        ["country"] = code.ToUpperInvariant(),
        ["kind"] = "tor",
    });

    /// <summary>The profile for an id such as "tor-de", null for any other.</summary>
    public static CountryProfile? TorCountry(string? id) =>
        id is { Length: 6 } && id.StartsWith(TorId + "-", StringComparison.Ordinal) && char.IsAsciiLetterLower(id[4]) && char.IsAsciiLetterLower(id[5])
            ? Tor(id[4..]) : null;

    public static string CountryName(string code)
    {
        try { return new System.Globalization.RegionInfo(code.ToUpperInvariant()).DisplayName; }
        catch (ArgumentException) { return code.ToUpperInvariant(); }
    }

    public static CountryProfile TorProfile { get; } = new(new JsonObject { ["id"] = TorId, ["name"] = "Tor", ["kind"] = "tor" });

    public static CountryProfile New(ProfileKind kind, string name = "", string? host = null, int? port = null)
    {
        var o = new JsonObject { ["id"] = Guid.NewGuid().ToString(), ["name"] = name, ["kind"] = kind.Key };
        if (host != null) o["host"] = host;
        if (port != null) o["port"] = port;
        return new CountryProfile(o);
    }

    /// <summary>The emoji flag for a two-letter country code, or a globe.</summary>
    public static string FlagFor(string? country)
    {
        var code = country?.ToUpperInvariant();
        if (code is not { Length: 2 } || !code.All(c => c is >= 'A' and <= 'Z')) return "🌐";
        return char.ConvertFromUtf32(0x1F1E6 + (code[0] - 'A')) + char.ConvertFromUtf32(0x1F1E6 + (code[1] - 'A'));
    }
}

/// <summary>
/// Tabs that share cookies, logins and site data with each other only,
/// optionally through a country profile (null follows the default).
/// </summary>
public sealed record TabGroup(string Id, string Name, string Colour = "teal", string? ProfileId = null)
{
    /// <summary>The name its browser signs in to the engine with; it survives a change of country.</summary>
    public string EngineUser => "group-" + Id;
    /// <summary>
    /// The sign-in name (and browser data folder) of its tabs on a site with a
    /// rule: the rule's profile, but still the group's own cookies.
    /// </summary>
    public string RuleUser(string profileId) => EngineUser + "-rule-" + profileId;

    public static TabGroup New(string name, string colour = "teal", string? profileId = null) =>
        new(Guid.NewGuid().ToString(), name, colour, profileId);

    /// <summary>Same colours as the phones.</summary>
    public static IReadOnlyList<(string Key, uint Argb)> Colours { get; } =
    [
        ("teal", 0xFF0B6E77), ("blue", 0xFF2F6FDE), ("purple", 0xFF7A4DD8),
        ("pink", 0xFFD0457E), ("orange", 0xFFE07A1F), ("green", 0xFF2E8B4E),
    ];

    public uint Argb => Colours.FirstOrDefault(c => c.Key == Colour, Colours[0]).Argb;
}

public sealed record SiteRule(string Site, string ProfileId)
{
    /// <summary>The site itself and everything under it, as the engine matches it (netcore matchSite).</summary>
    public bool Covers(string host)
    {
        var clean = host.ToLowerInvariant().TrimEnd('.');
        var own = Site.StartsWith("*.", StringComparison.Ordinal) ? Site[2..] : Site;
        return clean == own || clean.EndsWith("." + own, StringComparison.Ordinal);
    }
}

public enum DnsMode { System, Preset, Custom }

public sealed record BridgeMode(string Key, string DisplayName)
{
    public static readonly BridgeMode None = new("none", "No bridges");
    public static readonly BridgeMode Snowflake = new("snowflake", "Snowflake (built-in)");
    public static readonly BridgeMode WebTunnel = new("webtunnel", "WebTunnel (built-in)");
    public static readonly BridgeMode Custom = new("custom", "My own bridges");

    public static IReadOnlyList<BridgeMode> All { get; } = [None, Snowflake, WebTunnel, Custom];

    /// <summary>
    /// The saved choice. obfs4 (and meek) were removed with the GPL code, so a
    /// saved "obfs4" becomes Snowflake: someone who needed a bridge keeps one.
    /// </summary>
    public static BridgeMode FromKey(string? key) =>
        key is "obfs4" or "meek" or "meek-azure" ? Snowflake : All.FirstOrDefault(m => m.Key == key) ?? None;
}

/// <summary>A private DNS service from the network engine's list.</summary>
public sealed record DnsPreset(string Id, string Name, string Detail, string Url, IReadOnlyList<string> Bootstrap, bool NeedsId)
{
    /// <summary>
    /// The service to use for a saved choice. Mullvad closed its public DNS in
    /// November 2026 and points people to Quad9; its ad blocking one becomes AdGuard's.
    /// </summary>
    public static string Replacement(string id) => id switch
    {
        "mullvad" => "quad9",
        "mullvad-adblock" => "adguard",
        _ => id,
    };

    public static IReadOnlyList<DnsPreset> ParseList(string? json)
    {
        if (string.IsNullOrEmpty(json)) return [];
        try
        {
            return JsonNode.Parse(json) is JsonArray array
                ? array.OfType<JsonObject>().Select(o => new DnsPreset(
                    (string?)o["id"] ?? "",
                    (string?)o["name"] ?? "",
                    (string?)o["detail"] ?? "",
                    (string?)o["url"] ?? "",
                    o["bootstrap"] is JsonArray b ? b.Select(x => (string?)x ?? "").Where(x => x.Length > 0).ToList() : [],
                    o["needsId"] is JsonValue n && n.TryGetValue<bool>(out var needs) && needs)).ToList()
                : [];
        }
        catch (JsonException)
        {
            return [];
        }
    }
}

/// <summary>Encrypts the profiles (they hold passwords and keys) before they're saved.</summary>
public interface ISealer
{
    byte[] Seal(byte[] plain);
    byte[]? Open(byte[] sealedData);
}

/// <summary>
/// Country profiles, tab groups, per-site rules, private DNS and Tor
/// choices. Profiles are encrypted with the sealer (DPAPI on Windows); the
/// rest is plain JSON. The same model as CountryProfiles.kt.
/// </summary>
public sealed class NetworkStore
{
    private readonly string _folder;
    private readonly ISealer _sealer;
    private readonly List<CountryProfile> _custom;

    public NetworkStore(string folder, ISealer sealer)
    {
        _folder = folder;
        _sealer = sealer;
        _custom = LoadProfiles();
        Prefs = LoadPrefs();
        Prefs.DnsPresetId = DnsPreset.Replacement(Prefs.DnsPresetId);
        // Never fall back to Direct because the profiles couldn't be read: pages stop instead.
        if (!ProfilesUnreadable && Profile(Prefs.DefaultProfileId) == null) Prefs.DefaultProfileId = CountryProfile.DirectId;
    }

    /// <summary>
    /// The saved profiles exist but couldn't be opened (for example another
    /// Windows account, or a damaged file). Pages must not load, so nothing
    /// goes out directly by mistake, and the file is left as it is.
    /// </summary>
    public bool ProfilesUnreadable { get; private set; }

    /// <summary>Everything but the profiles. Change a value, then call <see cref="SavePrefs"/>.</summary>
    public NetworkPrefs Prefs { get; }

    /// <summary>The user's own servers and accounts, not Direct or Tor.</summary>
    public IReadOnlyList<CountryProfile> CustomProfiles => _custom;

    /// <summary>Every profile a tab can use: Direct, Tor when on, then the user's own.</summary>
    public IReadOnlyList<CountryProfile> Profiles
    {
        get
        {
            var list = new List<CountryProfile> { CountryProfile.DirectProfile };
            if (Prefs.TorEnabled) list.Add(CountryProfile.TorProfile);
            list.AddRange(_custom);
            return list;
        }
    }

    public IReadOnlyList<TabGroup> Groups => Prefs.Groups;

    /// <summary>
    /// A profile by id. Tor is found even while Tor is off, so Tor tabs and
    /// groups keep going to Tor (and fail) rather than going out directly.
    /// </summary>
    public CountryProfile? Profile(string? id) =>
        id == null ? null : id == CountryProfile.TorId ? CountryProfile.TorProfile
        : CountryProfile.TorCountry(id) ?? Profiles.FirstOrDefault(p => p.Id == id);

    /// <summary>
    /// The profiles to offer where this one is chosen now. A Tor country is
    /// only among them once it's chosen; the full list is TorCountryDialog.
    /// </summary>
    public IReadOnlyList<CountryProfile> Choices(string? id)
    {
        if (CountryProfile.TorCountry(id) is not { } country) return Profiles;
        var list = Profiles.ToList();
        list.Insert(list.FindLastIndex(p => p.Kind == ProfileKind.Direct || p.Kind == ProfileKind.Tor) + 1, country);
        return list;
    }

    /// <summary>Choosing a Tor country is asking for Tor.</summary>
    public void TurnTorOnFor(string? id)
    {
        if (CountryProfile.TorCountry(id) == null || Prefs.TorEnabled) return;
        Prefs.TorEnabled = true;
        SavePrefs();
    }

    public CountryProfile DefaultProfile => Profile(Prefs.DefaultProfileId) ?? CountryProfile.DirectProfile;

    public TabGroup? Group(string? id) => id == null ? null : Prefs.Groups.FirstOrDefault(g => g.Id == id);

    /// <summary>The profile a group's tabs go out through.</summary>
    public CountryProfile ProfileFor(TabGroup group) => Profile(group.ProfileId) ?? DefaultProfile;

    public void Add(IEnumerable<CountryProfile> profiles)
    {
        _custom.AddRange(profiles);
        SaveProfiles();
    }

    public void Update(CountryProfile profile)
    {
        var i = _custom.FindIndex(p => p.Id == profile.Id);
        if (i < 0) return;
        _custom[i] = profile;
        SaveProfiles();
    }

    /// <summary>
    /// A profile was deleted that these groups used, and with true also
    /// everything that follows the default. The engine doesn't know yet.
    /// </summary>
    public event Action<IReadOnlyList<string>, bool>? ProfileDeleted;

    public void Delete(string id)
    {
        var lost = Prefs.Groups.Where(g => g.ProfileId == id).Select(g => g.Id).ToList();
        _custom.RemoveAll(p => p.Id == id);
        Prefs.Rules.RemoveAll(r => r.ProfileId == id);
        for (var i = 0; i < Prefs.Groups.Count; i++)
            if (Prefs.Groups[i].ProfileId == id) Prefs.Groups[i] = Prefs.Groups[i] with { ProfileId = null };
        var wasDefault = Prefs.DefaultProfileId == id;
        if (wasDefault) Prefs.DefaultProfileId = CountryProfile.DirectId;
        SaveProfiles();
        SavePrefs();
        ProfileDeleted?.Invoke(lost, wasDefault);
    }

    public void AddGroup(TabGroup group)
    {
        Prefs.Groups.Add(group);
        SavePrefs();
    }

    public void UpdateGroup(TabGroup group)
    {
        var i = Prefs.Groups.FindIndex(g => g.Id == group.Id);
        if (i < 0) return;
        Prefs.Groups[i] = group;
        SavePrefs();
    }

    public void DeleteGroup(string id)
    {
        Prefs.Groups.RemoveAll(g => g.Id == id);
        SavePrefs();
    }

    public void SetRule(string site, string? profileId)
    {
        var clean = Site.Normalized(site.Trim());
        if (clean.Length == 0) return;
        Prefs.Rules.RemoveAll(r => r.Site == clean);
        if (profileId != null) Prefs.Rules.Add(new SiteRule(clean, profileId));
        Prefs.Rules.Sort((a, b) => string.CompareOrdinal(a.Site, b.Site));
        SavePrefs();
    }

    /// <summary>
    /// The profile a site always uses, if it has a rule; the first rule wins,
    /// as in the engine. Tor counts while it's off too: the engine refuses it then.
    /// </summary>
    public CountryProfile? RuleProfile(string? host)
    {
        if (string.IsNullOrEmpty(host)) return null;
        foreach (var rule in Prefs.Rules)
            if (rule.Covers(host) && RuleTarget(rule.ProfileId) is { } profile) return profile;
        return null;
    }

    /// <summary>A rule's profile, or null if it's gone.</summary>
    public CountryProfile? RuleTarget(string? id) =>
        Profile(id) ?? (id == CountryProfile.TorId ? CountryProfile.TorProfile : null);

    /// <summary>The DoH address in use and its server addresses, or null for the network's DNS.</summary>
    public (string Url, IReadOnlyList<string> Bootstrap)? Doh(IReadOnlyList<DnsPreset> presets)
    {
        switch (Prefs.DnsMode)
        {
            case DnsMode.Custom:
                var url = Prefs.DnsCustomUrl.Trim();
                return url.StartsWith("https://", StringComparison.Ordinal) ? (url, []) : null;
            case DnsMode.Preset:
                var preset = presets.FirstOrDefault(p => p.Id == Prefs.DnsPresetId);
                if (preset == null) return null;
                if (!preset.NeedsId) return (preset.Url, preset.Bootstrap);
                var id = Prefs.NextDnsId.Trim();
                return id.Length == 0 || !id.All(char.IsLetterOrDigit) ? null : (preset.Url + id, preset.Bootstrap);
            default:
                return null;
        }
    }

    /// <summary>
    /// The JSON the network engine runs on. Groups get an alias each, so a
    /// group's browser keeps its sign-in when its country changes.
    /// </summary>
    public string EngineConfig(string token, int torSocksPort, IReadOnlyList<DnsPreset> presets, string? appProfile)
    {
        var dns = new JsonObject();
        var doh = Doh(presets);
        if (doh == null)
        {
            dns["mode"] = "system";
        }
        else
        {
            dns["mode"] = "doh";
            dns["url"] = doh.Value.Url;
            if (doh.Value.Bootstrap.Count > 0) dns["bootstrap"] = new JsonArray(doh.Value.Bootstrap.Select(b => (JsonNode?)b).ToArray());
        }
        // Tor is always listed: with Tor off its port is 0 and the engine refuses it.
        IReadOnlyList<CountryProfile> profiles = Profiles.Any(p => p.Id == CountryProfile.TorId) ? Profiles : [.. Profiles, CountryProfile.TorProfile];
        // The engine has the Tor countries without being told.
        var ids = profiles.Select(p => p.Id).ToHashSet();
        bool Known(string id) => ids.Contains(id) || CountryProfile.TorCountry(id) != null;
        var rules = new JsonArray();
        foreach (var r in Prefs.Rules.Where(r => Known(r.ProfileId)))
            rules.Add(new JsonObject { ["site"] = r.Site, ["profileId"] = r.ProfileId });
        var config = new JsonObject
        {
            ["token"] = token,
            ["profiles"] = new JsonArray(profiles.Select(p => (JsonNode?)ForEngine(p)).ToArray()),
            ["dns"] = dns,
            ["rules"] = rules,
            ["torSocksPort"] = Prefs.TorEnabled ? torSocksPort : 0,
        };
        if (appProfile != null && Known(appProfile)) config["appProfile"] = appProfile;
        if (Prefs.Groups.Count > 0)
        {
            var aliases = new JsonObject();
            foreach (var g in Prefs.Groups)
            {
                aliases[g.EngineUser] = g.ProfileId != null && Known(g.ProfileId) ? g.ProfileId : EngineUsers.App;
                foreach (var id in Prefs.Rules.Select(r => r.ProfileId).Where(Known).Distinct())
                    aliases[g.RuleUser(id)] = id;
            }
            config["aliases"] = aliases;
        }
        return config.ToJsonString();
    }

    /// <summary>
    /// With an exit country for all of Tor the engine makes sure of it: Tor
    /// itself goes on using circuits of the country before.
    /// </summary>
    private JsonNode ForEngine(CountryProfile profile)
    {
        var json = profile.Json.DeepClone();
        if (profile.Id == CountryProfile.TorId && Prefs.TorExitCountry.Trim() is { Length: 2 } code && code.All(char.IsAsciiLetter))
            json["country"] = code.ToUpperInvariant();
        return json;
    }

    // Saving

    private string ProfilesPath => Path.Combine(_folder, "profiles.sealed");
    private string PrefsPath => Path.Combine(_folder, "network.json");

    private List<CountryProfile> LoadProfiles()
    {
        try
        {
            if (!File.Exists(ProfilesPath)) return [];
            var plain = _sealer.Open(File.ReadAllBytes(ProfilesPath));
            if (plain != null && JsonNode.Parse(plain) is JsonArray array)
                return array.OfType<JsonObject>().Select(o => new CountryProfile((JsonObject)o.DeepClone())).ToList();
        }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException)
        {
        }
        ProfilesUnreadable = true;
        return [];
    }

    private void SaveProfiles()
    {
        if (ProfilesUnreadable) throw new IOException("Your saved country profiles couldn't be opened, so nothing was changed. They may belong to another Windows account.");
        var array = new JsonArray(_custom.Select(p => (JsonNode?)p.Json.DeepClone()).ToArray());
        Directory.CreateDirectory(_folder);
        var temp = ProfilesPath + ".tmp";
        File.WriteAllBytes(temp, _sealer.Seal(System.Text.Encoding.UTF8.GetBytes(array.ToJsonString())));
        File.Move(temp, ProfilesPath, overwrite: true);
    }

    private NetworkPrefs LoadPrefs()
    {
        try
        {
            if (File.Exists(PrefsPath))
                return JsonSerializer.Deserialize(File.ReadAllText(PrefsPath), NetworkJson.Default.NetworkPrefs) ?? new NetworkPrefs();
        }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException)
        {
        }
        return new NetworkPrefs();
    }

    public void SavePrefs() => AtomicFile.Write(PrefsPath, JsonSerializer.Serialize(Prefs, NetworkJson.Default.NetworkPrefs));
}

/// <summary>The network choices that aren't secret.</summary>
public sealed class NetworkPrefs
{
    public string DefaultProfileId { get; set; } = CountryProfile.DirectId;
    public DnsMode DnsMode { get; set; } = DnsMode.System;
    public string DnsPresetId { get; set; } = "quad9";
    public string DnsCustomUrl { get; set; } = "";
    public string NextDnsId { get; set; } = "";
    public bool TorEnabled { get; set; }
    /// <summary>Two-letter code, or "" for any country.</summary>
    public string TorExitCountry { get; set; } = "";
    public string BridgeModeKey { get; set; } = BridgeMode.None.Key;
    public string CustomBridges { get; set; } = "";
    public List<SiteRule> Rules { get; set; } = [];
    public List<TabGroup> Groups { get; set; } = [];

    [System.Text.Json.Serialization.JsonIgnore]
    public BridgeMode BridgeMode
    {
        get => BridgeMode.FromKey(BridgeModeKey);
        set => BridgeModeKey = value.Key;
    }
}

/// <summary>Sign-in names for the engine.</summary>
public static class EngineUsers
{
    /// <summary>"Whatever the default profile is".</summary>
    public const string App = "app";
}

[System.Text.Json.Serialization.JsonSourceGenerationOptions(
    WriteIndented = true,
    PropertyNamingPolicy = System.Text.Json.Serialization.JsonKnownNamingPolicy.CamelCase,
    UseStringEnumConverter = true)]
[System.Text.Json.Serialization.JsonSerializable(typeof(NetworkPrefs))]
internal partial class NetworkJson : System.Text.Json.Serialization.JsonSerializerContext;
