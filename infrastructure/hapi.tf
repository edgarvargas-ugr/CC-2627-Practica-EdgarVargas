resource "azurerm_container_app_environment" "env" {
  name                = "cae-app-salud"
  location            = azurerm_resource_group.app-salud-cc.location
  resource_group_name = azurerm_resource_group.app-salud-cc.name

  # Integracion con la VNet (subred snet-apps). Entorno externo: las apps con
  # ingress externo se siguen publicando por la IP publica del entorno.
  infrastructure_subnet_id       = azurerm_subnet.apps.id
  internal_load_balancer_enabled = false
  # Grupo de recursos que Azure crea para la infraestructura del entorno; se fija
  # para que no aparezca como diferencia en cada plan.
  infrastructure_resource_group_name = "rg-app-salud-cae-infra"

  depends_on = [
    azurerm_subnet_network_security_group_association.apps,
    azurerm_subnet_route_table_association.apps,
  ]

  # Perfil Consumption explicito: entorno estandar (sin el, Azure lo creo en modo Express,
  # que no admite Key Vault, volumenes de secretos ni reglas de escala por cola)
  workload_profile {
    name                  = "Consumption"
    workload_profile_type = "Consumption"
  }
}

# Azure crea el entorno en modo Express si la peticion no indica el modo (azurerm no lo envia).
# Express no admite Key Vault, volumenes de secretos, ingress TCP ni reglas de escala por cola.
# Este PATCH lo convierte a estandar (WorkloadProfiles) en el mismo sitio, sin recrearlo.
# Si algun dia hay que reenviarlo: terraform apply -replace=azapi_resource_action.env_estandar
resource "azapi_resource_action" "env_estandar" {
  type        = "Microsoft.App/managedEnvironments@2025-10-02-preview"
  resource_id = azurerm_container_app_environment.env.id
  method      = "PATCH"

  body = {
    properties = {
      environmentMode = "WorkloadProfiles"
    }
  }
}

resource "azurerm_container_app" "hapi" {
  name                         = "fhir-service"
  resource_group_name          = azurerm_resource_group.app-salud-cc.name
  container_app_environment_id = azurerm_container_app_environment.env.id
  revision_mode                = "Single"
  workload_profile_name        = "Consumption" # Azure lo asigna; declararlo evita una diferencia en cada plan

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.apps.id]
  }


  depends_on = [
    azapi_resource_action.env_estandar,
    azurerm_role_assignment.kv_apps,
    azurerm_postgresql_flexible_server_database.hapi,
  ]

  secret {
    name                = "db-password"
    key_vault_secret_id = azurerm_key_vault_secret.db_password.versionless_id
    identity            = azurerm_user_assigned_identity.apps.id
  }

  template {
    min_replicas = 0 # escala a cero: no se cobra consumo sin tráfico
    max_replicas = 1

    container {
      name   = "hapi"
      image  = "hapiproject/hapi:latest" # luego fija una versión
      cpu    = 1.0
      memory = "2Gi"

      env {
        name  = "SPRING_DATASOURCE_URL"
        value = "jdbc:postgresql://${azurerm_postgresql_flexible_server.pg.fqdn}:5432/hapi?sslmode=require"
      }
      env {
        name  = "SPRING_DATASOURCE_USERNAME"
        value = "hapiadmin"
      }
      env {
        name        = "SPRING_DATASOURCE_PASSWORD"
        secret_name = "db-password"
      }
      env {
        name  = "SPRING_DATASOURCE_DRIVERCLASSNAME"
        value = "org.postgresql.Driver"
      }
      env {
        name  = "SPRING_JPA_PROPERTIES_HIBERNATE_DIALECT"
        value = "ca.uhn.fhir.jpa.model.dialect.HapiFhirPostgresDialect"
      }
      env {
        name  = "SPRING_JPA_PROPERTIES_HIBERNATE_SEARCH_ENABLED"
        value = "false"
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

output "fhir_url" {
  value = "https://${azurerm_container_app.hapi.ingress[0].fqdn}/fhir/metadata"
}