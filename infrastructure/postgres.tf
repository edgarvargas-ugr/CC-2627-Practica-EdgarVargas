resource "azurerm_postgresql_flexible_server" "pg" {
  name                          = "pg-app-salud-${random_id.sufijo.hex}" # nombre único global
  resource_group_name           = azurerm_resource_group.app-salud-cc.name
  location                      = azurerm_resource_group.app-salud-cc.location
  version                       = "16"
  sku_name                      = "B_Standard_B1ms"
  storage_mb                    = 32768 # 32 GB, el mínimo
  backup_retention_days         = 7
  geo_redundant_backup_enabled  = false
  administrator_login           = "hapiadmin"
  administrator_password        = var.db_password
  public_network_access_enabled = true
  zone                          = var.pg_zone
}

resource "random_id" "sufijo" { byte_length = 3 }

resource "azurerm_postgresql_flexible_server_database" "hapi" {
  name      = "hapi"
  server_id = azurerm_postgresql_flexible_server.pg.id
}

# La doc usa 0.0.0.0–0.0.0.0 para permitir "servicios de Azure"
resource "azurerm_postgresql_flexible_server_firewall_rule" "azure" {
  name             = "AllowAllAzureServices"
  server_id        = azurerm_postgresql_flexible_server.pg.id
  start_ip_address = "0.0.0.0"
  end_ip_address   = "0.0.0.0"
}