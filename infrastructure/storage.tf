# Reemplaza a Azurite: colas, blobs y tablas para AzureWebJobsStorage
resource "azurerm_storage_account" "st" {
  name                     = "stappsalud${random_id.sufijo.hex}" # 3-24 caracteres, solo minúsculas y números
  resource_group_name      = azurerm_resource_group.app-salud-cc.name
  location                 = azurerm_resource_group.app-salud-cc.location
  account_tier             = "Standard"
  account_replication_type = "LRS"
  min_tls_version          = "TLS1_2"
}


# Colas que usan ingesta, evaluacion y alertas
resource "azurerm_storage_queue" "mediciones_ingestadas" {
  name               = "mediciones-ingestadas"
  storage_account_id = azurerm_storage_account.st.id
}

resource "azurerm_storage_queue" "alertar" {
  name               = "alertar"
  storage_account_id = azurerm_storage_account.st.id
}
