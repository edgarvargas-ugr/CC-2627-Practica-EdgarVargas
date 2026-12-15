output "resource_group_name" {
  value = azurerm_resource_group.app-salud-cc.name
}

output "storage_account_name" {
  value = azurerm_storage_account.st.name
}

output "storage_connection_string" {
  value     = azurerm_storage_account.st.primary_connection_string
  sensitive = true
}


output "apim_gateway_url" {
  value = one(azurerm_api_management.apim[*].gateway_url) # null si crear_apim = false
}

output "apim_subscription_key" {
  value     = one(azurerm_api_management_subscription.simulador[*].primary_key)
  sensitive = true
}


output "eventhub_namespace" {
  value = azurerm_eventhub_namespace.evh.name
}

output "eventhub_name" {
  value = azurerm_eventhub.mediciones.name
}

output "eventhub_send_connection_string" {
  value     = azurerm_eventhub_authorization_rule.dispositivo.primary_connection_string
  sensitive = true
}


output "vnet_name" {
  value = azurerm_virtual_network.vnet.name
}

output "subnet_apps_id" {
  value = azurerm_subnet.apps.id
}

output "subnet_postgres_id" {
  value = azurerm_subnet.postgres.id
}

output "postgres_fqdn" {
  value = azurerm_postgresql_flexible_server.pg.fqdn
}
