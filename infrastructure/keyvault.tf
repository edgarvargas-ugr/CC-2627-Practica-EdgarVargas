data "azurerm_client_config" "actual" {}

# Identidad con la que los Container Apps leen los secretos del Key Vault
resource "azurerm_user_assigned_identity" "apps" {
  name                = "id-app-salud"
  resource_group_name = azurerm_resource_group.app-salud-cc.name
  location            = azurerm_resource_group.app-salud-cc.location
}

resource "azurerm_key_vault" "kv" {
  name                       = "kv-app-salud-${random_id.sufijo.hex}" # 3-24 caracteres, unico global
  resource_group_name        = azurerm_resource_group.app-salud-cc.name
  location                   = azurerm_resource_group.app-salud-cc.location
  tenant_id                  = data.azurerm_client_config.actual.tenant_id
  sku_name                   = "standard"
  rbac_authorization_enabled = true
  soft_delete_retention_days = 7
  purge_protection_enabled   = false # practica: permite borrar y recrear con el mismo nombre
}

# Quien ejecuta Terraform puede escribir secretos
resource "azurerm_role_assignment" "kv_admin" {
  scope                = azurerm_key_vault.kv.id
  role_definition_name = "Key Vault Secrets Officer"
  principal_id         = data.azurerm_client_config.actual.object_id

  # Terraform lo ejecutan dos identidades (tu usuario en local y la identidad del CD en GitHub).
  # Se conserva la de quien creo el vault; sin esto, cada apply de la otra identidad reemplazaria
  # el rol. Ambas tienen ademas "Key Vault Secrets Officer" asignado a nivel de suscripcion.
  lifecycle {
    ignore_changes = [principal_id]
  }
}

# Los Container Apps solo pueden leer
resource "azurerm_role_assignment" "kv_apps" {
  scope                = azurerm_key_vault.kv.id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.apps.principal_id
}

resource "azurerm_key_vault_secret" "db_password" {
  name         = "db-password"
  value        = var.db_password
  key_vault_id = azurerm_key_vault.kv.id
  depends_on   = [azurerm_role_assignment.kv_admin]
}

resource "azurerm_key_vault_secret" "functions_key" {
  name         = "functions-key"
  value        = var.functions_master_key
  key_vault_id = azurerm_key_vault.kv.id
  depends_on   = [azurerm_role_assignment.kv_admin]
}

resource "azurerm_key_vault_secret" "smtp_password" {
  name         = "smtp-password"
  value        = var.smtp_password == "" ? "sin-definir" : var.smtp_password
  key_vault_id = azurerm_key_vault.kv.id
  depends_on   = [azurerm_role_assignment.kv_admin]
}

resource "azurerm_key_vault_secret" "storage_conn" {
  name         = "storage-conn"
  value        = azurerm_storage_account.st.primary_connection_string
  key_vault_id = azurerm_key_vault.kv.id
  depends_on   = [azurerm_role_assignment.kv_admin]
}

resource "azurerm_key_vault_secret" "redis_conn" {
  name         = "redis-conn"
  value        = local.redis_connection
  key_vault_id = azurerm_key_vault.kv.id
  depends_on   = [azurerm_role_assignment.kv_admin]
}
