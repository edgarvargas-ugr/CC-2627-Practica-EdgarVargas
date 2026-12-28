locals {
  imagen_base = "ghcr.io/edgarvargas-ugr/cc-2627-practica-edgarvargas"
  fhir_url    = "https://${azurerm_container_app.hapi.ingress[0].fqdn}/fhir"

  # Sidecar de healthcheck: su version la fija Terraform, no el CD
  health_sidecar_image = "${local.imagen_base}/health-sidecar:${var.health_sidecar_tag}"

  # host.json de secretos de las Functions (equivale al "configs" del docker compose)
  functions_host_secrets = jsonencode({
    masterKey    = { name = "master", value = var.functions_master_key, encrypted = false }
    functionKeys = []
    systemKeys   = []
  })

  # Redis interno del entorno (Container App "redis"), sin TLS ni clave
  redis_connection = "${azurerm_container_app.redis.name}:6379"
}

# ---------------- gestion-pacientes (HTTP) ----------------
resource "azurerm_container_app" "gestion" {
  name                         = "servicio-gestion-pacientes"
  resource_group_name          = azurerm_resource_group.app-salud-cc.name
  container_app_environment_id = azurerm_container_app_environment.env.id
  revision_mode                = "Single"
  workload_profile_name        = "Consumption" # Azure lo asigna; declararlo evita una diferencia en cada plan

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.apps.id]
  }

  depends_on = [azapi_resource_action.env_estandar, azurerm_role_assignment.kv_apps]

  # La imagen (y el sufijo de revision) la despliega el workflow de CD (.github/workflows/cd.yml)
  # con la etiqueta inmutable sha-<commit>. Terraform crea la app con var.image_tag y despues
  # no revierte la imagen desplegada por el CD a "latest" en cada plan.
  lifecycle {
    ignore_changes = [
      template[0].container[0].image,
      template[0].revision_suffix,
    ]
  }

  secret {
    name  = "host-json"
    value = local.functions_host_secrets
  }

  template {
    min_replicas = 0
    max_replicas = 1

    volume {
      name         = "functions-secrets"
      storage_type = "Secret"
    }

    container {
      name   = "gestion"
      image  = "${local.imagen_base}/servicio-gestion-pacientes:${var.image_tag}"
      cpu    = 0.5
      memory = "1Gi"

      # Probes: la revision nueva no recibe trafico hasta que el host de Functions escucha
      # en el 8080; mientras tanto la revision anterior sigue atendiendo (despliegue sin caida)
      startup_probe {
        transport = "TCP"
        port      = 8080
      }
      readiness_probe {
        transport = "TCP"
        port      = 8080
      }

      env {
        name  = "FHIR_BASE_URL"
        value = local.fhir_url
      }
      env {
        name  = "AzureWebJobsSecretStorageType"
        value = "Files"
      }

      volume_mounts {
        name     = "functions-secrets"
        path     = "/azure-functions-host/Secrets/host.json"
        sub_path = "host-json"
      }
    }

    # Sidecar de healthcheck: comparte localhost con el microservicio (services/health-sidecar)
    container {
      name   = "health-sidecar"
      image  = local.health_sidecar_image
      cpu    = 0.25
      memory = "0.5Gi"

      startup_probe {
        transport = "HTTP"
        port      = 8081
        path      = "/health/live"
      }
      liveness_probe {
        transport = "HTTP"
        port      = 8081
        path      = "/health/live"
      }
      # La replica solo esta lista si el microservicio responde por HTTP (no incluye dependencias)
      readiness_probe {
        transport        = "HTTP"
        port             = 8081
        path             = "/health/ready"
        interval_seconds = 10
        timeout          = 5
      }

      env {
        name  = "SERVICE_NAME"
        value = "servicio-gestion-pacientes"
      }
      env {
        name = "DEPENDENCY_CHECKS"
        value = join(";", [
          "${local.fhir_url}/metadata",
        ])
      }
    }
  }

  ingress {
    external_enabled = true
    target_port      = 8080
    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }
}

# ---------------- ingesta-mediciones (HTTP + cola) ----------------
resource "azurerm_container_app" "ingesta" {
  name                         = "servicio-ingesta-mediciones"
  resource_group_name          = azurerm_resource_group.app-salud-cc.name
  container_app_environment_id = azurerm_container_app_environment.env.id
  revision_mode                = "Single"
  workload_profile_name        = "Consumption" # Azure lo asigna; declararlo evita una diferencia en cada plan

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.apps.id]
  }


  depends_on = [azapi_resource_action.env_estandar, azurerm_role_assignment.kv_apps, azurerm_storage_queue.mediciones_ingestadas]

  # La imagen (y el sufijo de revision) la despliega el workflow de CD (.github/workflows/cd.yml)
  # con la etiqueta inmutable sha-<commit>. Terraform crea la app con var.image_tag y despues
  # no revierte la imagen desplegada por el CD a "latest" en cada plan.
  lifecycle {
    ignore_changes = [
      template[0].container[0].image,
      template[0].revision_suffix,
    ]
  }

  secret {
    name  = "host-json"
    value = local.functions_host_secrets
  }
  secret {
    name                = "storage-conn"
    key_vault_secret_id = azurerm_key_vault_secret.storage_conn.versionless_id
    identity            = azurerm_user_assigned_identity.apps.id
  }
  secret {
    name                = "eventhub-conn"
    key_vault_secret_id = azurerm_key_vault_secret.eventhub_listen.versionless_id
    identity            = azurerm_user_assigned_identity.apps.id
  }

  template {
    min_replicas = 0
    max_replicas = 1

    volume {
      name         = "functions-secrets"
      storage_type = "Secret"
    }

    container {
      name   = "ingesta"
      image  = "${local.imagen_base}/servicio-ingesta-mediciones:${var.image_tag}"
      cpu    = 0.5
      memory = "1Gi"

      # Probes: la revision nueva no recibe trafico hasta que el host de Functions escucha
      # en el 8080; mientras tanto la revision anterior sigue atendiendo (despliegue sin caida)
      startup_probe {
        transport = "TCP"
        port      = 8080
      }
      readiness_probe {
        transport = "TCP"
        port      = 8080
      }

      env {
        name  = "FHIR_BASE_URL"
        value = local.fhir_url
      }
      env {
        name        = "AzureWebJobsStorage"
        secret_name = "storage-conn"
      }
      env {
        name        = "EventHubConnection"
        secret_name = "eventhub-conn"
      }
      env {
        name  = "AzureWebJobsSecretStorageType"
        value = "Files"
      }

      volume_mounts {
        name     = "functions-secrets"
        path     = "/azure-functions-host/Secrets/host.json"
        sub_path = "host-json"
      }
    }

    # Sidecar de healthcheck: comparte localhost con el microservicio (services/health-sidecar)
    container {
      name   = "health-sidecar"
      image  = local.health_sidecar_image
      cpu    = 0.25
      memory = "0.5Gi"

      startup_probe {
        transport = "HTTP"
        port      = 8081
        path      = "/health/live"
      }
      liveness_probe {
        transport = "HTTP"
        port      = 8081
        path      = "/health/live"
      }
      # La replica solo esta lista si el microservicio responde por HTTP (no incluye dependencias)
      readiness_probe {
        transport        = "HTTP"
        port             = 8081
        path             = "/health/ready"
        interval_seconds = 10
        timeout          = 5
      }

      env {
        name  = "SERVICE_NAME"
        value = "servicio-ingesta-mediciones"
      }
      env {
        name = "DEPENDENCY_CHECKS"
        value = join(";", [
          "${local.fhir_url}/metadata",
          "tcp://${azurerm_storage_account.st.primary_queue_host}:443",
          "tcp://${azurerm_eventhub_namespace.evh.name}.servicebus.windows.net:5671",
        ])
      }
    }

    # Al definir una regla propia se pierde la de HTTP por defecto: se declara de nuevo
    http_scale_rule {
      name                = "http"
      concurrent_requests = "10"
    }

    # Despierta la app cuando hay eventos sin procesar en el Event Hub
    custom_scale_rule {
      name             = "eventhub-mediciones"
      custom_rule_type = "azure-eventhub"
      metadata = {
        consumerGroup             = "$Default"
        unprocessedEventThreshold = "1"
        blobContainer             = "azure-webjobs-eventhub"
        checkpointStrategy        = "azureFunction"
      }
      authentication {
        secret_name       = "eventhub-conn"
        trigger_parameter = "connection"
      }
      authentication {
        secret_name       = "storage-conn"
        trigger_parameter = "storageConnection"
      }
    }
  }

  ingress {
    external_enabled = true
    target_port      = 8080
    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }
}

# ---------------- evaluacion-mediciones (cola; ingress solo para el healthcheck) ----------------
resource "azurerm_container_app" "evaluacion" {
  name                         = "servicio-evaluacion-mediciones"
  resource_group_name          = azurerm_resource_group.app-salud-cc.name
  container_app_environment_id = azurerm_container_app_environment.env.id
  revision_mode                = "Single"
  workload_profile_name        = "Consumption" # Azure lo asigna; declararlo evita una diferencia en cada plan

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.apps.id]
  }


  depends_on = [azapi_resource_action.env_estandar, azurerm_role_assignment.kv_apps, azurerm_storage_queue.mediciones_ingestadas, azurerm_storage_queue.alertar]

  # La imagen (y el sufijo de revision) la despliega el workflow de CD (.github/workflows/cd.yml)
  # con la etiqueta inmutable sha-<commit>. Terraform crea la app con var.image_tag y despues
  # no revierte la imagen desplegada por el CD a "latest" en cada plan.
  lifecycle {
    ignore_changes = [
      template[0].container[0].image,
      template[0].revision_suffix,
    ]
  }

  # Clave de las Functions: se envia al consultar /api/v1/health
  secret {
    name  = "host-json"
    value = local.functions_host_secrets
  }
  secret {
    name                = "storage-conn"
    key_vault_secret_id = azurerm_key_vault_secret.storage_conn.versionless_id
    identity            = azurerm_user_assigned_identity.apps.id
  }
  secret {
    name                = "functions-key"
    key_vault_secret_id = azurerm_key_vault_secret.functions_key.versionless_id
    identity            = azurerm_user_assigned_identity.apps.id
  }
  secret {
    name                = "redis-conn"
    key_vault_secret_id = azurerm_key_vault_secret.redis_conn.versionless_id
    identity            = azurerm_user_assigned_identity.apps.id
  }

  template {
    min_replicas = 0
    max_replicas = 1

    volume {
      name         = "functions-secrets"
      storage_type = "Secret"
    }

    container {
      name   = "evaluacion"
      image  = "${local.imagen_base}/servicio-evaluacion-mediciones:${var.image_tag}"
      cpu    = 0.5
      memory = "1Gi"

      # Probes: la revision nueva no recibe trafico hasta que el host de Functions escucha
      # en el 8080; mientras tanto la revision anterior sigue atendiendo (despliegue sin caida)
      startup_probe {
        transport = "TCP"
        port      = 8080
      }
      readiness_probe {
        transport = "TCP"
        port      = 8080
      }

      env {
        name        = "AzureWebJobsStorage"
        secret_name = "storage-conn"
      }
      env {
        name  = "SERVICIO_GESTION_PACIENTES"
        value = "https://${azurerm_container_app.gestion.ingress[0].fqdn}/api/v1/"
      }
      env {
        name        = "PACIENTES_FUNCTIONS_KEY"
        secret_name = "functions-key"
      }
      env {
        name        = "REDIS_CONNECTION"
        secret_name = "redis-conn"
      }
      env {
        name  = "AzureWebJobsSecretStorageType"
        value = "Files"
      }

      volume_mounts {
        name     = "functions-secrets"
        path     = "/azure-functions-host/Secrets/host.json"
        sub_path = "host-json"
      }
    }

    # Sidecar de healthcheck: comparte localhost con el microservicio (services/health-sidecar)
    container {
      name   = "health-sidecar"
      image  = local.health_sidecar_image
      cpu    = 0.25
      memory = "0.5Gi"

      startup_probe {
        transport = "HTTP"
        port      = 8081
        path      = "/health/live"
      }
      liveness_probe {
        transport = "HTTP"
        port      = 8081
        path      = "/health/live"
      }
      # La replica solo esta lista si el microservicio responde por HTTP (no incluye dependencias)
      readiness_probe {
        transport        = "HTTP"
        port             = 8081
        path             = "/health/ready"
        interval_seconds = 10
        timeout          = 5
      }

      env {
        name  = "SERVICE_NAME"
        value = "servicio-evaluacion-mediciones"
      }
      env {
        name = "DEPENDENCY_CHECKS"
        value = join(";", [
          "https://${azurerm_container_app.gestion.ingress[0].fqdn}/",
          "tcp://${local.redis_connection}",
          "tcp://${azurerm_storage_account.st.primary_queue_host}:443",
        ])
      }
    }

    # Escala segun los mensajes de la cola (una Function sin HTTP quedaria dormida)
    # Bloque nativo de cola: Azure devuelve las reglas "azure-queue" asi, y declararla como
    # custom_scale_rule hacia que cada plan viera una diferencia (falsa deriva en la auditoria).
    # Con autenticacion por cadena de conexion KEDA no necesita accountName.
    azure_queue_scale_rule {
      name         = "cola-mediciones"
      queue_name   = azurerm_storage_queue.mediciones_ingestadas.name
      queue_length = 1
      authentication {
        secret_name       = "storage-conn"
        trigger_parameter = "connection"
      }
    }

    # El healthcheck tambien despierta la app (sin esta regla solo la despierta la cola)
    http_scale_rule {
      name                = "http"
      concurrent_requests = "10"
    }
  }

  # Entrada HTTP solo para /api/v1/health (exige x-functions-key).
  # Con APIM se limita a su IP (el resto recibe 403); sin APIM queda abierta para consultarlo directamente.
  ingress {
    external_enabled = true
    target_port      = 8080
    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
    dynamic "ip_security_restriction" {
      for_each = var.crear_apim ? [1] : []
      content {
        name             = "solo-apim"
        action           = "Allow"
        ip_address_range = "${azurerm_api_management.apim[0].public_ip_addresses[0]}/32"
        description      = "Healthcheck agregado del APIM"
      }
    }
  }
}

# ---------------- alertas (cola + SMTP; ingress para la consulta y el healthcheck) ----------------
resource "azurerm_container_app" "alertas" {
  name                         = "servicio-alertas"
  resource_group_name          = azurerm_resource_group.app-salud-cc.name
  container_app_environment_id = azurerm_container_app_environment.env.id
  revision_mode                = "Single"
  workload_profile_name        = "Consumption" # Azure lo asigna; declararlo evita una diferencia en cada plan

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.apps.id]
  }


  depends_on = [azapi_resource_action.env_estandar, azurerm_role_assignment.kv_apps, azurerm_storage_queue.alertar]

  # La imagen (y el sufijo de revision) la despliega el workflow de CD (.github/workflows/cd.yml)
  # con la etiqueta inmutable sha-<commit>. Terraform crea la app con var.image_tag y despues
  # no revierte la imagen desplegada por el CD a "latest" en cada plan.
  lifecycle {
    ignore_changes = [
      template[0].container[0].image,
      template[0].revision_suffix,
    ]
  }

  # Clave de las Functions: se envia al consultar /api/v1/health y /api/v1/Patient/{id}/alertas
  secret {
    name  = "host-json"
    value = local.functions_host_secrets
  }
  secret {
    name                = "storage-conn"
    key_vault_secret_id = azurerm_key_vault_secret.storage_conn.versionless_id
    identity            = azurerm_user_assigned_identity.apps.id
  }
  secret {
    name                = "functions-key"
    key_vault_secret_id = azurerm_key_vault_secret.functions_key.versionless_id
    identity            = azurerm_user_assigned_identity.apps.id
  }
  secret {
    name                = "smtp-password"
    key_vault_secret_id = azurerm_key_vault_secret.smtp_password.versionless_id
    identity            = azurerm_user_assigned_identity.apps.id
  }
  secret {
    name                = "db-password"
    key_vault_secret_id = azurerm_key_vault_secret.db_password.versionless_id
    identity            = azurerm_user_assigned_identity.apps.id
  }

  template {
    min_replicas = 0
    max_replicas = 1

    volume {
      name         = "functions-secrets"
      storage_type = "Secret"
    }

    container {
      name   = "alertas"
      image  = "${local.imagen_base}/servicio-alertas:${var.image_tag}"
      cpu    = 0.5
      memory = "1Gi"

      # Probes: la revision nueva no recibe trafico hasta que el host de Functions escucha
      # en el 8080; mientras tanto la revision anterior sigue atendiendo (despliegue sin caida)
      startup_probe {
        transport = "TCP"
        port      = 8080
      }
      readiness_probe {
        transport = "TCP"
        port      = 8080
      }

      env {
        name        = "AzureWebJobsStorage"
        secret_name = "storage-conn"
      }
      env {
        name  = "SERVICIO_GESTION_PACIENTES"
        value = "https://${azurerm_container_app.gestion.ingress[0].fqdn}/api/v1/"
      }
      env {
        name        = "PACIENTES_FUNCTIONS_KEY"
        secret_name = "functions-key"
      }
      env {
        name  = "SMTP_HOST"
        value = var.smtp_host
      }
      env {
        name  = "SMTP_PORT"
        value = var.smtp_port
      }
      env {
        name  = "SMTP_USER"
        value = var.smtp_user
      }
      env {
        name        = "SMTP_PASSWORD"
        secret_name = "smtp-password"
      }

      # Registro de alertas enviadas. Opcional para el servicio: si la base falla, el correo sale igual.
      # El sidecar la comprueba en /health, pero no en /health/ready: su caida no saca la app de servicio.
      env {
        name  = "ALERTAS_DB_HOST"
        value = azurerm_postgresql_flexible_server.pg.fqdn
      }
      env {
        name  = "ALERTAS_DB_NAME"
        value = azurerm_postgresql_flexible_server_database.alertas.name
      }
      env {
        name  = "ALERTAS_DB_USER"
        value = azurerm_postgresql_flexible_server.pg.administrator_login
      }
      env {
        name        = "ALERTAS_DB_PASSWORD"
        secret_name = "db-password"
      }
      env {
        name  = "ALERTAS_DB_SSLMODE"
        value = "Require"
      }
      env {
        name  = "AzureWebJobsSecretStorageType"
        value = "Files"
      }

      volume_mounts {
        name     = "functions-secrets"
        path     = "/azure-functions-host/Secrets/host.json"
        sub_path = "host-json"
      }
    }

    # Sidecar de healthcheck: comparte localhost con el microservicio (services/health-sidecar)
    container {
      name   = "health-sidecar"
      image  = local.health_sidecar_image
      cpu    = 0.25
      memory = "0.5Gi"

      startup_probe {
        transport = "HTTP"
        port      = 8081
        path      = "/health/live"
      }
      liveness_probe {
        transport = "HTTP"
        port      = 8081
        path      = "/health/live"
      }
      # La replica solo esta lista si el microservicio responde por HTTP (no incluye dependencias)
      readiness_probe {
        transport        = "HTTP"
        port             = 8081
        path             = "/health/ready"
        interval_seconds = 10
        timeout          = 5
      }

      env {
        name  = "SERVICE_NAME"
        value = "servicio-alertas"
      }
      env {
        name = "DEPENDENCY_CHECKS"
        value = join(";", [
          "https://${azurerm_container_app.gestion.ingress[0].fqdn}/",
          "tcp://${azurerm_storage_account.st.primary_queue_host}:443",
          "tcp://${var.smtp_host}:${var.smtp_port}",
          "http://127.0.0.1:8080/api/v1/health/registro", # base de datos de alertas
        ])
      }
    }

    # Bloque nativo de cola: Azure devuelve las reglas "azure-queue" asi, y declararla como
    # custom_scale_rule hacia que cada plan viera una diferencia (falsa deriva en la auditoria).
    # Con autenticacion por cadena de conexion KEDA no necesita accountName.
    azure_queue_scale_rule {
      name         = "cola-alertas"
      queue_name   = azurerm_storage_queue.alertar.name
      queue_length = 1
      authentication {
        secret_name       = "storage-conn"
        trigger_parameter = "connection"
      }
    }

    # Las consultas HTTP tambien despiertan la app (sin esta regla solo la despierta la cola)
    http_scale_rule {
      name                = "http"
      concurrent_requests = "10"
    }
  }

  # Entrada HTTP para la consulta de alertas y /api/v1/health (exige x-functions-key).
  # Con APIM se limita a su IP (el resto recibe 403); sin APIM queda abierta para consultarlo directamente.
  ingress {
    external_enabled = true
    target_port      = 8080
    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
    dynamic "ip_security_restriction" {
      for_each = var.crear_apim ? [1] : []
      content {
        name             = "solo-apim"
        action           = "Allow"
        ip_address_range = "${azurerm_api_management.apim[0].public_ip_addresses[0]}/32"
        description      = "Consulta de alertas y healthcheck agregado del APIM"
      }
    }
  }
}
