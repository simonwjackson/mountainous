using System.Linq;
using System.Text.Json;
using System;
using System.Collections.Generic;
using System.IO;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using Jellyfin.Api.Controllers;
using Jellyfin.Api.Extensions;
using MediaBrowser.Common.Configuration;
using MediaBrowser.Common.Plugins;
using MediaBrowser.Model.Plugins;
using MediaBrowser.Model.Serialization;
using MediaBrowser.Controller;
using MediaBrowser.Controller.Library;
using MediaBrowser.Controller.Plugins;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Controllers;
using Microsoft.AspNetCore.Mvc.Filters;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;

namespace MediaCustody;

public sealed class CustodyConfiguration : BasePluginConfiguration { }

public sealed class CustodyPlugin : BasePlugin<CustodyConfiguration>
{
    public CustodyPlugin(IApplicationPaths paths, IXmlSerializer serializer) : base(paths, serializer) { }

    public override string Name => "Media Custody";
    public override Guid Id => new("641a6e17-5125-4a5d-9ba4-9f40d276a45f");
}

public sealed class CustodyRegistration : IPluginServiceRegistrator
{
    public void RegisterServices(IServiceCollection services, IServerApplicationHost host) =>
        services.Configure<MvcOptions>(options => options.Filters.Add<CustodyFilter>());
}

// Match controller methods rather than URL prefixes: covers LAN and tailnet,
// excludes metadata scans, playlist edits, and incidental file removals.
public sealed class CustodyFilter(ILibraryManager library, IUserManager users,
    ILogger<CustodyFilter> logger) : IAsyncActionFilter
{
    internal static Guid? Target(ControllerActionDescriptor descriptor, IDictionary<string,object?> args)
    {
        if (descriptor.MethodInfo.DeclaringType != typeof(LibraryController)) return null;
        switch (descriptor.MethodInfo.Name)
        {
            case nameof(LibraryController.DeleteItem):
                return args.TryGetValue("itemId", out var value) && value is Guid id ? id : Guid.Empty;
            case nameof(LibraryController.DeleteItems):
                return args.TryGetValue("ids", out var values) && values is Guid[] { Length: 1 } ids
                    ? ids[0] : Guid.Empty;
            default: return null;
        }
    }

    public async Task OnActionExecutionAsync(ActionExecutingContext context, ActionExecutionDelegate next)
    {
        if (context.ActionDescriptor is not ControllerActionDescriptor descriptor ||
            Target(descriptor, context.ActionArguments) is not Guid id)
        {
            await next();
            return;
        }
        var principal = context.HttpContext.User;
        if (id == Guid.Empty || principal.Identity?.IsAuthenticated != true || principal.GetIsApiKey() ||
            users.GetUserById(principal.GetUserId()) is not { } user ||
            library.GetItemById(id) is not { } item || !item.CanDelete(user))
        {
            context.Result = new ForbidResult();
            return;
        }
        if (item is not MediaBrowser.Controller.Entities.TV.Episode ||
            !item.GetDeletePaths().Select(x => x.FullName).SequenceEqual(new[] { item.Path }))
        {
            context.Result = new ForbidResult();
            return;
        }
        var operation = Guid.NewGuid();
        bool dispatched = false;
        try
        {
            await Exchange("/run/media-custody.sock", principal.GetUserId(), id, operation, item.Path,
                async () =>
                {
                    dispatched = true;
                    var result = await next();
                    if (result.Exception != null || result.Canceled) return "unknown";
                    return result.Result switch
                    {
                        NoContentResult => "success",
                        ForbidResult or UnauthorizedResult or UnauthorizedObjectResult or
                            BadRequestResult or NotFoundResult => "failure",
                        _ => "unknown"
                    };
                });
        }
        catch (Exception error) when (error is IOException or SocketException or
            OperationCanceledException or JsonException or InvalidDataException)
        {
            logger.LogError("Unconfirmed custody operation {EventId}", operation);
            if (!dispatched) context.Result = new StatusCodeResult(503);
            else throw;
        }
    }

    // One connection owns one preview and one result; never reconnect and
    // replay the controller action if the response is lost.
    internal static async Task Exchange(string socket, Guid actor, Guid item, Guid operation,
        string path, Func<Task<string>> action)
    {
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(30));
        using var client = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
        await client.ConnectAsync(new UnixDomainSocketEndPoint(socket), deadline.Token);
        using var stream = new NetworkStream(client);
        using var reader = new StreamReader(stream);
        async Task Send(string message) =>
            await stream.WriteAsync(Encoding.UTF8.GetBytes(message + "\n"), deadline.Token);
        await Send($"{actor:D} {item:D} {operation:D}");
        using var response = JsonDocument.Parse(await reader.ReadLineAsync(deadline.Token) ?? "{}");
        var preview = response.RootElement;
        if (preview.GetProperty("item").GetGuid() != item || preview.GetProperty("actor").GetGuid() != actor ||
            preview.GetProperty("eventId").GetGuid() != operation || preview.GetProperty("files").GetInt32() != 1 ||
            preview.GetProperty("path").GetString() != path)
            throw new InvalidDataException("preview mismatch");
        await Send(preview.GetProperty("token").GetGuid().ToString("D"));
        if (await reader.ReadLineAsync(deadline.Token) != "ready") throw new InvalidDataException();
        await Send(await action());
        if (await reader.ReadLineAsync(deadline.Token) != "ok") throw new InvalidDataException();
    }
}
