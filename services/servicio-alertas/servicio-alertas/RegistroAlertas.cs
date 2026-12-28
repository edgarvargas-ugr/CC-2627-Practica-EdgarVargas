using System.Globalization;
using System.Text.Json;
using Microsoft.Extensions.Logging;
using Npgsql;
using NpgsqlTypes;

namespace servicio_alertas;

// Guarda en PostgreSQL las alertas ya enviadas. Es opcional: sin ALERTAS_DB_HOST, o si la base de
// datos falla, el servicio sigue enviando correos. Por eso GuardarAsync nunca lanza excepciones:
// una excepción haría que la cola reintentara el mensaje y se repitiera el correo.
public sealed class RegistroAlertas : IAsyncDisposable
{
    private const string SqlTabla = """
        CREATE TABLE IF NOT EXISTS alertas (
            id                        bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
            mensaje_id                text NOT NULL UNIQUE,
            paciente_id               text NOT NULL,
            spo2                      double precision NOT NULL,
            frecuencia_cardiaca       double precision NOT NULL,
            spo2_min                  double precision NOT NULL,
            fc_min                    double precision NOT NULL,
            fc_max                    double precision NOT NULL,
            mediciones_fuera_de_rango integer NOT NULL,
            fecha_medicion            timestamptz NOT NULL,
            fecha_envio               timestamptz NOT NULL,
            destinatarios             integer NOT NULL
        );
        CREATE INDEX IF NOT EXISTS ix_alertas_paciente_fecha ON alertas (paciente_id, fecha_envio DESC)
        """;

    // mensaje_id es único: si la cola entrega dos veces el mismo mensaje no se duplica la fila
    private const string SqlInsertar = """
        INSERT INTO alertas (mensaje_id, paciente_id, spo2, frecuencia_cardiaca, spo2_min, fc_min, fc_max,
                             mediciones_fuera_de_rango, fecha_medicion, fecha_envio, destinatarios)
        VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11)
        ON CONFLICT (mensaje_id) DO NOTHING
        """;

    private const string SqlConsultar = """
        SELECT id, fecha_envio, fecha_medicion, spo2, frecuencia_cardiaca, spo2_min, fc_min, fc_max,
               mediciones_fuera_de_rango, destinatarios
        FROM alertas
        WHERE paciente_id = $1
          AND ($2 IS NULL OR fecha_envio >= $2)
          AND ($3 IS NULL OR fecha_envio <= $3)
        ORDER BY fecha_envio DESC
        LIMIT $4
        """;

    private static readonly TimeSpan TiempoMaximo = TimeSpan.FromSeconds(10);

    private readonly ILogger<RegistroAlertas> _logger;
    private readonly NpgsqlDataSource? _db;
    private readonly SemaphoreSlim _creacion = new(1, 1);
    private volatile bool _tablaLista;

    public RegistroAlertas(ILogger<RegistroAlertas> logger)
    {
        _logger = logger;

        var host = Environment.GetEnvironmentVariable("ALERTAS_DB_HOST");
        if (string.IsNullOrWhiteSpace(host))
        {
            _logger.LogInformation("Sin ALERTAS_DB_HOST: las alertas se envían pero no se guardan en base de datos");
            return;
        }

        try
        {
            _db = NpgsqlDataSource.Create(new NpgsqlConnectionStringBuilder
            {
                Host = host,
                Port = int.Parse(Variable("ALERTAS_DB_PORT", "5432"), CultureInfo.InvariantCulture),
                Database = Variable("ALERTAS_DB_NAME", "alertas"),
                Username = Environment.GetEnvironmentVariable("ALERTAS_DB_USER"),
                Password = Environment.GetEnvironmentVariable("ALERTAS_DB_PASSWORD"),
                SslMode = Enum.Parse<SslMode>(Variable("ALERTAS_DB_SSLMODE", "Prefer"), ignoreCase: true),
                Timeout = 5,
                CommandTimeout = 5,
                MaxPoolSize = 5 // en Azure el servidor es pequeño y se comparte con fhir-service
            });
        }
        catch (Exception ex)
        {
            _logger.LogWarning(ex, "Configuración ALERTAS_DB_* no válida: las alertas se envían pero no se guardan");
        }
    }

    public bool Habilitado => _db is not null;

    /// <summary>Devuelve true si la alerta quedó guardada (o ya lo estaba). Nunca lanza excepciones.</summary>
    public async Task<bool> GuardarAsync(string mensajeId, JsonElement mensaje, int destinatarios)
    {
        if (_db is null) return false;

        try
        {
            using var limite = new CancellationTokenSource(TiempoMaximo);
            await CrearTablaAsync(_db, limite.Token);

            var umbrales = mensaje.GetProperty("umbrales");
            var fecha = DateTimeOffset.Parse(mensaje.GetProperty("fecha").GetString()!,
                CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal);

            await using var cmd = _db.CreateCommand(SqlInsertar);
            foreach (var valor in new object[]
            {
                mensajeId,
                mensaje.GetProperty("pacienteId").GetString()!,
                mensaje.GetProperty("spo2").GetDouble(),
                mensaje.GetProperty("frecuenciaCardiaca").GetDouble(),
                umbrales.GetProperty("spo2Min").GetDouble(),
                umbrales.GetProperty("fcMin").GetDouble(),
                umbrales.GetProperty("fcMax").GetDouble(),
                mensaje.GetProperty("medicionesFueraDeRango").GetInt32(),
                fecha.ToUniversalTime(), // timestamptz solo admite UTC
                DateTimeOffset.UtcNow,
                destinatarios
            })
                cmd.Parameters.Add(new NpgsqlParameter { Value = valor });

            await cmd.ExecuteNonQueryAsync(limite.Token);
            return true;
        }
        catch (Exception ex)
        {
            _logger.LogWarning(ex, "La alerta {MensajeId} se envió pero no se pudo guardar en la base de datos", mensajeId);
            return false;
        }
    }

    /// <summary>Alertas enviadas a los contactos de un paciente, de la más reciente a la más antigua. Lanza si la base falla.</summary>
    public async Task<List<AlertaEnviada>> ConsultarAsync(
        string pacienteId, DateTimeOffset? desde, DateTimeOffset? hasta, int limite, CancellationToken ct = default)
    {
        if (_db is null) throw new InvalidOperationException("El registro de alertas no está configurado");

        using var tope = CancellationTokenSource.CreateLinkedTokenSource(ct);
        tope.CancelAfter(TiempoMaximo);
        await CrearTablaAsync(_db, tope.Token); // puede consultarse antes de que se haya enviado ninguna alerta

        await using var cmd = _db.CreateCommand(SqlConsultar);
        cmd.Parameters.Add(new NpgsqlParameter { Value = pacienteId });
        cmd.Parameters.Add(Fecha(desde));
        cmd.Parameters.Add(Fecha(hasta));
        cmd.Parameters.Add(new NpgsqlParameter { Value = limite });

        var alertas = new List<AlertaEnviada>();
        await using var fila = await cmd.ExecuteReaderAsync(tope.Token);
        while (await fila.ReadAsync(tope.Token))
            alertas.Add(new AlertaEnviada(
                fila.GetInt64(0), fila.GetDateTime(1), fila.GetDateTime(2), fila.GetDouble(3), fila.GetDouble(4),
                new Umbrales(fila.GetDouble(5), fila.GetDouble(6), fila.GetDouble(7)), fila.GetInt32(8), fila.GetInt32(9)));
        return alertas;

        static NpgsqlParameter Fecha(DateTimeOffset? f) =>
            new() { NpgsqlDbType = NpgsqlDbType.TimestampTz, Value = f is { } v ? v.ToUniversalTime() : DBNull.Value };
    }

    /// <summary>Comprueba la conexión a la base. Lanza si no responde. Menos de 3 s: es lo que espera el sidecar.</summary>
    public async Task ComprobarAsync(CancellationToken ct = default)
    {
        if (_db is null) return;
        using var tope = CancellationTokenSource.CreateLinkedTokenSource(ct);
        tope.CancelAfter(TimeSpan.FromSeconds(2.5));
        await using var cmd = _db.CreateCommand("SELECT 1");
        await cmd.ExecuteScalarAsync(tope.Token);
    }

    // En el primer uso y no al arrancar: así el servicio arranca aunque la base no esté disponible
    private async Task CrearTablaAsync(NpgsqlDataSource db, CancellationToken ct)
    {
        if (_tablaLista) return;

        // La cola procesa varios mensajes a la vez y dos CREATE TABLE simultáneos pueden chocar
        await _creacion.WaitAsync(ct);
        try
        {
            if (_tablaLista) return;
            await using var cmd = db.CreateCommand(SqlTabla);
            await cmd.ExecuteNonQueryAsync(ct);
            _tablaLista = true;
        }
        finally
        {
            _creacion.Release();
        }
    }

    private static string Variable(string nombre, string porDefecto) =>
        Environment.GetEnvironmentVariable(nombre) is { Length: > 0 } valor ? valor : porDefecto;

    public async ValueTask DisposeAsync()
    {
        if (_db is not null) await _db.DisposeAsync();
        _creacion.Dispose();
    }
}

public record Umbrales(double Spo2Min, double FcMin, double FcMax);

public record AlertaEnviada(
    long Id, DateTime FechaEnvio, DateTime FechaMedicion, double Spo2, double FrecuenciaCardiaca,
    Umbrales Umbrales, int MedicionesFueraDeRango, int Destinatarios);
