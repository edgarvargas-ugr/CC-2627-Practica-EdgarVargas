using System.Text.Json;
using Microsoft.Extensions.Logging.Abstractions;
using Npgsql;
using Xunit;

namespace servicio_alertas.Tests;

// Las pruebas con base de datos real se omiten si no se define PRUEBAS_DB_HOST (en el CI siempre está)
public sealed class FactConBaseDeDatosAttribute : FactAttribute
{
    public FactConBaseDeDatosAttribute()
    {
        if (string.IsNullOrEmpty(Environment.GetEnvironmentVariable("PRUEBAS_DB_HOST")))
            Skip = "Necesita PostgreSQL: define PRUEBAS_DB_HOST, _PORT, _NAME, _USER y _PASSWORD";
    }
}

// Todas en una clase: xUnit las ejecuta en serie, porque comparten las variables de entorno del proceso
public sealed class RegistroAlertasTests : IDisposable
{
    private static readonly string[] Sufijos = ["HOST", "PORT", "NAME", "USER", "PASSWORD", "SSLMODE"];

    private static readonly JsonElement Mensaje = JsonDocument.Parse("""
        {
          "pacienteId": "DNI11111", "spo2": 62, "frecuenciaCardiaca": 72.5,
          "fecha": "2026-11-10T20:28:00+02:00",
          "umbrales": { "spo2Min": 90, "fcMin": 50, "fcMax": 110 },
          "medicionesFueraDeRango": 3
        }
        """).RootElement;

    public RegistroAlertasTests() => Limpiar();
    public void Dispose() => Limpiar();

    [Fact]
    public async Task SinConfiguracion_NoGuardaNiFalla()
    {
        await using var registro = Crear();
        Assert.False(await registro.GuardarAsync("m1", Mensaje, 1));
    }

    [Theory]
    [InlineData("PORT", "no-es-un-puerto")]
    [InlineData("SSLMODE", "inventado")]
    public async Task ConfiguracionNoValida_NoGuardaNiFalla(string sufijo, string valor)
    {
        Definir("HOST", "127.0.0.1");
        Definir(sufijo, valor);
        await using var registro = Crear();
        Assert.False(await registro.GuardarAsync("m1", Mensaje, 1));
    }

    [Fact]
    public async Task BaseInaccesible_NoGuardaNiFalla()
    {
        Definir("HOST", "127.0.0.1");
        Definir("PORT", "1"); // nadie escucha aquí
        Definir("USER", "alguien");
        await using var registro = Crear();
        Assert.False(await registro.GuardarAsync("m1", Mensaje, 1));
    }

    [FactConBaseDeDatos]
    public async Task ConBase_GuardaLosDatosDeLaAlerta()
    {
        UsarBaseDePruebas();
        var id = Guid.NewGuid().ToString();
        await using var registro = Crear();

        Assert.True(await registro.GuardarAsync(id, Mensaje, 2));

        await using var db = NpgsqlDataSource.Create(Conexion());
        await using var cmd = db.CreateCommand("""
            SELECT paciente_id, spo2, frecuencia_cardiaca, spo2_min, fc_min, fc_max,
                   mediciones_fuera_de_rango, fecha_medicion, destinatarios
            FROM alertas WHERE mensaje_id = $1
            """);
        cmd.Parameters.Add(new NpgsqlParameter { Value = id });
        await using var fila = await cmd.ExecuteReaderAsync();
        Assert.True(await fila.ReadAsync());
        Assert.Equal("DNI11111", fila.GetString(0));
        Assert.Equal([62, 72.5, 90, 50, 110], Enumerable.Range(1, 5).Select(fila.GetDouble));
        Assert.Equal(3, fila.GetInt32(6));
        Assert.Equal(new DateTime(2026, 11, 10, 18, 28, 0, DateTimeKind.Utc), fila.GetDateTime(7));
        Assert.Equal(2, fila.GetInt32(8));
    }

    [FactConBaseDeDatos]
    public async Task MensajeRepetido_NoDuplicaLaFila()
    {
        UsarBaseDePruebas();
        var id = Guid.NewGuid().ToString();
        await using var registro = Crear();

        // A la vez, como los entrega la cola
        var resultados = await Task.WhenAll(Enumerable.Range(0, 8).Select(_ => registro.GuardarAsync(id, Mensaje, 1)));

        Assert.All(resultados, Assert.True);
        await using var db = NpgsqlDataSource.Create(Conexion());
        await using var cmd = db.CreateCommand("SELECT count(*) FROM alertas WHERE mensaje_id = $1");
        cmd.Parameters.Add(new NpgsqlParameter { Value = id });
        Assert.Equal(1L, await cmd.ExecuteScalarAsync());
    }

    [FactConBaseDeDatos]
    public async Task Consultar_FiltraPorPacienteFechaYLimite()
    {
        UsarBaseDePruebas();
        var paciente = "DNI-" + Guid.NewGuid();
        await using var registro = Crear();
        Assert.Empty(await registro.ConsultarAsync(paciente, null, null, 100));

        var mensaje = JsonDocument.Parse(Mensaje.GetRawText().Replace("DNI11111", paciente)).RootElement;
        await registro.GuardarAsync(Guid.NewGuid().ToString(), mensaje, 1);
        await registro.GuardarAsync(Guid.NewGuid().ToString(), mensaje, 2);
        await registro.GuardarAsync(Guid.NewGuid().ToString(), Mensaje, 9); // otro paciente

        var ahora = DateTimeOffset.UtcNow;
        var todas = await registro.ConsultarAsync(paciente, null, null, 100);
        Assert.Equal([2, 1], todas.Select(a => a.Destinatarios)); // la más reciente primero
        Assert.Equal(new Umbrales(90, 50, 110), todas[0].Umbrales);
        Assert.Equal(2, (await registro.ConsultarAsync(paciente, ahora.AddMinutes(-5), ahora.AddMinutes(5), 100)).Count);
        Assert.Empty(await registro.ConsultarAsync(paciente, ahora.AddMinutes(5), null, 100));
        Assert.Empty(await registro.ConsultarAsync(paciente, null, ahora.AddMinutes(-5), 100));
        Assert.Single(await registro.ConsultarAsync(paciente, null, null, 1));
    }

    private static RegistroAlertas Crear() => new(NullLogger<RegistroAlertas>.Instance);

    private static void Definir(string sufijo, string? valor) =>
        Environment.SetEnvironmentVariable($"ALERTAS_DB_{sufijo}", valor);

    private static void Limpiar()
    {
        foreach (var s in Sufijos) Definir(s, null);
    }

    private static string? Prueba(string sufijo) => Environment.GetEnvironmentVariable($"PRUEBAS_DB_{sufijo}");

    private static void UsarBaseDePruebas()
    {
        foreach (var s in Sufijos) Definir(s, Prueba(s));
    }

    private static string Conexion() => new NpgsqlConnectionStringBuilder
    {
        Host = Prueba("HOST"),
        Port = int.Parse(Prueba("PORT") ?? "5432"),
        Database = Prueba("NAME"),
        Username = Prueba("USER"),
        Password = Prueba("PASSWORD")
    }.ConnectionString;
}
