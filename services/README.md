# App de monitoreo y alertas diarias de mediciones personalizada de Salud - Docker Compose (entorno local)

**Autor:** _Edgar Camilo Vargas Aldana_ · **Asignatura:** Cloud Computing: Fundamentos e Infraestructuras

---

## 1. Arquitectura

El archivo `services/docker-compose.yml` levanta todo el entorno local con un único comando: los microservicios propios, los servicios externos que estos necesitan, las bases de datos con almacenamiento persistente y las redes internas.

### Componentes

#### Servicios externos (imágenes oficiales, no tienen código propio)

| Servicio | Imagen | Responsabilidad | Almacenamiento |
|---|---|---|---|
| `bd-fhir` | `postgres:16-alpine` | Base de datos de `fhir-service` | Volumen `bd-fhir-data` |
| `bd-alertas` | `postgres:16-alpine` | Registro de las alertas enviadas por `servicio-alertas` (opcional para el servicio) | Volumen `bd-alertas-data` |
| `fhir-service` | `hapiproject/hapi` | Servidor FHIR R4 (HAPI) donde se persisten pacientes, grupos, umbrales y mediciones | `bd-fhir` |
| `redis` | `redis:7-alpine` | Caché con el conteo de mediciones fuera de rango por paciente | Volumen `redis-data` (persistencia AOF) |
| `azurite` | `mcr.microsoft.com/azure-storage/azurite` | Emulador de Azure Storage. Aporta las colas de mensajes (`mediciones-ingestadas`, `alertar`) y el almacenamiento que exigen las Azure Functions | Volumen `azurite-data` |

#### Microservicios propios (se construyen desde su `Dockerfile`)

| Servicio | Carpeta | Lenguaje | Responsabilidad |
|---|---|---|---|
| `servicio-gestion-pacientes` | `services/servicio-gestion-pacientes` | C# (Azure Functions, .NET 8) | Gestiona pacientes, familiares, médicos, grupos (`CareTeam`) y umbrales (`Goal`) sobre el servidor FHIR |
| `servicio-ingesta-mediciones` | `services/servicio-ingesta-mediciones` | C# (Azure Functions, .NET 8) | Recibe mediciones, las valida, las guarda como `Observation` y publica un evento en la cola |
| `servicio-evaluacion-mediciones` | `services/servicio-evaluacion-mediciones` | C# (Azure Functions, .NET 8) | Evalúa cada medición contra los umbrales y publica una alerta si hay 3 fuera de rango en 3 minutos |
| `servicio-alertas` | `services/servicio-alertas` | C# (Azure Functions, .NET 8) | Busca el grupo del paciente y envía el correo de alerta a los miembros que tengan email. Guarda las alertas enviadas en `bd-alertas` |

#### Portal web

| Servicio | Carpeta | Lenguaje | Responsabilidad |
|---|---|---|---|
| `front-app-web` | [`frontend`](../frontend) | Node.js 22 (Express) | Portal para gestionar pacientes, cuidadores y médicos: http://localhost:3000 |

#### Sidecars de healthcheck

Cada microservicio propio tiene al lado un contenedor `<servicio>-health` que comprueba su estado y el de sus dependencias sin tocar su código. Uso en local y en Azure: [`health-sidecar/README.md`](health-sidecar/README.md).

### Flujo entre servicios

```
Dispositivo / médico
      │ POST /mediciones/...
      ▼
servicio-ingesta-mediciones ──guarda Observation──► fhir-service ──► bd-fhir
      │ cola "mediciones-ingestadas" (azurite)
      ▼
servicio-evaluacion-mediciones ──umbrales / Observation──► servicio-gestion-pacientes ──► fhir-service
      │ conteo en redis · 3 fuera de rango en 3 min
      │ cola "alertar" (azurite)
      ▼
servicio-alertas ──CareTeam y emails──► servicio-gestion-pacientes ──► SMTP (Gmail) ──► correo
      │ registro de la alerta enviada (opcional)
      ▼
   bd-alertas
```

## 2. Cómo se construyó el compose

### Estructura de archivos

```
services/
├── docker-compose.yml     # define servicios, redes y volúmenes
├── .env.example           # plantilla de variables (sin credenciales reales)
├── .env                   # variables reales, NO se sube al repositorio
├── servicio-gestion-pacientes/      (Dockerfile propio)
├── servicio-ingesta-mediciones/     (Dockerfile propio)
├── servicio-evaluacion-mediciones/  (Dockerfile propio)
├── servicio-alertas/                (Dockerfile propio)
├── health-sidecar/                  (Dockerfile propio, sidecar de healthcheck)
└── fhir-service/config/hapi.application.yaml   # configuración de HAPI para PostgreSQL
```

### Decisiones de diseño

1. **Servicios externos con imagen oficial, microservicios con `build`.** Los externos usan `image:` y los propios `build: ./<carpeta>`, de modo que `docker compose up --build` compila las cuatro Azure Functions con los mismos Dockerfile que ya se usaban individualmente.
2. **Nombres de servicio como direcciones.** Dentro de las redes de Docker los contenedores se resuelven por nombre. Por eso lo que antes era `host.docker.internal:8081` ahora es `http://servicio-gestion-pacientes/api/v1/`, `redis:6379`, `http://fhir-service:8080/fhir` y los endpoints de Azurite apuntan a `azurite:10000-10002`.
3. **Redes virtuales aisladas.** Hay cuatro redes:

   | Red | Tipo | Servicios | Para qué |
   |---|---|---|---|
   | `red-datos` | `internal: true` (sin salida a internet ni acceso desde el equipo) | todos menos el portal | Comunicación inter-contenedor |
   | `red-publica` | bridge normal | `fhir-service`, `azurite`, gestión, ingesta y alertas | Publicar puertos al equipo y dar salida a internet (el SMTP lo necesita) |
   | `red-front` | `internal: true` | `front-app-web` y los cuatro microservicios | Que el portal llegue a los servicios, pero no a `fhir-service` ni a las bases de datos |
   | `red-web` | bridge normal | `front-app-web` | Publicar su puerto (solo en `127.0.0.1`) y llegar al APIM |

   `bd-fhir`, `bd-alertas`, `redis` y `servicio-evaluacion-mediciones` solo están en redes internas: no se puede llegar a ellos desde fuera.
4. **Volúmenes gestionados por Docker.** `bd-fhir-data`, `bd-alertas-data`, `redis-data` y `azurite-data` conservan los datos aunque se reinicien o se eliminen los contenedores. Solo `docker compose down -v` los borra.
5. **Orden de arranque.** `bd-fhir` y `redis` tienen `healthcheck` (`pg_isready` y `redis-cli ping`) y los servicios que dependen de ellos esperan con `depends_on: condition: service_healthy`. `fhir-service` no arranca hasta que la base de datos acepta conexiones. `servicio-alertas` no espera a `bd-alertas`: si no está disponible, envía los correos igualmente.
6. **Clave de las Azure Functions sin archivo.** Antes cada servicio montaba un `secrets-host.json`. Ahora el compose lo genera con `configs: content:` a partir de `FUNCTIONS_MASTER_KEY`, y esa misma variable se envía como `PACIENTES_FUNCTIONS_KEY` a evaluación y alertas. Así hay una única clave y nada que copiar a mano.
7. **Solo se publican los puertos que se usan desde fuera.** Evaluación se activa por cola y no expone el puerto del servicio. Alertas publica el 8083 para consultar las alertas enviadas. El healthcheck de gestión, ingesta y alertas se publica solo en `127.0.0.1`.
8. **Imágenes con mínimo privilegio.** Los 4 Dockerfile son multietapa (compilación con `dotnet/sdk:8.0-alpine`, ejecución con la imagen oficial `azure-functions/dotnet-isolated`), ejecutan bajo el usuario no root `app` (UID 1654, creado en la imagen base) y declaran `EXPOSE 8080`. Como un usuario sin privilegios no puede escuchar en el puerto 80, el host de Functions se movió al 8080 con `ASPNETCORE_URLS`; por eso el compose publica `${PUERTO}:8080` y las llamadas entre servicios usan `http://servicio-gestion-pacientes:8080/api/v1/`. El puerto del equipo (8081, 8082...) no cambia.

### Variables de entorno (`.env.example`)

| Variable | Descripción |
|---|---|
| `FHIR_PORT`, `GESTION_PACIENTES_PORT`, `INGESTA_PORT`, `ALERTAS_PORT`, `FRONT_PORT` | Puertos publicados en el equipo (8090, 8081, 8082, 8083, 3000) |
| `GESTION_PACIENTES_HEALTH_PORT`, `INGESTA_HEALTH_PORT`, `ALERTAS_HEALTH_PORT` | Puertos de los sidecars (8091, 8092, 8094). Opcionales |
| `AZURITE_BLOB_PORT`, `AZURITE_QUEUE_PORT`, `AZURITE_TABLE_PORT` | Puertos de Azurite (11000, 11001, 11002) |
| `HAPI_IMAGE` | Imagen de HAPI FHIR |
| `FHIR_DB_NAME`, `FHIR_DB_USER`, `FHIR_DB_PASSWORD` | Base de datos de `fhir-service` |
| `ALERTAS_DB_NAME`, `ALERTAS_DB_USER`, `ALERTAS_DB_PASSWORD` | Base de datos de `servicio-alertas`. Solo la contraseña es obligatoria para que arranque `bd-alertas` |
| `FUNCTIONS_MASTER_KEY` | Clave enviada en el header `x-functions-key` |
| `APIM_URL`, `APIM_SUBSCRIPTION_KEY` | Opcionales. Hacen que el portal use el APIM en lugar de los servicios locales |
| `AZURITE_CONNECTION` | Conexión a Azurite (cuenta pública de desarrollo de Microsoft) |
| `SMTP_HOST`, `SMTP_PORT`, `SMTP_USER`, `SMTP_PASSWORD` | Correo de `servicio-alertas` (Gmail con contraseña de aplicación) |

Los valores de `.env.example` son de ejemplo. Los reales van solo en `.env`, que está en el `.gitignore`.

## 3. Implementación

### Requisitos

- Docker Desktop en ejecución y Docker Compose 2.23 o superior (necesario para `configs: content:`).
- Una cuenta de Gmail con contraseña de aplicación para el envío de correos.

### Despliegue paso a paso

1. Detén los contenedores que se hayan levantado a mano con los README de cada servicio, para que no ocupen los mismos puertos (`docker rm -f azurite fhir-service bd-fhir ...`).
2. Copia la plantilla y edita los valores:

   ```powershell
   cd services
   copy .env.example .env
   ```

   Define al menos `FHIR_DB_PASSWORD`, `FUNCTIONS_MASTER_KEY`, `SMTP_USER` y `SMTP_PASSWORD`.
3. Levanta todo el entorno con un único comando:

   ```powershell
   docker compose up -d --build
   ```

4. Revisa el estado y espera unos 40 segundos a que HAPI cree sus tablas:

   ```powershell
   docker compose ps
   docker compose logs -f servicio-alertas
   ```

Comandos útiles:

| Comando | Efecto |
|---|---|
| `docker compose down` | Detiene y elimina los contenedores y las redes; **conserva** los volúmenes |
| `docker compose down -v` | Además **borra** los volúmenes (datos de FHIR, Redis y colas) |
| `docker compose up -d --build <servicio>` | Reconstruye y reinicia un solo microservicio |

> **Nota:** Postgres solo aplica `FHIR_DB_USER` y `FHIR_DB_PASSWORD` la primera vez que crea el volumen. Si se cambia la contraseña en el `.env` después, hay que hacer `docker compose down -v` para que `bd-fhir` y `fhir-service` vuelvan a coincidir.

## 4. Pruebas de funcionamiento

### 4.1 Entorno levantado

Con `docker compose up -d --build` se crea el proyecto `app-monitoreo-salud` con sus 8 contenedores:

![Proyecto app-monitoreo-salud en Docker Desktop](../docs/img/compose-levantar.png)

Todos los servicios quedan en ejecución. Se ven los puertos publicados (8090 FHIR, 8081 gestión de pacientes, 8082 ingesta, 11000-11002 Azurite) y que `redis`, `bd-fhir`, evaluación y alertas no exponen puerto al equipo:

![Contenedores en ejecución](../docs/img/compose-servicios-arriba.png)

### 4.2 Registro de una medición

Con el paciente, su grupo y el umbral ya creados mediante `servicio-gestion-pacientes`, se envía una medición con SpO2 por debajo del mínimo a `servicio-ingesta-mediciones`. Responde `201 Created` y devuelve los identificadores de las `Observation` guardadas en `fhir-service`, lo que confirma la comunicación entre ingesta, FHIR y PostgreSQL:

![Registro de medición con respuesta 201](../docs/img/compose-prueba-medicion.png)

### 4.3 Alerta por correo

Tras tres mediciones fuera de rango en menos de 3 minutos, `servicio-evaluacion-mediciones` (usando Redis) publica el mensaje en la cola `alertar` de Azurite y `servicio-alertas` envía un único correo a todos los miembros del grupo del paciente que tienen email. Esto valida el flujo completo entre los 8 contenedores:

![Correo de alerta recibido](../docs/img/compose-prueba-email.png)

## 5. Integración continua (CI)

El workflow `.github/workflows/ci.yml` se ejecuta con cada `push` y `pull_request` a `main` (y con los tags `vX.Y.Z`):

| Trabajo | Qué hace |
|---|---|
| `calidad` | Por cada microservicio: linter de Dockerfile (**Hadolint**) y análisis estático de C# compilando en `Release` con advertencias como error |
| `lint-compose` | Valida la sintaxis del compose con `docker compose config` usando `.env.example` |
| `pruebas-unitarias` | Ejecuta `dotnet test` sobre los proyectos `*Tests.csproj` que existan. Hoy no hay ninguno, por lo que no ejecuta pruebas (están documentadas en los issues, aún no automatizadas) |
| `pruebas-integracion` | Levanta el compose completo en el runner y verifica FHIR, creación de un paciente en gestión y registro y consulta de una medición en ingesta; al terminar borra el entorno |
| `publicar` | Solo en `push`, después de pasar todo lo anterior: construye cada imagen y la publica en **GitHub Container Registry** (`ghcr.io/<repositorio>/<servicio>`) |

Etiquetas de las imágenes: hash corto del commit (`sha-xxxxxxx`), versión semántica cuando se empuja un tag `vX.Y.Z` y `latest` para la rama `main`.

### Imágenes publicadas en GitHub Container Registry

Workflow: [`ci.yml`](https://github.com/edgarvargas-ugr/CC-2627-Practica-EdgarVargas/blob/main/.github/workflows/ci.yml) · Ejecuciones: [GitHub Actions](https://github.com/edgarvargas-ugr/CC-2627-Practica-EdgarVargas/actions/workflows/ci.yml) · Corrida exitosa que publicó las 4 imágenes: [run 43657464243](https://github.com/edgarvargas-ugr/CC-2627-Practica-EdgarVargas/actions/runs/43657464243) · Todos los paquetes del repositorio: [Packages](https://github.com/edgarvargas-ugr?tab=packages&repo_name=CC-2627-Practica-EdgarVargas)

| Microservicio | Paquete en GHCR | Imagen |
|---|---|---|
| `servicio-gestion-pacientes` | [ver paquete](https://github.com/edgarvargas-ugr/CC-2627-Practica-EdgarVargas/pkgs/container/cc-2627-practica-edgarvargas%2Fservicio-gestion-pacientes) | `ghcr.io/edgarvargas-ugr/cc-2627-practica-edgarvargas/servicio-gestion-pacientes` |
| `servicio-ingesta-mediciones` | [ver paquete](https://github.com/edgarvargas-ugr/CC-2627-Practica-EdgarVargas/pkgs/container/cc-2627-practica-edgarvargas%2Fservicio-ingesta-mediciones) | `ghcr.io/edgarvargas-ugr/cc-2627-practica-edgarvargas/servicio-ingesta-mediciones` |
| `servicio-evaluacion-mediciones` | [ver paquete](https://github.com/edgarvargas-ugr/CC-2627-Practica-EdgarVargas/pkgs/container/cc-2627-practica-edgarvargas%2Fservicio-evaluacion-mediciones) | `ghcr.io/edgarvargas-ugr/cc-2627-practica-edgarvargas/servicio-evaluacion-mediciones` |
| `servicio-alertas` | [ver paquete](https://github.com/edgarvargas-ugr/CC-2627-Practica-EdgarVargas/pkgs/container/cc-2627-practica-edgarvargas%2Fservicio-alertas) | `ghcr.io/edgarvargas-ugr/cc-2627-practica-edgarvargas/servicio-alertas` |

Ejemplo para descargar una imagen:

```powershell
docker pull ghcr.io/edgarvargas-ugr/cc-2627-practica-edgarvargas/servicio-alertas:latest
```

## 6. Documentación de las historias de usuario

La documentación detallada de cada entrega está en cada uno de los *issues* cerrados del proyecto (historias de usuario, etiqueta `user-story`). **Las pruebas realizadas están documentadas en los comentarios de cada issue.**

> **Nota:** las pruebas unitarias están documentadas en los issues, pero **aún no están automatizadas**: hoy el repositorio no tiene proyectos de prueba y, por eso, el trabajo `pruebas-unitarias` del CI no ejecuta ninguna. La única prueba automatizada es la de integración sobre el compose completo.

### Issues cerrados (historias de usuario)

| Issue | Historia de usuario |
|---|---|
| [#1](https://github.com/edgarvargas-ugr/CC-2627-Practica-EdgarVargas/issues/1) | Documentar arquitectura de los servicios necesarios |
| [#2](https://github.com/edgarvargas-ugr/CC-2627-Practica-EdgarVargas/issues/2) | Crear servicio de ingesta de mediciones |
| [#3](https://github.com/edgarvargas-ugr/CC-2627-Practica-EdgarVargas/issues/3) | Desplegar servicio docker FHIR |
| [#4](https://github.com/edgarvargas-ugr/CC-2627-Practica-EdgarVargas/issues/4) | Crear servicio de gestión de pacientes |
| [#5](https://github.com/edgarvargas-ugr/CC-2627-Practica-EdgarVargas/issues/5) | Crear servicio de evaluación de mediciones |
| [#6](https://github.com/edgarvargas-ugr/CC-2627-Practica-EdgarVargas/issues/6) | Crear servicio de alertamiento |
| [#14](https://github.com/edgarvargas-ugr/CC-2627-Practica-EdgarVargas/issues/14) | Emulador de colas (Uso de Azurite docker) |
| [#15](https://github.com/edgarvargas-ugr/CC-2627-Practica-EdgarVargas/issues/15) | Emulador de Redis Cache |

### Pull Requests

| PR | Descripción |
|---|---|
| [#12](https://github.com/edgarvargas-ugr/CC-2627-Practica-EdgarVargas/pull/12) | Feature/fhir service |
| [#13](https://github.com/edgarvargas-ugr/CC-2627-Practica-EdgarVargas/pull/13) | Feature/servicio gestion pacientes |
| [#16](https://github.com/edgarvargas-ugr/CC-2627-Practica-EdgarVargas/pull/16) | Feature/servicio ingesta mediciones |
| [#17](https://github.com/edgarvargas-ugr/CC-2627-Practica-EdgarVargas/pull/17) | docs: Se documenta en como se utiliza este docker para poder emular local las colas |
| [#18](https://github.com/edgarvargas-ugr/CC-2627-Practica-EdgarVargas/pull/18) | Feature/servicio evaluacion mediciones |
| [#19](https://github.com/edgarvargas-ugr/CC-2627-Practica-EdgarVargas/pull/19) | feat: Servicio de alertas incluido el docker y la documentación |

## 7. Gestión del proyecto
- **Estrategia de ramas:** `main` protegida; el trabajo se integra mediante *feature branches* (`feature/<servicio>-<descripcion>`) y Pull Requests.
- **Commits semánticos:** `feat:`, `fix:`, `docs:`, `refactor:`, con ámbito opcional, por ejemplo `feat(ingestion): valida lecturas fuera de rango`.
- **Tablero:** GitHub Projects con vistas agrupadas por Milestones.
- **Historias de usuario:** registradas como Issues con la etiqueta `user-story`, criterios de aceptación y checklist técnico.
- **Plantillas:** `.github/ISSUE_TEMPLATE/user_story.md` y `.github/PULL_REQUEST_TEMPLATE.md`.

---
