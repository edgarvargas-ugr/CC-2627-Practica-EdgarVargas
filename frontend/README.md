# App de monitoreo y alertas diarias de mediciones personalizada de Salud - FrontEnd

**Autor:** _Edgar Camilo Vargas Aldana_ · **Asignatura:** Cloud Computing: Fundamentos e Infraestructuras <br>

---

## 1. Arquitectura

### Componentes

| Componente | Responsabilidad | Almacenamiento |
|---|---|---|
| `front-app-web` | Portal web para gestionar pacientes, cuidadores y médicos, y ver mediciones y alertas; en Node.js | Ninguno (sin estado) |

El navegador solo habla con el servidor Node, que reenvía cada operación:

```
                                  ┌─ con APIM_URL ──► APIM ──► servicios
Navegador ──► servidor Node ──────┤
              (guarda la clave)   └─ sin APIM_URL ──► cada servicio propio
```

- Las claves no llegan al navegador y no hace falta activar CORS en los servicios.
- **Nunca se conecta a FHIR.** Solo reenvía las operaciones de la tabla siguiente, quita las direcciones de FHIR de las respuestas y en el compose no comparte red con `fhir-service` ni con las bases de datos.

### Pantallas

| Pantalla | Qué permite | Operaciones |
|---|---|---|
| Pacientes, Cuidadores, Médicos | Buscar por identificador, registrar y editar | `GET`, `POST` y `PUT` de `Patient`, `RelatedPerson`, `Practitioner` |
| Paciente: Mediciones | Gráficas sobre el rango del paciente, tabla y registro de mediciones | `GET /Patient/{id}/mediciones`, `POST /mediciones/manual` y `/mediciones/dispositivo` |
| Paciente: Alertas | Cuándo se enviaron alertas | `GET /Patient/{id}/alertas` |
| Paciente: Cuidadores y médicos | Añadir y quitar personas del grupo; avisa si nadie recibirá las alertas | `GET /CareTeam/{id}`, `POST /Patient/{id}/related` |
| Paciente: Reloj y umbrales | Ver y guardar | `GET /Device/{id}` y `/Goal/{id}`, `POST /Patient/{id}/device` y `/thresholds` |
| Estado | Salud de los cuatro servicios y sus dependencias | `GET /health` (APIM) o `GET /api/v1/health` de cada servicio |

Los servicios no permiten listar ni borrar personas. Por eso se buscan por identificador, y el navegador recuerda las últimas consultadas.

### Capturas

Datos inventados, con el entorno local del compose.

**Pacientes.** Búsqueda por identificador y últimos consultados.

![Búsqueda de pacientes](../docs/img/front/pacientes.png)

**Mediciones.** La franja verde es el rango del paciente; los rombos rojos, las mediciones fuera de él.

![Mediciones de un paciente](../docs/img/front/mediciones.png)

**Cuidadores y médicos.** Quién recibe las alertas del paciente.

![Cuidadores y médicos de un paciente](../docs/img/front/cuidadores-y-medicos.png)

**Reloj y umbrales.**

![Reloj y umbrales de un paciente](../docs/img/front/reloj-y-umbrales.png)

**Alertas.** La alerta que generaron las tres mediciones fuera de rango de la captura de mediciones.

![Alertas enviadas](../docs/img/front/alertas.png)

**Estado de los servicios**, con `APIM_URL` definida (APIM simulado en local, sin `servicio-evaluacion-mediciones`).

![Estado de los servicios a través del APIM](../docs/img/front/estado-apim.png)

### Configuración

| Variable | Descripción |
|---|---|
| `APIM_URL` | URL del APIM. **Si tiene valor, todo pasa por ella**; vacía, se llama a cada servicio |
| `APIM_SUBSCRIPTION_KEY` | Clave de suscripción. Obligatoria con `APIM_URL` |
| `GESTION_URL`, `INGESTA_URL`, `ALERTAS_URL` | URL de cada servicio. Obligatorias sin `APIM_URL` |
| `EVALUACION_URL` | Opcional: solo se usa para ver su estado |
| `FUNCTIONS_KEY` | Clave `x-functions-key` de los servicios. Obligatoria sin `APIM_URL` |
| `PORT`, `HOST` | Opcionales. Por defecto `3000` y `127.0.0.1` |
| `ESPERA_MS` | Opcional. Espera máxima por llamada (90000): en Azure los servicios tardan en despertar |

> **Sin login:** quien pueda abrir el portal puede ver y editar los datos de todos los pacientes. En local solo se publica en `127.0.0.1`; **en Azure es público, así que solo debe usarse con datos de prueba**.

### Ejecución

Con todo el entorno, desde `services/`:

```powershell
docker compose up -d --build     # http://localhost:3000
```

Solo el portal, por ejemplo contra el APIM de Azure (Node.js 22):

```powershell
copy .env.example .env           # y rellena los valores
npm ci
npm start
```

Los valores del APIM se obtienen con `terraform -chdir=../infrastructure output -raw apim_gateway_url` y `terraform -chdir=../infrastructure output -raw apim_subscription_key`.

### En Azure

Se publica en una Web App gratuita (App Service F1). Terraform rellena las variables de arriba y el CD publica el código:

1. Ejecutar el CD con `CD_INFRA = true`.
2. Abrir la dirección que muestra `terraform -chdir=../infrastructure output web_urls`.

Límites, región y acceso: [infraestructura](../infrastructure/README.md#portal-y-simulador-app-service).

### Pruebas

```powershell
npm test
```

La tipografía Atkinson Hyperlegible Next se incluye en `public/fonts` con su licencia (SIL OFL 1.1).


## 2. Gestión del proyecto
- **Estrategia de ramas:** `main` protegida; el trabajo se integra mediante *feature branches* (`feature/<servicio>-<descripcion>`) y Pull Requests.
- **Commits semánticos:** `feat:`, `fix:`, `docs:`, `refactor:`, con ámbito opcional, por ejemplo `feat(ingestion): valida lecturas fuera de rango`.
- **Tablero:** GitHub Projects con vistas agrupadas por Milestones.
- **Historias de usuario:** registradas como Issues con la etiqueta `user-story`, criterios de aceptación y checklist técnico.
- **Plantillas:** `.github/ISSUE_TEMPLATE/user_story.md` y `.github/PULL_REQUEST_TEMPLATE.md`.

---
