# Opcion B: PostgreSQL como Container App, para cuando Azure no tiene capacidad para el servidor
# gestionado (RegionalAllocationFailed). Se activa con pg_en_contenedor = true.
# SOLO PARA DEMOS: no tiene disco persistente ni copias de seguridad. Si el contenedor se reinicia,
# se pierden los pacientes, las mediciones y las alertas guardadas.

locals {
  pg_usuario = "hapiadmin"
  pg_host    = var.pg_en_contenedor ? azurerm_container_app.postgres[0].name : azurerm_postgresql_flexible_server.pg[0].fqdn
  # El contenedor no tiene certificado: ese trafico va sin TLS, pero no sale del entorno de Container Apps
  pg_ssl = var.pg_en_contenedor ? "disable" : "require"
}

resource "azurerm_container_app" "postgres" {
  count = var.pg_en_contenedor ? 1 : 0

  name                         = "postgres"
  resource_group_name          = azurerm_resource_group.app-salud-cc.name
  container_app_environment_id = azurerm_container_app_environment.env.id
  revision_mode                = "Single"
  workload_profile_name        = "Consumption" # Azure lo asigna; declararlo evita una diferencia en cada plan

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.apps.id]
  }

  depends_on = [azapi_resource_action.env_estandar, azurerm_role_assignment.kv_apps]

  secret {
    name                = "db-password"
    key_vault_secret_id = azurerm_key_vault_secret.db_password.versionless_id
    identity            = azurerm_user_assigned_identity.apps.id
  }
  # No es secreto: se usa un secreto para montarlo como archivo. La imagen lo ejecuta al inicializarse
  secret {
    name  = "init-sql"
    value = "CREATE DATABASE alertas;"
  }

  template {
    # Siempre 1 replica: si escalara a cero se perderian los datos, y dos no los compartirian
    min_replicas = 1
    max_replicas = 1

    volume {
      name         = "init"
      storage_type = "Secret"
    }

    container {
      name   = "postgres"
      image  = "postgres:16-alpine"
      cpu    = 0.5
      memory = "1Gi"

      env {
        name  = "POSTGRES_DB"
        value = "hapi"
      }
      env {
        name  = "POSTGRES_USER"
        value = local.pg_usuario
      }
      env {
        name        = "POSTGRES_PASSWORD"
        secret_name = "db-password"
      }

      # Durante la inicializacion solo escucha en el socket local: el 5432 abre cuando ya existen las dos bases
      startup_probe {
        transport = "TCP"
        port      = 5432
      }
      readiness_probe {
        transport = "TCP"
        port      = 5432
      }

      volume_mounts {
        name     = "init"
        path     = "/docker-entrypoint-initdb.d/alertas.sql"
        sub_path = "init-sql"
      }
    }
  }

  ingress {
    external_enabled = false # solo desde dentro del entorno
    transport        = "tcp"
    target_port      = 5432
    exposed_port     = 5432
    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }
}
