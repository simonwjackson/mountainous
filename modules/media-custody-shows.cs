using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Threading.Tasks;
using Jellyfin.Api.Controllers;
using Jellyfin.Api.Extensions;
using MediaBrowser.Common.Plugins;
using MediaBrowser.Common.Configuration;
using MediaBrowser.Model.Plugins;
using MediaBrowser.Model.Serialization;
using MediaBrowser.Controller;
using MediaBrowser.Controller.Entities.TV;
using MediaBrowser.Controller.Library;
using MediaBrowser.Controller.Plugins;
using MediaBrowser.Model.Dto;
using MediaBrowser.Model.Querying;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Controllers;
using Microsoft.AspNetCore.Mvc.Filters;
using Microsoft.Extensions.DependencyInjection;

[assembly: System.Runtime.InteropServices.Guid("f46fa465-946b-4b40-aa64-d02112143d3a")]
[assembly: System.Reflection.AssemblyVersion("1.0.0.0")]

namespace CustodyShows;

public sealed class ShowsConfig : BasePluginConfiguration { }

public sealed class Plugin(IApplicationPaths paths, IXmlSerializer serializer) : BasePlugin<ShowsConfig>(paths, serializer)
{
    public override string Name => "Custody Shows";
    public override Guid Id => new("f46fa465-946b-4b40-aa64-d02112143d3a");
}

public sealed class Registration : IPluginServiceRegistrator
{
    public void RegisterServices(IServiceCollection services, IServerApplicationHost host) =>
        services.Configure<MvcOptions>(options => options.Filters.Add<ShowsFilter>());
}

public sealed class ShowsFilter(ILibraryManager library, IServerApplicationHost host) : IAsyncActionFilter
{
    private const string Root = "/srv/range/media/tv";
    private const string DirectoryPath = "/run/custody-shows";
    private const UnixFileMode Private = UnixFileMode.UserRead | UnixFileMode.UserWrite;
    private const string FilePath = DirectoryPath + "/manifest.json";
    private record Proof(string Tvdb, string Name, long Ticks, bool MissingScryerBinding);
    private record DisplayProof(string Tvdb, string Name, long Ticks, string ScryerBinding);
    private record Pair(Guid Old, Guid New, string Legacy, string Replacement, long Bytes, int Season, int Number,
        Proof? Alternate = null, DisplayProof? DisplayOnly = null);
    private record Manifest(int Version, string Server, Guid Admin, Guid Series, Pair[] Episodes);

    private static bool Missing(string path)
    {
        try { File.GetAttributes(path); return false; }
        catch (FileNotFoundException) { return true; }
    }

    private bool Valid(Pair pair, string[] locations)
    {
        if (pair.Old == pair.New || pair.Bytes <= 0 || pair.Season < 0 || pair.Number < 0 ||
            library.GetItemById(pair.Old) is not Episode old || library.GetItemById(pair.New) is not Episode current ||
            old.Path != pair.Legacy || current.Path != pair.Replacement ||
            old.ParentIndexNumber != pair.Season || current.ParentIndexNumber != pair.Season ||
            old.IndexNumber != pair.Number || current.IndexNumber != pair.Number) return false;
        var relative = Path.GetRelativePath(Root, old.Path);
        var title = relative.Split('/')[0];
        if (title is not ("It's Always Sunny in Philadelphia" or "It's Always Sunny in Philadelphia (2005)") ||
            old.Path != Path.Combine(Root, relative) || !Missing(Path.Combine(Root, title))) return false;
        if (pair.Alternate != null || pair.DisplayOnly != null)
        {
            var name = pair.DisplayOnly?.Name ?? pair.Alternate?.Name;
            var ticks = pair.DisplayOnly?.Ticks ?? pair.Alternate?.Ticks;
            var provider = pair.DisplayOnly?.Tvdb ?? pair.Alternate?.Tvdb;
            if (!current.Path.StartsWith(Path.Combine(Root, "simon", title) + "/", StringComparison.Ordinal) ||
                Path.GetFullPath(current.Path) != current.Path || string.IsNullOrWhiteSpace(name) ||
                name != current.Name || name != old.Name || ticks <= 0 ||
                ticks != current.RunTimeTicks || ticks != old.RunTimeTicks || pair.Number == 0 ||
                !old.ProviderIds.TryGetValue("Tvdb", out var tvdb) || provider != tvdb ||
                !current.ProviderIds.TryGetValue("Tvdb", out var match) || provider != match ||
                old.ProviderIds.Any(p => current.ProviderIds.TryGetValue(p.Key, out var other) && p.Value != other))
                return false;
        }
        else if (!new[] { "family", "simon", "laure" }.Any(owner => current.Path == Path.Combine(Root, owner, relative)))
            return false;
        var legacy = Path.Combine(Root, title);
        if (locations.Any(loc => legacy == loc || legacy.StartsWith(loc + "/", StringComparison.Ordinal) ||
            loc.StartsWith(legacy + "/", StringComparison.Ordinal))) return false;
        var active = locations.Where(loc => current.Path.StartsWith(loc + "/", StringComparison.Ordinal)).ToArray();
        if (active.Length != 1 || Path.GetDirectoryName(active[0]) != Root) return false;
        var file = new FileInfo(current.Path);
        if (!file.Exists || file.LinkTarget != null || file.Length != pair.Bytes) return false;
        for (var dir = file.Directory; dir != null; dir = dir.Parent)
            if (dir.LinkTarget != null) return false;
        bool shared = false;
        foreach (var id in new[] { "Tvdb", "Tmdb" })
        {
            if (!old.ProviderIds.TryGetValue(id, out var left) || !current.ProviderIds.TryGetValue(id, out var right)) continue;
            if (left != right || !long.TryParse(left, out long n) || n <= 0) return false;
            shared = true;
        }
        return shared;
    }

    private static bool Schema(Manifest manifest)
    {
        var pairs = manifest.Episodes;
        if (pairs.Any(p => p == null)) return false;
        if (manifest.Version == 1) return pairs.All(p => p.DisplayOnly == null);
        if (manifest.Version != 2 || pairs.Length != 176) return false;
        var display = pairs.Where(p => p.DisplayOnly != null).ToArray();
        return display.Length == 3 && display.All(p => p.Alternate == null &&
            p.DisplayOnly!.ScryerBinding == "disputed" && p.Season == 18 && p.Number is >= 4 and <= 6) &&
            display.Select(p => p.Number).Distinct().Count() == 3 &&
            pairs.Count(p => p.Season == 18 && p.Number is >= 4 and <= 6) == 3 &&
            pairs.SelectMany(p => new[] { p.Old, p.New }).Distinct().Count() == 2 * pairs.Length &&
            pairs.SelectMany(p => new[] { p.Legacy, p.Replacement }).Distinct().Count() == 2 * pairs.Length &&
            display.All(d => pairs.Count(p => (p.DisplayOnly?.Tvdb ?? p.Alternate?.Tvdb) == d.DisplayOnly!.Tvdb) == 1);
    }

    private Pair[]? Read(Guid user, Guid series)
    {
        try
        {
            if (!OperatingSystem.IsLinux() || !File.Exists(FilePath) ||
                new DirectoryInfo(DirectoryPath).LinkTarget != null || new FileInfo(FilePath).LinkTarget != null ||
                File.GetUnixFileMode(DirectoryPath) != (Private | UnixFileMode.UserExecute) || File.GetUnixFileMode(FilePath) != Private)
                return null;
            using var stream = File.OpenRead(FilePath);
            if (stream.Length is < 1 or > 1048576) return null;
            var manifest = JsonSerializer.Deserialize<Manifest>(stream, new JsonSerializerOptions {
                UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow, RespectRequiredConstructorParameters = true,
                RespectNullableAnnotations = true });
            if (manifest is not { Episodes.Length: > 0 and <= 512 } || manifest.Server != host.SystemId ||
                manifest.Admin != user || !Schema(manifest)) return null;
            // A merged show's season DTO can name the other physical series.
            // Accept only a series owning an audited episode, never a title match.
            if (manifest.Series != series && !manifest.Episodes.Any(pair => pair != null &&
                ((library.GetItemById(pair.Old) as Episode)?.Series?.Id == series ||
                 (library.GetItemById(pair.New) as Episode)?.Series?.Id == series))) return null;
            var locations = library.GetVirtualFolders().SelectMany(folder => folder.Locations)
                .Select(path => Path.TrimEndingDirectorySeparator(Path.GetFullPath(path))).ToArray();
            var ids = new HashSet<Guid>();
            var destinations = new HashSet<Guid>();
            foreach (var pair in manifest.Episodes)
                if (pair == null || !ids.Add(pair.Old) || !destinations.Add(pair.New) || !Valid(pair, locations)) return null;
            return manifest.Episodes;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or ArgumentException)
        {
            return null;
        }
    }

    private static bool Unique(Pair pair, IReadOnlyList<BaseItemDto> items)
    {
        var slot = items.Where(row => row.ParentIndexNumber == pair.Season && row.IndexNumber == pair.Number)
            .Select(row => row.Id).ToArray();
        return slot.Length == 2 && slot.Contains(pair.Old) && slot.Contains(pair.New);
    }

    private Guid? ListingSeries(ControllerActionDescriptor action, IDictionary<string, object?> args)
    {
        var method = action.MethodInfo;
        if (method.DeclaringType == typeof(TvShowsController) && method.Name == nameof(TvShowsController.GetEpisodes))
            return args.TryGetValue("seriesId", out var id) ? id as Guid? : null;
        if (method.DeclaringType != typeof(ItemsController) ||
            method.Name is not ("GetItems" or "GetItemsByUserIdLegacy") ||
            !args.TryGetValue("parentId", out var parent) || parent is not Guid key || key == Guid.Empty)
            return null;
        return library.GetItemById(key) switch {
            Season season => season.Series?.Id,
            Series series => series.Id,
            _ => null
        };
    }

    public async Task OnActionExecutionAsync(ActionExecutingContext context, ActionExecutionDelegate next)
    {
        var user = context.HttpContext.User;
        var args = context.ActionArguments;
        if (context.ActionDescriptor is not ControllerActionDescriptor descriptor ||
            context.HttpContext.Request.Method != "GET" || user.Identity?.IsAuthenticated != true ||
            user.GetIsApiKey() || !user.IsInRole("Administrator") ||
            ListingSeries(descriptor, args) is not Guid series ||
            (args.TryGetValue("userId", out var uid) && uid is Guid viewer && viewer != user.GetUserId()) ||
            Read(user.GetUserId(), series) is not { } pairs)
        {
            await next();
            return;
        }
        // Keep Jellyfin's authorization, season resolution and ordering. Take
        // the requested page only after filtering the complete controller result.
        int start = args.TryGetValue("startIndex", out var index) && index is int i ? i : 0;
        int limit = args.TryGetValue("limit", out var count) && count is int n ? n : int.MaxValue;
        args["startIndex"] = null;
        args["limit"] = null;
        var executed = await next();
        if (executed.Result is ObjectResult { Value: QueryResult<BaseItemDto> result } response)
        {
            // Never hide an alternate without its unique visible replacement on
            // this unpaged response, even when the query narrows the season.
            // Renew v2 after the controller call too. A changed file or rollback
            // while the query was running must restore the unfiltered page.
            if (pairs.Any(p => p.DisplayOnly != null) &&
                (Read(user.GetUserId(), series) is not { } renewed || !pairs.SequenceEqual(renewed)))
                pairs = Array.Empty<Pair>();
            var hidden = pairs.Where(p => Unique(p, result.Items))
                .Select(p => p.Old).ToHashSet();
            var visible = result.Items.Where(item => !hidden.Contains(item.Id)).ToArray();
            response.Value = new QueryResult<BaseItemDto> {
                Items = visible.Skip(start).Take(limit).ToArray(), TotalRecordCount = visible.Length, StartIndex = start };
        }
    }
}
