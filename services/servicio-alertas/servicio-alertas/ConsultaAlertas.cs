using System.Globalization;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Azure.Functions.Worker;
using Microsoft.Extensions.Logging;

namespace servicio_alertas;

public class ConsultaAlertas(ILogger<ConsultaAlertas> logger, RegistroAlertas registro)
{
    [Function("ConsultarAlertasPaciente")]
    public async Task<IActionResult> Consultar(
        [HttpTrigger(AuthorizationLevel.Function, "get", Route = "Patient/{id}/alertas")] HttpRequest req, string id)
    {
        if (!LeerFecha(req.Query["desde"], finDelDia: false, out var desde))
            return Responder(400, "desde debe ser una fecha, por ejemplo 2026-11-01.");
        if (!LeerFecha(req.Query["hasta"], finDelDia: true, out var hasta))
            return Responder(400, "hasta debe ser una fecha, por ejemplo 2026-11-03.");
        if (desde > hasta)
            return Responder(400, "desde no puede ser posterior a hasta.");

        var limite = int.TryParse(req.Query["limite"], out var l) && l is > 0 and <= 500 ? l : 100;

        // A diferencia del envío, aquí la base de datos es imprescindible: sin ella no hay qué responder
        if (!registro.Habilitado)
            return Responder(503, "El registro de alertas no está configurado.");
        try
        {
            var alertas = await registro.ConsultarAsync(id, desde, hasta, limite, req.HttpContext.RequestAborted);
            return new OkObjectResult(new { pacienteId = id, cantidad = alertas.Count, alertas });
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "No se pudo consultar el registro de alertas");
            return Responder(503, "El registro de alertas no está disponible en este momento.");
        }
    }

    // La llama el sidecar de healthcheck por localhost, que no envía clave: por eso es anónima y no da detalles
    [Function("SaludRegistro")]
    public async Task<IActionResult> Salud(
        [HttpTrigger(AuthorizationLevel.Anonymous, "get", Route = "health/registro")] HttpRequest req)
    {
        if (!registro.Habilitado) return new OkObjectResult(new { estado = "no configurado" });
        try
        {
            await registro.ComprobarAsync(req.HttpContext.RequestAborted);
            return new OkObjectResult(new { estado = "sano" });
        }
        catch (Exception ex)
        {
            logger.LogWarning(ex, "La base de datos de alertas no responde");
            return new ObjectResult(new { estado = "degradado" }) { StatusCode = 503 };
        }
    }

    private static bool LeerFecha(string? texto, bool finDelDia, out DateTimeOffset? fecha)
    {
        fecha = null;
        if (string.IsNullOrWhiteSpace(texto)) return true;
        if (!DateTimeOffset.TryParse(texto, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var f)) return false;
        // Si solo trae la fecha, "hasta" incluye todo ese día
        fecha = finDelDia && texto.Length <= 10 && f.Year < 9999 ? f.AddDays(1).AddSeconds(-1) : f;
        return true;
    }

    private static ObjectResult Responder(int codigo, string motivo) =>
        new(new { motivos = new[] { motivo } }) { StatusCode = codigo };
}
