# Opcion A (por defecto): servidor gestionado. Con var.pg_en_contenedor = true se usa la opcion B (postgres-contenedor.tf)
resource "azurerm_postgresql_flexible_server" "pg" {
  count = var.pg_en_contenedor ? 0 : 1

  name                         = "pg-app-salud-${random_id.sufijo.hex}" # nombre único global
  resource_group_name          = azurerm_resource_group.app-salud-cc.name
  location                     = azurerm_resource_group.app-salud-cc.location
  version                      = "16"
  sku_name                     = var.pg_sku
  storage_mb                   = 32768 # 32 GB, el mínimo
  backup_retention_days        = 7
  geo_redundant_backup_enabled = false
  administrator_login          = local.pg_usuario
  administrator_password       = var.db_password
  zone                         = var.pg_zone == "" ? null : var.pg_zone

  # Acceso privado: el servidor vive en la subred delegada snet-postgres,
  # sin endpoint publico. Solo la subred de apps llega al 5432 (ver network.tf).
  public_network_access_enabled = false
  delegated_subnet_id           = azurerm_subnet.postgres.id
  private_dns_zone_id           = azurerm_private_dns_zone.postgres.id

  # La zona solo se elige al crear el servidor: Azure no deja moverla despues
  # (salvo intercambiandola con la standby de alta disponibilidad, que aqui no hay).
  # Sin esto, si la zona real difiere de var.pg_zone (Azure eligio otra, o el
  # estado viene de un apply con otro pg_zone), el plan intenta cambiarla y el
  # apply falla con "`zone` can only be changed when exchanged with ...".
  lifecycle {
    ignore_changes = [zone]
  }

  depends_on = [
    azurerm_private_dns_zone_virtual_network_link.postgres,
    azurerm_subnet_network_security_group_association.postgres,
    azurerm_subnet_route_table_association.postgres,
  ]
}

resource "random_id" "sufijo" { byte_length = 3 }

resource "azurerm_postgresql_flexible_server_database" "hapi" {
  count = var.pg_en_contenedor ? 0 : 1

  name      = "hapi"
  server_id = azurerm_postgresql_flexible_server.pg[0].id
}

# Alertas enviadas por servicio-alertas: mismo servidor que HAPI, base de datos aparte
resource "azurerm_postgresql_flexible_server_database" "alertas" {
  count = var.pg_en_contenedor ? 0 : 1

  name      = "alertas"
  server_id = azurerm_postgresql_flexible_server.pg[0].id

  # Una operacion a la vez sobre el servidor
  depends_on = [azurerm_postgresql_flexible_server_database.hapi]
}

# Ya no hay regla de firewall "AllowAllAzureServices": con acceso privado el
# servidor no tiene endpoint publico y el control lo hace nsg-snet-postgres.