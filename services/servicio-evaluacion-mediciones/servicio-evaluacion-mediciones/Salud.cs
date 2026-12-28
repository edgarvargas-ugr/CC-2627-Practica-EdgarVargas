using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Azure.Functions.Worker;

namespace servicio_evaluacion_mediciones;

// Publica el estado que calcula el sidecar de healthcheck (services/health-sidecar), que solo
// escucha en localhost. La usa el APIM para armar el healthcheck agregado (infrastructure/apim-health.tf).
public class Salud
{
    private static readonly HttpClient Sidecar = new()
    {
        BaseAddress = new Uri("http://127.0.0.1:8081"),
        Timeout = TimeSpan.FromSeconds(10)
    };

    [Function("Salud")]
    public async Task<IActionResult> Consultar([HttpTrigger(AuthorizationLevel.Function, "get", Route = "health")] HttpRequest req)
    {
        try
        {
            using var resp = await Sidecar.GetAsync("/health", req.HttpContext.RequestAborted);
            return new ContentResult
            {
                StatusCode = (int)resp.StatusCode,
                ContentType = "application/json; charset=utf-8",
                Content = await resp.Content.ReadAsStringAsync()
            };
        }
        catch (Exception ex) when (ex is HttpRequestException or TaskCanceledException)
        {
            return new ObjectResult(new { servicio = "servicio-evaluacion-mediciones", estado = "degradado", error = "El sidecar de healthcheck no responde" })
            {
                StatusCode = StatusCodes.Status503ServiceUnavailable
            };
        }
    }
}
