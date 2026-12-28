// Sidecar genérico de healthcheck.
// Se despliega junto a cada microservicio, comparte su red (localhost)
// y comprueba el servicio y sus dependencias sin tocar su código.
//
// Configuración por variables de entorno:
//   SERVICE_NAME       = nombre del microservicio (solo informativo)
//   SERVICE_CHECK      = destino del propio microservicio (por defecto http://127.0.0.1:8080/)
//   DEPENDENCY_CHECKS  = dependencias a comprobar, separadas por ';'
//
// Formato de los destinos:
//   http(s)://...      -> petición GET, sano si responde con un código menor que 500
//   tcp://host:puerto  -> sano si el puerto acepta la conexión
using System.Collections.Concurrent;
using System.Diagnostics;
using System.Net.Sockets;

var builder = WebApplication.CreateBuilder(args);
builder.Services.AddHttpClient("checks", c => c.Timeout = TimeSpan.FromSeconds(3));
// Sin esto HttpClient escribe varias líneas de log por cada comprobación
builder.Logging.AddFilter("System.Net.Http.HttpClient", LogLevel.Warning);
var app = builder.Build();

var serviceName = Environment.GetEnvironmentVariable("SERVICE_NAME") ?? "desconocido";
var servicio = new Uri(Environment.GetEnvironmentVariable("SERVICE_CHECK") ?? "http://127.0.0.1:8080/");
var dependencias = (Environment.GetEnvironmentVariable("DEPENDENCY_CHECKS") ?? "")
    .Split(';', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
    .Select(c => new Uri(c))
    .ToList();

// Último estado de cada destino: solo se escribe en el log cuando cambia
var ultimoEstado = new ConcurrentDictionary<string, bool>();

// Liveness: el propio sidecar está vivo.
app.MapGet("/health/live", () => Results.Ok(new { servicio = serviceName, estado = "vivo" }));

// Readiness: el microservicio responde. No mira las dependencias: si una cae (o está
// escalada a cero), sacar de servicio a todos los que la usan extendería el fallo.
app.MapGet("/health/ready", (IHttpClientFactory factory) => Responder([servicio], factory));

// Estado completo: el microservicio y sus dependencias.
app.MapGet("/health", (IHttpClientFactory factory) => Responder([servicio, .. dependencias], factory));

app.Run();

async Task<IResult> Responder(List<Uri> destinos, IHttpClientFactory factory)
{
    var client = factory.CreateClient("checks");
    var resultados = await Task.WhenAll(destinos.Select(uri => Comprobar(uri, client)));

    foreach (var r in resultados)
        RegistrarCambio(r);

    var sano = resultados.All(r => r.Ok);
    var cuerpo = new
    {
        servicio = serviceName,
        estado = sano ? "sano" : "degradado",
        comprobaciones = resultados,
        fecha = DateTime.UtcNow
    };
    return Results.Json(cuerpo, statusCode: sano ? 200 : 503);
}

void RegistrarCambio(Resultado r)
{
    var conocido = ultimoEstado.TryGetValue(r.Destino, out var anterior);
    ultimoEstado[r.Destino] = r.Ok;
    if (conocido && anterior == r.Ok)
        return;

    if (r.Ok)
        app.Logger.LogInformation("{Servicio}: {Destino} sano ({Ms} ms)", serviceName, r.Destino, r.Ms);
    else
        app.Logger.LogWarning("{Servicio}: {Destino} no responde: {Error}", serviceName, r.Destino, r.Error);
}

static async Task<Resultado> Comprobar(Uri uri, HttpClient client)
{
    var sw = Stopwatch.StartNew();
    try
    {
        if (uri.Scheme == "tcp")
        {
            using var tcp = new TcpClient();
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(3));
            await tcp.ConnectAsync(uri.Host, uri.Port, cts.Token);
        }
        else
        {
            using var resp = await client.GetAsync(uri, HttpCompletionOption.ResponseHeadersRead);
            if ((int)resp.StatusCode >= 500)
                return new Resultado(uri.ToString(), false, sw.ElapsedMilliseconds, $"HTTP {(int)resp.StatusCode}");
        }
        return new Resultado(uri.ToString(), true, sw.ElapsedMilliseconds, null);
    }
    catch (OperationCanceledException)
    {
        return new Resultado(uri.ToString(), false, sw.ElapsedMilliseconds, "Sin respuesta en 3 s");
    }
    catch (Exception ex)
    {
        return new Resultado(uri.ToString(), false, sw.ElapsedMilliseconds, ex.Message);
    }
}

record Resultado(string Destino, bool Ok, long Ms, string? Error);
