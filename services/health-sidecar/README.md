# App de monitoreo y alertas diarias de mediciones personalizada de Salud - Health-Sidecar

**Autor:** _Edgar Camilo Vargas Aldana_ · **Asignatura:** Cloud Computing: Fundamentos e Infraestructuras

---

## 1. Qué es

Es un contenedor genérico de healthcheck que se despliega **junto a cada microservicio** (patrón *sidecar*). Comparte su red, por lo que lo ve en `127.0.0.1:8080`, y comprueba el servicio y sus dependencias **sin modificar su código**. La misma imagen sirve para los cuatro: solo cambian las variables de entorno.

```
┌──────────── misma red (localhost) ────────────┐
│  microservicio :8080  ◄──GET──  sidecar :8081 │──► dependencias (FHIR, Redis, colas, SMTP...)
└───────────────────────────────────────────────┘
```

### Endpoints (puerto 8081)

| Ruta | Qué comprueba | Quién la usa |
|---|---|---|
| `/health/live` | Que el propio sidecar está vivo | Probes de arranque y *liveness* en Azure |
| `/health/ready` | Que el microservicio responde | Probe de *readiness* en Azure |
| `/health` | El microservicio **y sus dependencias** | `HEALTHCHECK` de Docker y consulta manual |

Responden `200` si todo está sano. `/health/ready` y `/health` responden `503` si algo falla:

```json
{
  "servicio": "servicio-evaluacion-mediciones",
  "estado": "degradado",
  "comprobaciones": [
    { "destino": "http://127.0.0.1:8080/", "ok": true, "ms": 4, "error": null },
    { "destino": "tcp://redis:6379", "ok": false, "ms": 3001, "error": "Sin respuesta en 3 s" }
  ],
  "fecha": "2026-12-22T10:00:00Z"
}
```

`/health/ready` no mira las dependencias a propósito: si cae FHIR, no tiene sentido sacar de servicio también a todos los que lo usan. Además, en Azure los servicios escalan a cero, y una dependencia dormida haría fallar el despliegue.

### Variables de entorno

| Variable | Descripción |
|---|---|
| `SERVICE_NAME` | Nombre del microservicio (informativo) |
| `SERVICE_CHECK` | Destino del microservicio. Por defecto `http://127.0.0.1:8080/` |
| `DEPENDENCY_CHECKS` | Dependencias separadas por `;` |

Un destino `http(s)://` está sano si responde con un código menor que 500; un destino `tcp://host:puerto`, si acepta la conexión. Una comprobación TCP no valida credenciales, solo que se llega al puerto. Cada una tiene 3 segundos de límite.

### Qué comprueba cada sidecar

| Microservicio | Dependencias |
|---|---|
| `servicio-gestion-pacientes` | `fhir-service` |
| `servicio-ingesta-mediciones` | `fhir-service`, colas y (solo en Azure) Event Hubs |
| `servicio-evaluacion-mediciones` | `servicio-gestion-pacientes`, Redis y colas |
| `servicio-alertas` | `servicio-gestion-pacientes`, colas, servidor SMTP y base de datos de alertas (por HTTP, `/api/v1/health/registro`) |

## 2. Uso en local

Los sidecars están en `services/docker-compose.yml` y se levantan con el resto. No hay que añadir nada a un `.env` existente: los puertos tienen valor por defecto.

```powershell
cd services
docker compose up -d --build
docker compose ps
```

En `docker compose ps`, cada `<servicio>-health` aparece como `healthy` cuando el servicio y sus dependencias responden. Al principio es normal que alguno no lo esté mientras HAPI crea sus tablas.

| Microservicio | Healthcheck |
|---|---|
| `servicio-gestion-pacientes` | http://localhost:8091/health |
| `servicio-ingesta-mediciones` | http://localhost:8092/health |
| `servicio-alertas` | http://localhost:8094/health |
| `servicio-evaluacion-mediciones` | Sin puerto: solo está en `red-datos`, que es una red aislada |

```powershell
curl.exe -i http://localhost:8091/health

# evaluación se consulta desde dentro de su sidecar
docker compose exec servicio-evaluacion-mediciones-health wget -qO- http://127.0.0.1:8081/health
```

`wget` no muestra el JSON cuando la respuesta es `503`. En ese caso, el destino que falla está en los logs (se escribe una línea cada vez que un destino cambia de estado):

```powershell
docker compose logs servicio-evaluacion-mediciones-health
```

### Probar un fallo

```powershell
docker compose stop redis
docker compose logs -f servicio-evaluacion-mediciones-health   # tcp://redis:6379 no responde
docker compose start redis                                     # vuelve a estar sano
```

> **Nota:** el sidecar usa la red del contenedor del microservicio. Si ese contenedor se reinicia por su cuenta (por ejemplo, tras un fallo), el sidecar puede quedarse con la red anterior y marcarlo como caído. Se corrige con `docker compose restart <servicio>-health`. En Azure no ocurre, porque la red es de la réplica completa.

## 3. Uso en Azure

En Azure Container Apps el sidecar es un segundo contenedor (`health-sidecar`) dentro de cada Container App, definido en [`infrastructure/servicios.tf`](../../infrastructure/servicios.tf). Los contenedores de una réplica comparten `localhost`. Azure ignora el `HEALTHCHECK` del Dockerfile y usa las probes declaradas en Terraform: una revisión nueva no recibe tráfico hasta que `/health/ready` responde `200`.

### Desplegar

1. Al integrar en `main`, el CI publica `ghcr.io/edgarvargas-ugr/cc-2627-practica-edgarvargas/health-sidecar`.
2. **Solo la primera vez:** comprobar que el paquete es **público** en GHCR (*Packages → health-sidecar → Package settings → Change visibility*). Las Container Apps descargan las imágenes sin credenciales. Si no es público, el CD se detiene en `preparar`, antes de tocar Azure.
3. Ejecutar el CD con `CD_INFRA = true`, porque el sidecar es un cambio de infraestructura. También se puede aplicar a mano:

   ```powershell
   cd infrastructure
   terraform plan -out main.tfplan
   terraform apply main.tfplan
   ```

El CD solo actualiza la imagen del microservicio. La versión del sidecar la fija la variable de Terraform `health_sidecar_tag` (`latest` por defecto); para una versión inmutable se usa `sha-<commit>`.

### Healthcheck agregado con APIM (`crear_apim = true`)

`GET {apim}/health` llama **en paralelo** a los cuatro microservicios y arma una única respuesta. Está definido en [`infrastructure/apim-health.tf`](../../infrastructure/apim-health.tf).

```
cliente ──► APIM /health ──┬──► gestion    /api/v1/health ──► sidecar :8081/health
                           ├──► ingesta    /api/v1/health ──► sidecar
                           ├──► evaluacion /api/v1/health ──► sidecar
                           └──► alertas    /api/v1/health ──► sidecar
```

El sidecar solo escucha en `localhost`, así que cada microservicio tiene una Function `Salud` (`GET /api/v1/health`) que devuelve lo que este calcula. Exige `x-functions-key`; el APIM la añade, y el cliente solo usa su clave de suscripción:

```powershell
cd infrastructure
$url = terraform output -raw apim_health_url
$key = terraform output -raw apim_subscription_key
curl.exe -i $url -H "Ocp-Apim-Subscription-Key: $key"
```

Responde `200` si todos están sanos y `503` si alguno falla. Un servicio que no contesta aparece como `sin respuesta` y no impide ver los demás:

```json
{
  "estado": "degradado",
  "fecha": "2026-12-22T10:00:00.0000000Z",
  "servicios": {
    "alertas": { "servicio": "servicio-alertas", "estado": "sano", "comprobaciones": [] },
    "evaluacion": { "estado": "sin respuesta" },
    "gestion": { "servicio": "servicio-gestion-pacientes", "estado": "sano", "comprobaciones": [] },
    "ingesta": { "servicio": "servicio-ingesta-mediciones", "estado": "sano", "comprobaciones": [] }
  }
}
```

(`comprobaciones` se muestra vacío para abreviar.)

- La consulta **despierta** los servicios escalados a cero: la primera puede tardar hasta un minuto y dar `503`. Un monitor que la llame cada pocos minutos los mantendría encendidos, con su coste.
- El ingress de `servicio-evaluacion-mediciones` y `servicio-alertas` **solo admite la IP del APIM** en este modo; el resto recibe `403`.

### Healthcheck individual, sin APIM (`crear_apim = false`)

No hay healthcheck agregado: cada uno de los cuatro microservicios se consulta por su propia URL, con la clave de las Functions (`functions_master_key`).

```powershell
cd infrastructure
terraform output health_urls     # URL de cada servicio

$clave = "<functions_master_key>"
$urls = terraform output -json health_urls | ConvertFrom-Json
curl.exe -i $urls.gestion    -H "x-functions-key: $clave"
curl.exe -i $urls.ingesta    -H "x-functions-key: $clave"
curl.exe -i $urls.evaluacion -H "x-functions-key: $clave"
curl.exe -i $urls.alertas    -H "x-functions-key: $clave"
```

Sin la clave responden `401`. Con `crear_apim = true` estas URLs siguen funcionando para gestión e ingesta; evaluación y alertas solo atienden al APIM.

### Consultar un sidecar con la CLI

El puerto 8081 **no se expone a internet**: el ingress solo publica el 8080. Tiene que haber una réplica activa (los servicios escalan a cero, así que antes hay que enviarles una petición o un mensaje):

```powershell
# Estado completo, con dependencias
az containerapp exec -g app-salud-cc -n servicio-gestion-pacientes --container health-sidecar `
  --command "wget -qO- http://127.0.0.1:8081/health"

# Logs del sidecar: qué destino falla
az containerapp logs show -g app-salud-cc -n servicio-gestion-pacientes --container health-sidecar --tail 50

# Estado de las revisiones según las probes
az containerapp revision list -g app-salud-cc -n servicio-gestion-pacientes `
  --query "[].{revision:name, salud:properties.healthState, replicas:properties.replicas}" -o table
```

Si `fhir-service` está escalado a cero, la primera consulta a `/health` puede dar `503`: esa misma petición lo despierta y basta con repetirla cuando arranque.

### Coste

Cada sidecar reserva 0.25 vCPU y 0.5 GiB, que se suman a los 0.5 vCPU y 1 GiB del microservicio mientras la réplica está activa. Con cero réplicas no consume.

---
