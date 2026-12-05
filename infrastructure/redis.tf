# Redis como Container App (imagen oficial, como en el docker compose).
# Mucho mas barato que Azure Managed Redis (~15 USD/mes fijos). Solo es accesible dentro del entorno
# y sin persistencia: si se reinicia, se pierde el conteo de mediciones fuera de rango (ventana de 3 min).
# Requiere un entorno ESTANDAR: Express no admite ingress TCP.
resource "azurerm_container_app" "redis" {
  name                         = "redis"
  resource_group_name          = azurerm_resource_group.app-salud-cc.name
  container_app_environment_id = azurerm_container_app_environment.env.id
  revision_mode                = "Single"
  workload_profile_name        = "Consumption" # Azure lo asigna; declararlo evita una diferencia en cada plan

  depends_on = [azapi_resource_action.env_estandar]

  template {
    # 1 replica: con TCP no hay escalado a cero fiable; en reposo se cobra la tarifa idle (baja)
    min_replicas = 1
    max_replicas = 1

    container {
      name    = "redis"
      image   = "redis:7-alpine"
      cpu     = 0.25
      memory  = "0.5Gi"
      command = ["redis-server"]
      args    = ["--appendonly", "no"]
    }
  }

  ingress {
    external_enabled = false # solo desde dentro del entorno
    transport        = "tcp"
    target_port      = 6379
    exposed_port     = 6379
    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }
}
