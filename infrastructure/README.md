# Infraestructura como Código (Terraform) – Hito 3

Infraestructura de la plataforma de monitoreo de salud en **Microsoft Azure**, declarada con Terraform (proveedores `azurerm ~> 4.0` y `azapi ~> 2.0`). Este documento describe la arquitectura desplegada, cómo se cumple cada entregable del hito y el experimento del **patrón Reconciler** (detección y corrección de *drift*), terminando con la destrucción controlada de la infraestructura.

- **Proveedor:** Azure (suscripción de estudiante, Universidad de Granada)
- **Región:** `polandcentral` (una de las regiones permitidas por la política de la suscripción); el portal y el simulador, en `belgiumcentral`
- **Grupo de recursos:** `app-salud-cc`

---

## 1. Arquitectura desplegada

![Arquitectura Azure](../docs/img/arquitectura-azure.png)

El diagrama muestra el despliegue con APIM (`crear_apim = true`). Sin él, el portal llama directamente a cada servicio.

> **Pendiente:** el diagrama ya muestra a `servicio-ingesta-mediciones` leyendo el Event Hub (`EventHubTrigger`). La infraestructura está lista, pero esa función todavía no está en el código: de momento, lo que envía el simulador se queda en el Event Hub.


| Capa | Recurso de Azure | Nombre |
|---|---|---|
| **Red** | Virtual Network | `vnet-app-salud` (10.10.0.0/16) |
| | Subred pública (Container Apps) | `snet-apps` (10.10.0.0/23) |
| | Subred privada (PostgreSQL) | `snet-postgres` (10.10.2.0/28) |
| | Network Security Groups | `nsg-snet-apps`, `nsg-snet-postgres` |
| | Tablas de rutas | `rt-snet-apps`, `rt-snet-postgres` |
| | Private DNS Zone | `app-salud.private.postgres.database.azure.com` |
| **Cómputo** | Container Apps Environment (workload profile *Consumption*) | `cae-app-salud` |
| | Container Apps | `fhir-service`, `servicio-gestion-pacientes`, `servicio-ingesta-mediciones`, `servicio-evaluacion-mediciones`, `servicio-alertas`, `redis` |
| | API Management (Developer_1) | `apim-app-salud-{sufijo}` |
| | App Service Plan F1 (gratuito, `belgiumcentral`) | `plan-web-app-salud` |
| | Web Apps: portal y simulador del reloj | `front-app-salud-{sufijo}`, `simulador-app-salud-{sufijo}` |
| **Persistencia** | PostgreSQL Flexible Server (B_Standard_B1ms, 32 GB) | `pg-app-salud-{sufijo}` (bases de datos `hapi` y `alertas`) |
| | Storage Account (colas `mediciones-ingestadas`, `alertar`) | `stappsalud{sufijo}` |
| **Mensajería** | Event Hubs Namespace (Basic) + Event Hub | `evh-app-salud-{sufijo}` / `mediciones-dispositivo` |
| **Seguridad** | Key Vault (RBAC) | `kv-app-salud-{sufijo}` |
| | User Assigned Managed Identity | `id-app-salud` |

### Estructura del código

| Archivo | Contenido |
|---|---|
| `providers.tf` | Versiones de Terraform y de los proveedores `azurerm` y `azapi` |
| `main.tf` | Grupo de recursos |
| `variables.tf` | Variables de entrada (secretos sin valor por defecto, rangos de red, SKUs, región) |
| `output.tf` | Salidas: URLs, nombres y cadenas de conexión (marcadas `sensitive`) |
| `network.tf` | **Capa de red**: VNet, subredes, NSGs, tablas de rutas y DNS privado |
| `hapi.tf` | Entorno de Container Apps (integrado en la VNet) y `fhir-service` |
| `servicios.tf` | Los cuatro microservicios (Azure Functions en contenedor), cada uno con su [sidecar de healthcheck](../services/health-sidecar/README.md) |
| `redis.tf` | Redis como Container App con ingress TCP interno |
| `postgres.tf` | **Capa de persistencia**: PostgreSQL Flexible Server con acceso privado |
| `postgres-contenedor.tf` | Alternativa para demos (`pg_en_contenedor = true`): PostgreSQL como Container App, sin disco persistente. Se usa cuando la región no tiene capacidad para el servidor gestionado |
| `storage.tf` | Storage Account y colas |
| `eventhub.tf` | Event Hubs y reglas de autorización (envío / escucha) |
| `keyvault.tf` | Key Vault, identidad administrada, roles RBAC y secretos |
| `apim.tf` | API Management: APIs, operaciones, política `x-functions-key`, producto y suscripción |
| `apim-health.tf` | Healthcheck agregado del APIM (`GET /health`), que consulta a los cuatro microservicios |
| `webapps.tf` | Portal web y simulador en App Service (plan F1), con acceso público |
| `terraform.tfvars.example` | Plantilla de valores (el `terraform.tfvars` ejemplo de que variables poner) |

---

## 2. Capa de red

La capa de red separa la aplicación en dos subredes con propósitos distintos y aplica **mínimo privilegio** con NSGs: cada subred solo permite el tráfico que sus servicios necesitan y termina con una regla explícita `Deny-All` (prioridad 4096).

![Capa de red](../docs/img/capa-red.png)

### 2.1 VNet y subredes

| Subred | Rango | Tipo | Delegación | Por qué |
|---|---|---|---|---|
| `snet-apps` | 10.10.0.0/23 | **Pública** | `Microsoft.App/environments` | Aloja el entorno de Container Apps. Las apps con ingress externo se publican por la IP pública del entorno; el resto del tráfico queda dentro de la VNet. |
| `snet-postgres` | 10.10.2.0/28 | **Privada** | `Microsoft.DBforPostgreSQL/flexibleServers` | PostgreSQL vive aquí **sin endpoint público** (`public_network_access_enabled = false`). Solo se alcanza desde `snet-apps`. |

### 2.2 Grupos de seguridad (mínimo privilegio)

**`nsg-snet-apps`**

| Dirección | Prioridad | Regla | Origen → Destino | Puertos | Motivo |
|---|---|---|---|---|---|
| Entrada | 100 | `Allow-Apps-Intra-Subnet` | snet-apps → snet-apps | * | HTTP interno entre servicios y Redis (6379) |
| Entrada | 110 | `Allow-AzureLoadBalancer-Probes` | AzureLoadBalancer → snet-apps | 30000-32767 | Sondas de salud del entorno |
| Entrada | 4096 | `Deny-All-Inbound` | * → * | * | Todo lo demás se bloquea |
| Salida | 100 | `Allow-Apps-Intra-Subnet-Out` | snet-apps → snet-apps | * | Comunicación entre apps |
| Salida | 110 | `Allow-Postgres-Out` | snet-apps → snet-postgres | 5432 | `fhir-service` y `servicio-alertas` → PostgreSQL |
| Salida | 120 | `Allow-HTTPS-Out` | snet-apps → Internet | 443 | GHCR / Docker Hub, Entra ID, Key Vault, Storage, APIM |
| Salida | 130 | `Allow-EventHub-AMQP-Out` | snet-apps → EventHub | 5671-5672 | Trigger de Event Hubs de `servicio-ingesta-mediciones` |
| Salida | 140 | `Allow-SMTP-Out` | snet-apps → Internet | 587 | `servicio-alertas` → SMTP |
| Salida | 4096 | `Deny-All-Outbound` | * → * | * | Todo lo demás se bloquea |

**`nsg-snet-postgres`**

| Dirección | Prioridad | Regla | Origen → Destino | Puertos | Motivo |
|---|---|---|---|---|---|
| Entrada | 100 | `Allow-Postgres-From-Apps` | snet-apps → snet-postgres | 5432/TCP | Solo las Container Apps llegan a la base de datos |
| Entrada | 4096 | `Deny-All-Inbound` | * → * | * | Nadie más, ni siquiera desde otras partes de la VNet |

Antes de este hito PostgreSQL tenía acceso público con la regla de firewall `AllowAllAzureServices` (0.0.0.0), que lo abría a **cualquier** servicio de Azure, incluidos los de otros clientes. Esa regla se eliminó.

> **Nota sobre el ingress público:** en un entorno de Container Apps con *workload profiles* e ingress externo, el tráfico desde Internet entra por la IP pública del entorno y no atraviesa la subred ([documentación de Azure](https://learn.microsoft.com/azure/container-apps/firewall-integration)). Por eso la entrada pública se controla en el APIM (suscripción y clave) y el NSG de entrada solo filtra el tráfico interno de la VNet.

### 2.3 Tablas de rutas

| Tabla | Subred | Rutas |
|---|---|---|
| `rt-snet-apps` | snet-apps | `0.0.0.0/0 → Internet` (salida explícita; punto de extensión para enrutar por un firewall) · `10.10.2.0/28 → VnetLocal` |
| `rt-snet-postgres` | snet-postgres | `10.10.0.0/23 → VnetLocal` (la base de datos solo intercambia tráfico con las apps) |

### 2.4 DNS privado

`fhir-service` y `servicio-alertas` se conectan a `pg-app-salud-{sufijo}.postgres.database.azure.com`. Como el servidor ya no tiene IP pública, la zona `app-salud.private.postgres.database.azure.com`, vinculada a `vnet-app-salud`, hace que ese FQDN resuelva a su **IP privada** dentro de la VNet. Fuera de la VNet, el nombre no lleva a ninguna IP alcanzable. Azure exige esta zona para crear un PostgreSQL Flexible Server con acceso privado.

---

## 3. Capa de cómputo y capa de persistencia

**Cómputo (PaaS para contenedores):** Azure Container Apps sobre el entorno `cae-app-salud`, con perfil *Consumption*. Cada servicio escala de 0 a 1 réplica según su disparador: HTTP para gestión e ingesta, Event Hubs y colas de Storage con KEDA para ingesta, evaluación y alertas. Redis mantiene 1 réplica fija con ingress TCP solo interno. El APIM es la puerta de entrada pública y añade el header `x-functions-key` hacia los servicios.

**Persistencia:** PostgreSQL Flexible Server administrado (`B_Standard_B1ms`, 32 GB, backups de 7 días) con dos bases de datos: `hapi` para HAPI FHIR y `alertas` para el registro de alertas enviadas por `servicio-alertas` (opcional: si falla, los correos se siguen enviando), y una Storage Account (LRS) para las colas y el `AzureWebJobsStorage` de las Functions.

### Portal y simulador (App Service)

El [portal](../frontend/README.md) y el [simulador del reloj](../simulador-dispositivo/README.md) comparten un plan **F1, gratuito**. Terraform crea las Web Apps vacías y el [CD](../.github/workflows/README.md) publica el código.

- **Región:** `belgiumcentral` (variable `web_location`), porque la suscripción no tiene cuota de F1 en `polandcentral`. También la hay en `austriaeast` y `denmarkeast`. Las tres están en la UE.
- **Acceso: público y sin login.** Cualquiera con la dirección puede ver y editar los pacientes o enviar mediciones, así que **solo se deben usar datos de prueba**.
- **Destino del portal:** el APIM si `crear_apim = true`; si no, cada servicio directamente.
- **Claves:** se guardan como configuración de cada Web App (cifrada en reposo), no en el código ni en el navegador.
- **Límites de F1:** 60 minutos de CPU al día y 165 MB de salida al día. Al superarlos la app se detiene hasta el día siguiente, sin cargo. Sin visitas se duerme y la primera carga es lenta.

```powershell
terraform output web_urls     # direcciones del portal y del simulador
```

---

## 5. Despliegue

```powershell
cd infrastructure
az login
Copy-Item terraform.tfvars.example terraform.tfvars   # y completar los valores
terraform init
terraform plan -out main.tfplan
terraform apply main.tfplan
```

---

## 6. Estado deseado: despliegue inicial

**`terraform plan`**

<img width="931" height="390" alt="terraform plan" src="https://github.com/user-attachments/assets/e09224f8-d737-4ad0-ad27-835419c28a3f" />

**`terraform apply`** del plan

<img width="1269" height="386" alt="terraform apply" src="https://github.com/user-attachments/assets/c78c2c89-31f3-4f57-9a45-e0160a1e834e" />

**Recursos creados en Azure**

<img width="1919" height="418" alt="Recursos en Azure" src="https://github.com/user-attachments/assets/dd5bf019-d971-4db9-b103-d9e5342f4fc9" />

<img width="1839" height="817" alt="Recursos en Azure" src="https://github.com/user-attachments/assets/0dfaeb58-b63e-4002-97da-a8f69b356d09" />

<img width="1840" height="870" alt="Recursos en Azure" src="https://github.com/user-attachments/assets/ef79a076-7370-4fd4-a0f0-dad4b5172c07" />

### Verificación funcional de punta a punta

Con un script de pruebas ([`probar-app-salud.ps1`](https://github.com/user-attachments/files/35878877/probar-app-salud.-.script.ps.txt)) se prueba la aplicación de punta a punta para comprobar que todos los componentes responden correctamente con la nueva capa de red (incluida la conexión de `fhir-service` a PostgreSQL por IP privada).

<img width="1765" height="874" alt="Ejecución del script de pruebas" src="https://github.com/user-attachments/assets/112698b6-b336-4889-8600-de9d2e860d9f" />

<img width="1908" height="586" alt="Ejecución del script de pruebas" src="https://github.com/user-attachments/assets/194151f3-63b9-4922-936b-96746e31f871" />

Correo de alerta recibido (enviado por `servicio-alertas` por SMTP 587, permitido en `nsg-snet-apps`):

<img width="369" height="800" alt="Correo de alerta" src="https://github.com/user-attachments/assets/cb4b0bd8-2c38-4133-8b57-b7dfa523b3a5" />

**Estado deseado del recurso que se va a alterar:** `nsg-snet-postgres` solo tiene la regla `Allow-Postgres-From-Apps` (5432, origen `10.10.0.0/23`) y el `Deny-All-Inbound`.

![NSG de PostgreSQL en el estado deseado](../docs/img/hito3/01-nsg-postgres-estado-deseado.png)

---

## 7. Experimento del patrón Reconciler

El patrón Reconciler compara continuamente el **estado deseado** (el código) con el **estado observado** (la nube) y actúa para eliminar la diferencia. Terraform lo implementa en dos pasos: `plan` observa y calcula la diferencia, y `apply` reconcilia.

### 7.1 Inducción de drift (consola web de Azure)

Se hicieron **dos cambios manuales** en el portal, sobre recursos de distinta capa:

**Drift 1. Seguridad de red:** en `nsg-snet-postgres` se agregó la regla de entrada `Allow-Postgres-Internet` (prioridad 200, origen **Any**, destino Any, puerto 8080, protocolo Any, **Allow**). Simula a alguien que abre la subred privada de la base de datos "temporalmente".

![Nueva regla de entrada en el NSG](../docs/img/hito3/02-drift-nsg-regla-nueva.png)

![Nombre y prioridad de la regla](../docs/img/hito3/03-drift-nsg-regla-nombre-prioridad.png)

**Drift 2. Cómputo:** en `servicio-alertas` -> *Scale* se cambió **Max replicas de 1 a 3** y se guardó como nueva revisión.

![Max replicas cambiado a 3](../docs/img/hito3/04-drift-alertas-max-replicas.png)

### 7.2 Fase de observación (`terraform plan`)

Terraform refresca el estado real, lo compara con el código y muestra la discrepancia exacta en cada recurso:

```text
  # azurerm_container_app.alertas will be updated in-place
  ~ resource "azurerm_container_app" "alertas" {
        name                  = "servicio-alertas"
      - workload_profile_name = "Consumption" -> null
      ~ template {
          ~ max_replicas      = 3 -> 1
        }
    }

  # azurerm_network_security_group.postgres will be updated in-place
  ~ resource "azurerm_network_security_group" "postgres" {
        name          = "nsg-snet-postgres"
      ~ security_rule = [
          - {
              - access                      = "Allow"
              - destination_address_prefix  = "*"
              - destination_port_range      = "8080"
              ...
            },
        ]
    }

Plan: 0 to add, 7 to change, 0 to destroy.
```

![Plan: drift en servicio-alertas](../docs/img/hito3/05-plan-drift-alertas.png)

![Plan: drift en el NSG de PostgreSQL](../docs/img/hito3/06-plan-drift-nsg.png)

![Resumen del plan](../docs/img/hito3/07-plan-resumen.png)

Terraform detectó los dos cambios: quiere devolver `max_replicas` de `3` a `1` y **eliminar** la regla `Allow-Postgres-Internet`, que no existe en el código. Las reglas declaradas en `azurerm_network_security_group` son la lista completa permitida, así que cualquier regla añadida a mano se considera drift.

### 7.3 Fase de reconciliación (`terraform apply`)

Se aprueba el mismo plan (`Plan: 0 to add, 7 to change, 0 to destroy`) y el `apply` termina mostrando las salidas de la infraestructura:

![Apply y outputs tras la reconciliación](../docs/img/hito3/08-apply-reconciliacion-outputs.png)

En el portal, la infraestructura volvió al estado definido en el código:

- `servicio-alertas` vuelve a **Max replicas = 1**, en una nueva revisión (`servicio-alertas--0000002`) creada por Terraform.

![servicio-alertas reconciliado](../docs/img/hito3/09-alertas-reconciliado.png)

- `nsg-snet-postgres` vuelve a tener solo `Allow-Postgres-From-Apps` y `Deny-All-Inbound`; la regla `Allow-Postgres-Internet` desapareció.

![NSG de PostgreSQL reconciliado](../docs/img/hito3/10-nsg-postgres-reconciliado.png)

---

## 8. Verificación de apagado (teardown)

Para que la infraestructura no siga generando costos fuera de las horas de laboratorio, se destruye por completo:

```powershell
terraform plan -destroy -out main.destroy.tfplan
terraform apply main.destroy.tfplan
```

Terraform planifica la eliminación de los **61 recursos** administrados y de todas las salidas:

![Plan de destrucción: 61 recursos](../docs/img/hito3/11-destroy-plan.png)

![Salidas eliminadas](../docs/img/hito3/12-destroy-outputs.png)

Al confirmar con `yes`, Terraform elimina los recursos y termina con `Destroy complete! Resources: 61 destroyed.`