using System;
using System.Collections.Generic;
using System.Linq;
using Jellyfin.Api.Controllers;
using Microsoft.AspNetCore.Mvc.Controllers;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Options;
using Microsoft.AspNetCore.Mvc;
using MediaBrowser.Controller.Plugins;

using MediaCustody;

class Regression
{
    public static void Main()
    {
        if (typeof(CustodyPlugin).Namespace != "MediaCustody") throw new Exception("plugin namespace missing");
        var services = new ServiceCollection();
        services.AddOptions();
        var registration = typeof(Regression).Assembly.GetTypes()
            .Single(t => typeof(IPluginServiceRegistrator).IsAssignableFrom(t));
        ((IPluginServiceRegistrator)Activator.CreateInstance(registration)!).RegisterServices(services, null!);
        var options = services.BuildServiceProvider().GetRequiredService<IOptions<MvcOptions>>();
        if (options.Value.Filters.Count != 1) throw new Exception("no global filter");
        var item = Guid.NewGuid();
        foreach (var name in new[] { "DeleteItem", "DeleteItems" })
        {
            var method = typeof(LibraryController).GetMethod(name)!;
            var args = new Dictionary<string,object?> { [method.GetParameters().Single().Name!] =
                name == "DeleteItem" ? item : new[] { item } };
            var descriptor = new ControllerActionDescriptor { MethodInfo = method };
            if (CustodyFilter.Target(descriptor, args) != item) throw new Exception(name);
            args["ids"] = new[] { item, Guid.NewGuid() };
            if (name == "DeleteItems" && CustodyFilter.Target(descriptor, args) != Guid.Empty)
                throw new Exception("bulk deletion not refused");
        }
        Console.WriteLine("Jellyfin MVC registration and both delete signatures verified");
    }
}
