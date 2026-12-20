using System;
using System.Collections.Generic;
using System.IO;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using Jellyfin.Api.Controllers;
using Jellyfin.Api.Extensions;
using MediaBrowser.Common.Plugins;
using MediaBrowser.Controller;
using MediaBrowser.Controller.Library;
using MediaBrowser.Controller.Plugins;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Controllers;
using Microsoft.AspNetCore.Mvc.Filters;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;

namespace MediaCustody;

public sealed class CustodyPlugin : BasePlugin
{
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
        var operation = Guid.NewGuid();
        if (!await Notify("begin", id, operation))
        {
            context.Result = new StatusCodeResult(503);
            return;
        }
        var result = await next();
        // Do not retry or drop a hold on an exception or indeterminate outcome.
        if (result.Exception != null || result.Canceled) return;
        if (result.Result is NoContentResult)
            await Notify("success", id, operation);
        else if (result.Result is ForbidResult or UnauthorizedResult or UnauthorizedObjectResult or BadRequestResult or NotFoundResult)
            await Notify("failure", id, operation);
        else
            logger.LogWarning("Unconfirmed Jellyfin deletion {EventId}; hold retained", operation);
    }

    private async Task<bool> Notify(string action, Guid item, Guid operation)
    {
        try
        {
            using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(10));
            using var client = new Socket(AddressFamily.Unix, SocketType.Stream, ProtocolType.Unspecified);
            await client.ConnectAsync(new UnixDomainSocketEndPoint("/run/media-custody.sock"), deadline.Token);
            using var stream = new NetworkStream(client);
            await stream.WriteAsync(Encoding.ASCII.GetBytes($"{action} {item:D} {operation:D}\n"), deadline.Token);
            using var reader = new StreamReader(stream);
            if (await reader.ReadLineAsync(deadline.Token) == "ok") return true;
        }
        catch (Exception error) when (error is IOException or SocketException or OperationCanceledException) { }
        logger.LogError("Deletion custody {EventId} failed at {Stage}", operation, action);
        return false;
    }
}
