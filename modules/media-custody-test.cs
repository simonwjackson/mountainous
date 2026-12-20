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
    public static async System.Threading.Tasks.Task Main(string[] args)
    {
        if (typeof(CustodyPlugin).Namespace != "MediaCustody") throw new Exception("plugin namespace missing");
        if (args.Length != 0)
        {
            bool called = false;
            await CustodyFilter.Exchange(args[0], Guid.Parse(args[1]), Guid.Parse(args[2]),
                Guid.Parse(args[3]), args[4], () => { called = true; return System.Threading.Tasks.Task.FromResult("failure"); });
            if (!called) throw new Exception("controller not called");
            return;
        }
        var services = new ServiceCollection();
        var report = typeof(LibraryController).GetMethod(nameof(LibraryController.PostUpdatedMedia))!;
        var route = report.GetCustomAttributes(typeof(HttpPostAttribute), true)
            .Cast<HttpPostAttribute>().Single().Template;
        if (route != "Library/Media/Updated") throw new Exception("changed media report route");
        var update = System.Text.Json.JsonSerializer.Deserialize<Jellyfin.Api.Models.LibraryDtos.MediaUpdateInfoDto>(
            """{"Updates":[{"Path":"/tv/fixture.mkv","UpdateType":"Deleted"}]}""")!.Updates.Single();
        if (update.Path != "/tv/fixture.mkv" || update.UpdateType?.ToString() != "Deleted")
            throw new Exception("changed media report payload");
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
            var arguments = new Dictionary<string,object?> { [method.GetParameters().Single().Name!] =
                name == "DeleteItem" ? item : new[] { item } };
            var descriptor = new ControllerActionDescriptor { MethodInfo = method };
            if (CustodyFilter.Target(descriptor, arguments) != item) throw new Exception(name);
            arguments["ids"] = new[] { item, Guid.NewGuid() };
            if (name == "DeleteItems" && CustodyFilter.Target(descriptor, arguments) != Guid.Empty)
                throw new Exception("bulk deletion not refused");
        }
        Console.WriteLine("Jellyfin MVC registration and both delete signatures verified");
    }
}
