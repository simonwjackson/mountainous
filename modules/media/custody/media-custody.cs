using System;
using System.Threading.Tasks;
using Jellyfin.Api.Controllers;
using MediaBrowser.Common.Configuration;
using MediaBrowser.Common.Plugins;
using MediaBrowser.Model.Plugins;
using MediaBrowser.Model.Serialization;
using MediaBrowser.Controller;
using MediaBrowser.Controller.Plugins;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Controllers;
using Microsoft.AspNetCore.Mvc.Filters;
using Microsoft.Extensions.DependencyInjection;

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
public sealed class CustodyFilter : IAsyncActionFilter
{
    public Task OnActionExecutionAsync(ActionExecutingContext context, ActionExecutionDelegate next)
    {
        // Jellyfin unlinks by path, not by the identity pinned at authorization.
        // Never grant or dispatch either route, even for a single episode.
        if (context.ActionDescriptor is ControllerActionDescriptor descriptor &&
            descriptor.MethodInfo.DeclaringType == typeof(LibraryController) &&
            descriptor.MethodInfo.Name is nameof(LibraryController.DeleteItem) or nameof(LibraryController.DeleteItems))
        {
            context.Result = new StatusCodeResult(403);
            return Task.CompletedTask;
        }
        return next();
    }
}
