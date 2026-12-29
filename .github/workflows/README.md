# Hito 4: Despliegue Continuo (CD), Reconciliación Automatizada y Seguridad

**Autor:** _Edgar Camilo Vargas Aldana_ - **Asignatura:** Cloud Computing: Fundamentos e Infraestructuras

Este directorio contiene los tres workflows de GitHub Actions del proyecto:

| Workflow | Archivo | Cuándo se ejecuta | Qué hace |
|---|---|---|---|
| CI | [`ci.yml`](ci.yml) | Cada push / PR | Pruebas, publicación de las imágenes en GitHub Container Registry (Hito 2) y paquetes `.zip` del portal y del simulador |
| CD | [`cd.yml`](cd.yml) | Tras el CI exitoso en `main` (o manual) | Auditoría del Reconciler, infraestructura (Terraform) y despliegue de los contenedores |
| Destruir infraestructura | [`destroy.yml`](destroy.yml) | Solo manual, con confirmación | `terraform destroy` de toda la infraestructura |

---

## 1. Workflow de Despliegue Continuo (`cd.yml`)

### Flujo de jobs

![Flujo de jobs del CD](../../docs/img/cd-flujo-jobs.drawio.png)

| Job | Descripción |
|---|---|
| `preparar` | Calcula la etiqueta inmutable `sha-<commit>`, comprueba que las 4 imágenes existen en GHCR y si la infraestructura ya está aprovisionada |
| `auditoria` | Patrón Reconciler: `terraform plan -detailed-exitcode` y verificación de residencia UE (ver sección 2 y 4) |
| `infra` | `terraform apply` (solo si `CD_INFRA = true`) con el estado cifrado de la rama `terraform-state` |
| `desplegar` | Crea una revisión nueva por servicio con la imagen de GHCR, espera a que esté sana y hace una prueba de humo |
| `web` | Publica el portal y el simulador en sus Web Apps con los `.zip` que generó el CI |
| `rollback` | Si falla el despliegue de los contenedores, vuelve a la imagen anterior. La infraestructura **no** se toca |
| `revertir` | Si falla el `terraform apply` sobre una infraestructura **que ya existía**: vuelve a aplicar el código del último apply correcto. No destruye nada |
| `destruir` | Si falla el `terraform apply` de una infraestructura **creada desde cero**: `terraform destroy` de lo que llegó a crearse |
| `resumen` | Tabla con el resultado de cada job en el resumen del run |

### Activación automática tras el CI

```yaml
on:
  workflow_run:
    workflows: ["CI"]
    types: [completed]
    branches: [main]
  workflow_dispatch:      # ejecución manual, opcionalmente con una etiqueta de imagen concreta
```

El job `preparar` solo continúa si el CI terminó con **éxito** por un push a `main`. Además, la variable `CD_AUTOMATICO` permite decidir si el despliegue se lanza solo tras el CI o únicamente de forma manual (por costes de la suscripción Azure for Students).

### Despliegue desde GitHub Container Registry

Las imágenes publicadas por el CI (`ghcr.io/<repositorio>/<servicio>:sha-<commit>`) se despliegan en Azure Container Apps:

- `servicio-gestion-pacientes`
- `servicio-ingesta-mediciones`
- `servicio-evaluacion-mediciones`
- `servicio-alertas`

Se usa la etiqueta `sha-<commit>` (inmutable) y no `latest`, de forma que cada despliegue es trazable al commit que lo generó.

### Portal y simulador: artefactos del CI

El portal (`frontend/`) y el simulador (`simulador-dispositivo/`) se despliegan en Azure App Service como paquetes `.zip`, no como contenedores:

1. El job `paquetes` del CI crea `webapp-front` y `webapp-simulador` **con las dependencias incluidas** y arranca cada `.zip` para probarlo. En un push los guarda como artefactos del run.
2. El job `web` del CD busca el run del CI del **mismo commit** que las imágenes, descarga los artefactos y los publica. Después comprueba que cada app responde.

- GitHub borra los artefactos a los 90 días. Para desplegar un commit más antiguo hay que volver a ejecutar su CI.
- Si `web` falla, los servicios ya desplegados no se revierten. Para volver a una versión anterior se lanza el CD a mano con su etiqueta.

### Estrategia de actualización: reemplazo inmutable + rolling

- Cada Container App está en modo de revisión **Single**: cada despliegue crea una **revisión nueva e inmutable** (`--revision-suffix r<run>-<intento>-<tag>`); la revisión anterior no se modifica.
- Azure mantiene el tráfico en la revisión anterior hasta que la nueva supera sus **probes de arranque y disponibilidad** (TCP 8080 en el microservicio y `/health/ready` en el sidecar, definidas en Terraform), por lo que no hay caída del servicio.
- Los servicios se actualizan **de uno en uno** (`max-parallel: 1`, `fail-fast`): si uno falla, no se toca el resto.
- Tras cada despliegue se espera a que la revisión nueva reciba el tráfico y se ejecuta una **prueba de humo** HTTP.
- Si algo falla, el job `rollback` vuelve a crear una revisión con la **imagen anterior** de cada servicio afectado.

Cada Container App lleva además el contenedor [`health-sidecar`](../../services/health-sidecar/README.md). El CD solo cambia la imagen del microservicio (`--container-name`); la versión del sidecar la fija Terraform con `health_sidecar_tag`.

Terraform crea las Container Apps, pero ignora la imagen (`lifecycle { ignore_changes = [image, revision_suffix] }`): la versión de la imagen la gestiona el CD y no aparece como deriva en la auditoría.

### Variables de control

Se mantienen algunas variables para indicar si se despliega el APIM (por temas de costos), si se tienen en cuenta los cambios de infraestructura o solamente el despliegue de los cambios de los contenedores.

<img width="434" height="133" alt="Variables del repositorio" src="https://github.com/user-attachments/assets/9e11547f-22c0-4fc6-8f6f-bedb9e129afc" />

| Variable | Valores | Efecto |
|---|---|---|
| `CD_AUTOMATICO` | `true` / `false` | Si el CD se lanza solo tras el CI en `main` |
| `CD_INFRA` | `true` / `false` | Si el pipeline aplica cambios de infraestructura (`terraform apply`) o solo despliega contenedores |
| `CREAR_APIM` | `true` / `false` | Si se crea el API Management (el recurso más costoso) |
| `APIM_PUBLISHER_NAME` | texto | Nombre del publicador del APIM |
| `AZURE_LOCATION` | `polandcentral` (por defecto) / `belgiumcentral` / `austriaeast` | Región de la infraestructura, incluido el APIM. Las Web Apps van aparte (`web_location`) |
| `PG_ZONE` | `1` / `2` / `3` (opcional) | Zona de PostgreSQL. Sin ella la elige Azure. Solo cuenta al crear el servidor |
| `PG_SKU` | `B_Standard_B1ms` (por defecto) / `B_Standard_B2s` | Tamaño de PostgreSQL. `B2s` cuesta unas 4 veces más |
| `PG_EN_CONTENEDOR` | `false` (por defecto) / `true` | `true` ejecuta PostgreSQL en un contenedor en vez del servidor gestionado. Solo para demos: **los datos se pierden si el contenedor se reinicia** |

Si el `apply` falla con `RegionalAllocationFailed`, Azure no tiene capacidad para ese tamaño en la región: conviene probar otra `PG_ZONE` y, si ninguna funciona, otra región con `AZURE_LOCATION` o el tamaño `PG_SKU = B_Standard_B2s`. Si nada funciona, `PG_EN_CONTENEDOR = true` evita depender de esa capacidad. Cambiar esta variable con datos ya guardados los borra, porque no se migran de un sitio al otro.

> **Atención:** `AZURE_LOCATION` se elige antes de crear la infraestructura. Si se cambia con ella ya creada, Terraform la borra y la vuelve a crear en la otra región, y se pierden los datos.

### Ejecución del pipeline

Se ejecuta el pipeline de CD y, si todo es correcto:

<img width="947" height="467" alt="Ejecución correcta del CD" src="https://github.com/user-attachments/assets/ae9155b1-5590-44e2-a240-444212651e89" />

<img width="959" height="418" alt="Detalle de la ejecución del CD" src="https://github.com/user-attachments/assets/f9a92b34-a7fa-49c8-ab19-011d6983ade6" />

Si el `apply` de la infraestructura falla, el pipeline actúa según el caso:

- **La infraestructura ya existía** (un cambio que falló): el job `revertir` toma el commit del **último apply correcto** (guardado en `ultimo-apply-ok.txt` de la rama `terraform-state`), recupera sus `.tf` y vuelve a aplicarlos. La infraestructura vuelve al estado anterior sin destruirse.
- **Era una creación desde cero**: el job `destruir` borra lo que llegó a crearse, para no dejar recursos a medio crear (y con costo):

<img width="959" height="421" alt="Destroy automático al fallar el apply" src="https://github.com/user-attachments/assets/79a49534-1e8b-496f-acc1-32cd4871cf73" />

Pruebas levantando la infraestructura desde el CD:

<img width="944" height="537" alt="Infraestructura levantada desde el CD" src="https://github.com/user-attachments/assets/e4d56894-79b1-41a7-8cce-4adb2c9a43ee" />

### Estado de Terraform

El `terraform.tfstate` contiene secretos, por lo que **nunca se sube en claro**. Los scripts [`infrastructure/scripts/state-pull.sh`](../../infrastructure/scripts/state-pull.sh) y [`state-push.sh`](../../infrastructure/scripts/state-push.sh) lo cifran con GPG (AES256) y lo guardan en la rama huérfana `terraform-state` del mismo repositorio. La clave de cifrado está en el secreto `TF_STATE_PASSPHRASE`. El estado se sube también cuando el `apply` falla, para que `revertir` o `destruir` conozcan lo que llegó a crearse. Tras cada apply correcto se guarda además el commit aplicado (`ultimo-apply-ok.txt`), que es el punto al que se revierte.

---

## 2. Auditoría del Reconciler en CI/CD

El job `auditoria` se ejecuta **antes** de tocar nada (siempre que la infraestructura ya exista) y aplica el patrón Reconciler: compara el estado deseado (código Terraform) con el estado real en Azure.

| Paso | Comando | Qué detecta |
|---|---|---|
| Drift externo | `terraform plan -refresh-only -detailed-exitcode` | Cambios manuales hechos en Azure (portal, CLI) fuera de Terraform |
| Auditoría | `terraform plan -detailed-exitcode` | Cualquier diferencia entre el código y la infraestructura real |

Interpretación del código de salida de `-detailed-exitcode`:

| Código | Significado | Acción del pipeline |
|---|---|---|
| `0` | Sin diferencias | Continúa con el despliegue |
| `1` | Error de Terraform | El pipeline falla |
| `2` | Hay deriva / cambios | Si `CD_INFRA = false` → **detiene el despliegue**. Si `CD_INFRA = true` → el job `infra` **fuerza la reconciliación** con `terraform apply` |

El resultado (recursos con diferencias y resumen `Plan:`) se publica en el resumen del run de GitHub Actions.

Para que la auditoría solo marque deriva **real**, el código declara (o ignora) lo que Azure gestiona por su cuenta:

| Atributo | Motivo | Solución en Terraform |
|---|---|---|
| Imagen y sufijo de revisión de las apps | Los cambia el CD en cada despliegue | `ignore_changes = [image, revision_suffix]` |
| Zona de disponibilidad de PostgreSQL | Azure la elige al crear el servidor y no se puede mover | `ignore_changes = [zone]` |
| Service endpoint `Microsoft.Storage` en `snet-postgres` | Lo añade PostgreSQL al vincularse a la subred delegada | Declarado en `service_endpoints` |
| Reglas de escalado por cola | Azure las devuelve como `azure_queue_scale_rule` | Declaradas con ese mismo bloque |
| Asignación de rol de administrador del Key Vault | Cambia según quién ejecute Terraform (usuario o pipeline) | `ignore_changes = [principal_id]` |

### Reconciler implementado y funcionando

El patrón Reconciler está implementado en el pipeline y funciona: ante un cambio manual en la nube, fuera de Terraform, lo detecta y lo corrige. En la prueba se abrió a mano una regla de entrada en el grupo de seguridad de red `nsg-snet-apps` (puerto `8080` desde Internet), algo que no está en el código.

<img width="959" height="499" alt="Cambio manual fuera de Terraform" src="https://github.com/user-attachments/assets/aa6f072a-f4d5-4da0-bd66-5a2e43a8d556" />

Se ejecuta nuevamente el CD. El job `auditoria` encuentra el cambio (`terraform plan -detailed-exitcode` termina con código `2` y el resumen muestra `azurerm_network_security_group.apps` con la regla que sobra) y, como `CD_INFRA = true`, el job `infra` **reconcilia**: aplica el código y elimina la regla manual. La ejecución termina con éxito y la nube vuelve a coincidir exactamente con el código.

<img width="956" height="494" alt="El CD detecta la deriva y reconcilia" src="https://github.com/user-attachments/assets/3c0f57c6-7071-4903-b227-5a7914627843" />

| Escenario | Resultado de la auditoría | Qué hace el pipeline |
|---|---|---|
| Nadie toca la nube | Código `0`, sin diferencias | Despliega directamente |
| Cambio manual y `CD_INFRA = true` | Código `2`, deriva detectada | **Reconcilia** con `terraform apply` (elimina el cambio) y despliega |
| Cambio manual y `CD_INFRA = false` | Código `2`, deriva detectada | **Detiene el despliegue** hasta que se reconcilie |

---

## 3. Configuración de Seguridad y Secretos

### Secretos en GitHub Secrets

Se crearon los secretos y las variables correspondientes en GitHub:

<img width="952" height="464" alt="Secretos del repositorio" src="https://github.com/user-attachments/assets/ccebfcb4-e93f-44a0-896f-56ddf3d0b63f" />

<img width="959" height="330" alt="Variables del repositorio" src="https://github.com/user-attachments/assets/9433234a-acad-4030-ab54-e63fc24c3174" />

| Secreto | Uso |
|---|---|
| `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID` | Identificar la identidad de Azure con la que se autentica el pipeline |
| `TF_STATE_PASSPHRASE` | Cifrar / descifrar el estado de Terraform |
| `DB_PASSWORD` | Contraseña de PostgreSQL |
| `FUNCTIONS_MASTER_KEY` | Clave de las Azure Functions (`x-functions-key`) |
| `SMTP_USER`, `SMTP_PASSWORD` | Envío de correos de alerta |
| `APIM_PUBLISHER_EMAIL` | Email del publicador del APIM |

Ninguna credencial está en el código ni en `terraform.tfvars` versionado: el pipeline las pasa a Terraform como variables de entorno `TF_VAR_*`, y dentro de Azure se guardan en **Key Vault**, desde donde las leen las Container Apps con su identidad administrada. Las del portal y el simulador se guardan en la configuración cifrada de cada Web App.

### Autenticación sin claves (OIDC)

GitHub Actions **no usa ninguna contraseña ni clave de larga duración** para entrar en Azure. Se usa una **identidad administrada asignada por el usuario** con **credenciales federadas (OIDC)**:

- GitHub emite un token de corta duración por cada ejecución (`permissions: id-token: write`).
- Azure solo lo acepta si viene de este repositorio y del environment `produccion` o de la rama `main` (subject de la credencial federada).
- No hay secreto que rotar ni que pueda filtrarse: los secretos `AZURE_*` son solo identificadores, no credenciales.

### Mínimo privilegio

- El workflow declara permisos mínimos de `GITHUB_TOKEN`: `contents: read` e `id-token: write` (solo los jobs que suben el estado cifrado tienen `contents: write`).
- Los jobs que acceden a Azure se ejecutan en el environment `produccion`, y la credencial federada solo acepta tokens de ese environment o de `main`.
- La identidad del pipeline es **exclusiva** para el CD (no es la cuenta del alumno) y solo tiene los roles que Terraform necesita:

| Rol | Motivo |
|---|---|
| `Contributor` | Crear y modificar los recursos de la aplicación |
| `User Access Administrator` (con condición) | Crear las asignaciones de rol de Key Vault que define Terraform; la condición limita qué roles puede asignar |
| `Key Vault Secrets Officer` | Escribir los secretos de la aplicación en Key Vault |

- Las aplicaciones usan su propia identidad administrada (`id-app-salud`) con permiso **solo de lectura** de secretos (`Key Vault Secrets User`).

---

## 4. Gobernanza y Cumplimiento Normativo (RGPD)

La aplicación maneja datos de salud de pacientes, por lo que toda la infraestructura y los datos se ubican en la **Unión Europea**: región **`polandcentral`** (Polonia), y **`belgiumcentral`** (Bélgica) para el portal y el simulador.

La residencia en la UE se garantiza en tres puntos:

1. **Selección explícita de la región** en Terraform (`resource_group_location` y `apim_location` = `polandcentral`; `web_location` = `belgiumcentral`).
2. **Validación en Terraform**: las variables de región tienen un bloque `validation` que solo acepta regiones de la UE. Una región fuera de la UE (por ejemplo `eastus` o `switzerlandnorth`, que es Europa pero **no** UE) hace fallar el `plan` con un error de RGPD.

   ```hcl
   validation {
     condition     = contains(["westeurope", "northeurope", "francecentral", ..., "polandcentral", ...], var.resource_group_location)
     error_message = "RGPD: la región debe estar en la Unión Europea ..."
   }
   ```

3. **Verificación en el pipeline**: el paso "Residencia de los datos en la UE (RGPD)" del job `auditoria` lista **todos los recursos reales** en Azure y comprueba que su región está en la UE. Si alguno no lo está, el pipeline falla y lo muestra en el resumen.

---

## 5. Workflow de destrucción (`destroy.yml`)

Pipeline de ejecución **solo manual** para destruir la infraestructura. Solicita confirmación escribiendo la palabra `destruir`; con cualquier otro valor el workflow falla sin tocar nada.

<img width="959" height="296" alt="Confirmación del destroy" src="https://github.com/user-attachments/assets/70493b6e-020b-46d9-b7af-25b385ee2789" />

<img width="959" height="380" alt="Ejecución del destroy" src="https://github.com/user-attachments/assets/66f4f261-780b-45a9-8e6d-40ba8d669a6b" />

Comparte el grupo de concurrencia `cd-produccion` con el CD, por lo que nunca se ejecuta a la vez que un despliegue.

---