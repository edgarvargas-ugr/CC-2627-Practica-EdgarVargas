# Event Hubs: donde el dispositivo (reloj) publica las mediciones.
# Flujo: dispositivo -> Event Hub -> servicio-ingesta-mediciones (trigger) -> FHIR + cola "mediciones-ingestadas"
# Basic es el nivel mas barato (1 dia de retencion, solo el grupo de consumidores $Default).
resource "azurerm_eventhub_namespace" "evh" {
  name                = "evh-app-salud-${random_id.sufijo.hex}" # unico global
  resource_group_name = azurerm_resource_group.app-salud-cc.name
  location            = azurerm_resource_group.app-salud-cc.location
  sku                 = "Basic"
  capacity            = 1
  minimum_tls_version = "1.2"
}

resource "azurerm_eventhub" "mediciones" {
  name              = "mediciones-dispositivo"
  namespace_id      = azurerm_eventhub_namespace.evh.id
  partition_count   = 2
  message_retention = 1 # dias; el maximo en Basic
}

# El dispositivo (simulador) solo puede enviar
resource "azurerm_eventhub_authorization_rule" "dispositivo" {
  name                = "dispositivo-envia"
  namespace_name      = azurerm_eventhub_namespace.evh.name
  eventhub_name       = azurerm_eventhub.mediciones.name
  resource_group_name = azurerm_resource_group.app-salud-cc.name
  listen              = false
  send                = true
  manage              = false
}

# servicio-ingesta-mediciones solo puede escuchar
resource "azurerm_eventhub_authorization_rule" "ingesta" {
  name                = "ingesta-escucha"
  namespace_name      = azurerm_eventhub_namespace.evh.name
  eventhub_name       = azurerm_eventhub.mediciones.name
  resource_group_name = azurerm_resource_group.app-salud-cc.name
  listen              = true
  send                = false
  manage              = false
}

resource "azurerm_key_vault_secret" "eventhub_listen" {
  name         = "eventhub-listen-conn"
  value        = azurerm_eventhub_authorization_rule.ingesta.primary_connection_string
  key_vault_id = azurerm_key_vault.kv.id
  depends_on   = [azurerm_role_assignment.kv_admin]
}
