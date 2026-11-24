resource "azurerm_container_app_environment" "env" {
  name                = "cae-app-salud"
  location            = azurerm_resource_group.app-salud-cc.location
  resource_group_name = azurerm_resource_group.app-salud-cc.name
}

resource "azurerm_container_app" "hapi" {
  name                         = "fhir-service"
  resource_group_name          = azurerm_resource_group.app-salud-cc.name
  container_app_environment_id = azurerm_container_app_environment.env.id
  revision_mode                = "Single"

  depends_on = [
    azurerm_postgresql_flexible_server_database.hapi,
    azurerm_postgresql_flexible_server_firewall_rule.azure,
  ]

  secret {
    name  = "db-password"
    value = var.db_password
  }

  template {
    min_replicas = 0   # escala a cero: no se cobra consumo sin tráfico
    max_replicas = 1

    container {
      name   = "hapi"
      image  = "hapiproject/hapi:latest"   # luego fija una versión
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