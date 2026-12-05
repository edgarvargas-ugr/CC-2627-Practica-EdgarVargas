resource "azurerm_postgresql_flexible_server" "pg" {
  name                         = "pg-app-salud-${random_id.sufijo.hex}" # nombre único global
  resource_group_name          = azurerm_resource_group.app-salud-cc.name
  location                     = azurerm_resource_group.app-salud-cc.location
  version                      = "16"
  sku_name                     = "B_Standard_B1ms"
  storage_mb                   = 32768 # 32 GB, el mínimo
  backup_retention_days        = 7
  geo_redundant_backup_enabled = false
  administrator_login          = "hapiadmin"
  administrator_password       = var.db_password
  zone                         = var.pg_zone

  # Acceso privado: el servidor vive en la subred delegada snet-postgres,
  # sin endpoint publico. Solo la subred de apps llega al 5432 (ver network.tf).
  public_network_access_enabled = false
  delegated_subnet_id           = azurerm_subnet.postgres.id
  private_dns_zone_id           = azurerm_private_dns_zone.postgres.id

  depends_on = [
    azurerm_private_dns_zone_virtual_network_link.postgres,
    azurerm_subnet_network_security_group_association.postgres,
    azurerm_subnet_route_table_association.postgres,
  ]
}

resource "random_id" "sufijo" { byte_length = 3 }

resource "azurerm_postgresql_flexible_server_database" "hapi" {
  name      = "hapi"
  server_id = azurerm_postgresql_flexible_server.pg.id
}

# Ya no hay regla de firewall "AllowAllAzureServices": con acceso privado el
# servidor no tiene endpoint publico y el control lo hace nsg-snet-postgres.