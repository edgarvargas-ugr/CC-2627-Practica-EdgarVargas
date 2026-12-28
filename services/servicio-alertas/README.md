# App de monitoreo y alertas diarias de mediciones personalizada de Salud - Servicio-Alertas

**Autor:** _Edgar Camilo Vargas Aldana_ · **Asignatura:** Cloud Computing: Fundamentos e Infraestructuras

---

## 1. Arquitectura

### Componentes

| Componente | Responsabilidad | Almacenamiento |
|---|---|---|
| `servicio-alertas` | Recibe las alertas publicadas por `servicio-evaluacion-mediciones`, busca el grupo (`CareTeam`) del paciente y envía por email el aviso a los miembros que tengan correo registrado; en C# | PostgreSQL (base `alertas`), opcional: registro de las alertas enviadas |

## 2. Especificación de la mensajería

El envío de alertas se activa por mensajes de cola (Azure Functions con `QueueTrigger`). Las alertas enviadas se consultan por HTTP.

### Dependencias

| Dependencia | Uso |
|---|---|
| Cola de mensajes (Azure Storage Queues; en local, Azurite) | Se consume `alertar` |
| `servicio-gestion-pacientes` | Se consulta el grupo del paciente (`CareTeam/{pacienteId}`) y cada uno de sus miembros (`Patient`, `Practitioner`, `RelatedPerson`) para obtener su email |
| Servidor SMTP (Gmail, gratuito) | Envío del correo de alerta |
| PostgreSQL (opcional) | Registro de las alertas enviadas |

Según la documentación de Microsoft este sería el endpoint para manejo local de Azurite

`AzureWebJobsStorage=DefaultEndpointsProtocol=http;AccountName=devstoreaccount1;AccountKey=Eby8vdM02xNOcqFlqUwJPLlmEtlCDXJ1OUzFT50uSRZ6IFsuFq2UVErCz4I6tq/K1SZFPTOtr/KBHBeksoGMGw==;BlobEndpoint=http://host.docker.internal:11000/devstoreaccount1;QueueEndpoint=http://host.docker.internal:11001/devstoreaccount1;TableEndpoint=http://host.docker.internal:11002/devstoreaccount1;`

### servicio-alertas

| Cola | Sentido | Descripción |
|---|---|---|
| `alertar` | Entrada (trigger) | Mensaje publicado por `servicio-evaluacion-mediciones` cuando el paciente acumula 3 o más mediciones fuera de rango en 3 minutos |

Mensaje de entrada (`alertar`):

```json
{
	"pacienteId": "DNI11111",
	"spo2": 62,
	"frecuenciaCardiaca": 72,
	"fecha": "2026-11-10T20:28:00+00:00",
	"umbrales": { "spo2Min": 90, "fcMin": 50, "fcMax": 110 },
	"medicionesFueraDeRango": 3
}
```

Los miembros del grupo deben tener el email registrado en `telecom`, por ejemplo:

```json
{
	"resourceType": "RelatedPerson",
	"id": "DNI44444",
	"telecom": [ { "system": "email", "value": "familiar@correo.com", "use": "work" } ]
}
```

### Flujo de alertamiento

1. Se recibe el mensaje de la cola `alertar`.
2. Se consulta el grupo del paciente (`CareTeam/{pacienteId}`). Si no existe, se registra un aviso y el mensaje se descarta.
3. Se consulta cada miembro del grupo y se toman los `telecom` con `system = email`. Los miembros sin email se omiten y los correos repetidos se eliminan.
4. Si **ningún** miembro tiene email se lanza un error (la cola reintenta y, tras agotar los intentos, el mensaje pasa a `alertar-poison`).
5. Si al menos uno tiene email, se envía **un único correo** a todos los destinatarios con el paciente, la última medición, los umbrales y el número de mediciones fuera de rango. Si el envío falla se lanza el error y la cola reintenta.
6. Con el correo ya enviado, se guarda la alerta en la base de datos. Si no está configurada o no responde, se continúa sin error.

### Registro de alertas enviadas

La base de datos es **opcional** y nunca afecta al envío:

- Sin `ALERTAS_DB_HOST` el servicio funciona igual, sin guardar nada.
- Si la base falla o no responde (máximo 10 segundos), se escribe un aviso en el log y el mensaje se da por procesado. No se reintenta, porque la cola enviaría el correo otra vez; esa alerta queda sin registrar.
- La tabla `alertas` se crea sola en el primer uso.
- El sidecar la comprueba por HTTP (`/api/v1/health/registro`). Si falla, `/health` responde `503` (degradado), pero `/health/ready` no cambia y los correos se siguen enviando.

| Columna | Contenido |
|---|---|
| `id` | Identificador de la fila |
| `mensaje_id` | Id del mensaje de la cola (único: un mensaje repetido no duplica la fila) |
| `paciente_id` | Paciente |
| `spo2`, `frecuencia_cardiaca` | Última medición |
| `spo2_min`, `fc_min`, `fc_max` | Umbrales aplicados |
| `mediciones_fuera_de_rango` | Mediciones fuera de rango en los últimos 3 minutos |
| `fecha_medicion`, `fecha_envio` | Fechas en UTC |
| `destinatarios` | Número de destinatarios. No se guardan sus correos (minimización de datos, RGPD) |

### Consulta de alertas de un paciente

`GET /api/v1/Patient/{id}/alertas` (header `x-functions-key`) devuelve cuándo se enviaron alertas por un paciente, de la más reciente a la más antigua.

| Parámetro | Descripción |
|---|---|
| `desde`, `hasta` | Opcionales. Filtran por fecha de envío en UTC (`2026-11-01` o ISO 8601). `hasta` solo con fecha incluye todo el día |
| `limite` | Opcional. De 1 a 500; por defecto 100 |

```powershell
# Local
curl.exe -H "x-functions-key: <FUNCTIONS_MASTER_KEY>" "http://localhost:8083/api/v1/Patient/DNI11111/alertas?desde=2026-11-01"
# Azure, a través del APIM
curl.exe -H "Ocp-Apim-Subscription-Key: <clave>" "https://<apim>.azure-api.net/alertas/Patient/DNI11111/alertas"
```

```json
{
	"pacienteId": "DNI11111",
	"cantidad": 1,
	"alertas": [
		{
			"id": 1,
			"fechaEnvio": "2026-11-10T20:28:07.51Z",
			"fechaMedicion": "2026-11-10T20:28:00Z",
			"spo2": 62,
			"frecuenciaCardiaca": 72,
			"umbrales": { "spo2Min": 90, "fcMin": 50, "fcMax": 110 },
			"medicionesFueraDeRango": 3,
			"destinatarios": 2
		}
	]
}
```

| Código | Cuándo |
|---|---|
| `200` | Consulta correcta. Sin alertas, `cantidad` es 0 (no se comprueba que el paciente exista) |
| `400` | `desde` o `hasta` no son válidos |
| `401` | Falta la clave o no es correcta |
| `503` | La base de datos no está configurada o no responde. El envío de correos no se ve afectado |

También se puede mirar la tabla en local (desde `services/`):

```powershell
docker compose exec bd-alertas psql -U alertas_user -d alertas -c "SELECT * FROM alertas ORDER BY id DESC LIMIT 10"
```

### Configuración

| Variable | Descripción |
|---|---|
| `AzureWebJobsStorage` | Conexión al Storage / Azurite donde viven las colas |
| `SERVICIO_GESTION_PACIENTES` | URL base del servicio de gestión de pacientes |
| `PACIENTES_FUNCTIONS_KEY` | Clave enviada en el header `x-functions-key` hacia gestión de pacientes |
| `SMTP_USER` | Cuenta de correo remitente (Gmail) |
| `SMTP_PASSWORD` | Contraseña de aplicación de Gmail (https://myaccount.google.com/apppasswords, requiere verificación en dos pasos) |
| `SMTP_HOST` | Opcional. Servidor SMTP (por defecto `smtp.gmail.com`) |
| `SMTP_PORT` | Opcional. Puerto SMTP con STARTTLS (por defecto `587`) |
| `ALERTAS_DB_HOST` | Opcional. Servidor PostgreSQL; sin él no se guardan las alertas |
| `ALERTAS_DB_PORT`, `ALERTAS_DB_NAME` | Opcionales. Por defecto `5432` y `alertas` |
| `ALERTAS_DB_USER`, `ALERTAS_DB_PASSWORD` | Credenciales de la base de datos |
| `ALERTAS_DB_SSLMODE` | Opcional. `Prefer` por defecto; en Azure, `Require` |
| `APPLICATIONINSIGHTS_CONNECTION_STRING` | Opcional. Habilita la telemetría |

## 3. Gestión del proyecto
- **Estrategia de ramas:** `main` protegida; el trabajo se integra mediante *feature branches* (`feature/<servicio>-<descripcion>`) y Pull Requests.
- **Commits semánticos:** `feat:`, `fix:`, `docs:`, `refactor:`, con ámbito opcional, por ejemplo `feat(ingestion): valida lecturas fuera de rango`.
- **Tablero:** GitHub Projects con vistas agrupadas por Milestones.
- **Historias de usuario:** registradas como Issues con la etiqueta `user-story`, criterios de aceptación y checklist técnico.
- **Plantillas:** `.github/ISSUE_TEMPLATE/user_story.md` y `.github/PULL_REQUEST_TEMPLATE.md`.

## 4. Implementación

Primero se construye la imagen basado en el Dockerfile para ello se sugiere el siguiente comando

```docker build -t servicio-alertas . ```

Una vez ello se levanta el contenedor de la siguiente forma.

```docker run -d --name servicio-alertas `
  -p 8087:8080 `
  -e "AzureWebJobsStorage=DefaultEndpointsProtocol=http;AccountName=devstoreaccount1;AccountKey=Eby8vdM02xNOcqFlqUwJPLlmEtlCDXJ1OUzFT50uSRZ6IFsuFq2UVErCz4I6tq/K1SZFPTOtr/KBHBeksoGMGw==;BlobEndpoint=http://host.docker.internal:11000/devstoreaccount1;QueueEndpoint=http://host.docker.internal:11001/devstoreaccount1;TableEndpoint=http://host.docker.internal:11002/devstoreaccount1;" `
  -e SERVICIO_GESTION_PACIENTES=http://host.docker.internal:8081/api/v1/ `
  -e PACIENTES_FUNCTIONS_KEY=clave-master-cc-ugr `
  -e SMTP_USER=tu-cuenta@gmail.com `
  -e "SMTP_PASSWORD=abcd efgh ijkl mnop" `
  -e AzureWebJobsSecretStorageType=Files `
  servicio-alertas```

### Pruebas

```powershell
dotnet test servicio-alertas.Tests
```

Las pruebas que guardan en PostgreSQL se omiten si no se definen `PRUEBAS_DB_HOST`, `PRUEBAS_DB_PORT`, `PRUEBAS_DB_NAME`, `PRUEBAS_DB_USER` y `PRUEBAS_DB_PASSWORD`. En el CI se ejecutan siempre, contra una base desechable.

---

## Healthcheck (patrón sidecar)

El contenedor `servicio-alertas-health` acompaña a este servicio y comprueba que responde, además de `servicio-gestion-pacientes`, la cola, el servidor SMTP y la base de datos de alertas. Con el entorno levantado mediante `docker compose` (desde `services/`):

```powershell
curl.exe http://localhost:8094/health
```

En Azure se consulta con `GET /api/v1/health` (header `x-functions-key`). Si hay APIM, el ingress del servicio solo admite la IP del APIM; sin APIM se consulta directamente.

Detalle de los endpoints y uso en Azure: [`health-sidecar/README.md`](../health-sidecar/README.md).
