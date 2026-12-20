using System.IO;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.AspNetCore.Mvc.Filters;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Routing;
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
            await Exchange(args[0], Guid.Parse(args[1]), Guid.Parse(args[2]),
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
            var action = new ActionContext(new DefaultHttpContext(), new RouteData(), descriptor);
            var context = new ActionExecutingContext(action, new List<IFilterMetadata>(), arguments, new object());
            await new CustodyFilter().OnActionExecutionAsync(context, () => throw new Exception("unsafe dispatch"));
            if (context.Result is not StatusCodeResult { StatusCode: 403 }) throw new Exception(name);
        }
        Console.WriteLine("Both Jellyfin delete methods refused before dispatch");
    }

    // Protocol test client only. Never included in the plugin DLL.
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
