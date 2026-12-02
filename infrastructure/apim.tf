# APIM: Consumption no esta disponible en las regiones permitidas, se usa Developer (ver variable apim_sku)
resource "azurerm_api_management" "apim" {
  name                = "apim-app-salud-${random_id.sufijo.hex}"
  resource_group_name = azurerm_resource_group.app-salud-cc.name
  location            = var.apim_location
  publisher_name      = var.apim_publisher_name
  publisher_email     = var.apim_publisher_email
  sku_name            = var.apim_sku
}

# La function key vive en APIM; el cliente solo usa la subscription key del APIM
resource "azurerm_api_management_named_value" "functions_key" {
  name                = "functions-key"
  resource_group_name = azurerm_resource_group.app-salud-cc.name
  api_management_name = azurerm_api_management.apim.name
  display_name        = "functions-key"
  value               = var.functions_master_key
  secret              = true
}

locals {
  apim_policy = <<-XML
    <policies>
      <inbound>
        <base />
        <set-header name="x-functions-key" exists-action="override">
          <value>{{functions-key}}</value>
        </set-header>
      </inbound>
      <backend><base /></backend>
      <outbound><base /></outbound>
      <on-error><base /></on-error>
    </policies>
  XML

  apis = {
    gestion = {
      display = "Gestion de pacientes"
      path    = "gestion"
      url     = "https://${azurerm_container_app.gestion.ingress[0].fqdn}/api/v1"
    }
    ingesta = {
      display = "Ingesta de mediciones"
      path    = "ingesta"
      url     = "https://${azurerm_container_app.ingesta.ingress[0].fqdn}/api/v1"
    }
  }

  operaciones = {
    gestion-crear       = { api = "gestion", method = "POST", url = "/{resource}", params = ["resource"] }
    gestion-actualizar  = { api = "gestion", method = "PUT", url = "/{resource}/{id}", params = ["resource", "id"] }
    gestion-obtener     = { api = "gestion", method = "GET", url = "/{resource}/{id}", params = ["resource", "id"] }
    gestion-grupo       = { api = "gestion", method = "POST", url = "/Patient/{id}/related", params = ["id"] }
    gestion-dispositivo = { api = "gestion", method = "POST", url = "/Patient/{id}/device", params = ["id"] }
    gestion-umbrales    = { api = "gestion", method = "POST", url = "/Patient/{id}/thresholds", params = ["id"] }
    ingesta-manual      = { api = "ingesta", method = "POST", url = "/mediciones/manual", params = [] }
    ingesta-dispositivo = { api = "ingesta", method = "POST", url = "/mediciones/dispositivo", params = [] }
    ingesta-consultar   = { api = "ingesta", method = "GET", url = "/Patient/{id}/mediciones", params = ["id"] }
  }
}

resource "azurerm_api_management_api" "api" {
  for_each = local.apis

  name                  = each.key
  resource_group_name   = azurerm_resource_group.app-salud-cc.name
  api_management_name   = azurerm_api_management.apim.name
  revision              = "1"
  display_name          = each.value.display
  path                  = each.value.path
  protocols             = ["https"]
  service_url           = each.value.url
  subscription_required = true
}

resource "azurerm_api_management_api_policy" "api" {
  for_each = local.apis

  api_name            = azurerm_api_management_api.api[each.key].name
  resource_group_name = azurerm_resource_group.app-salud-cc.name
  api_management_name = azurerm_api_management.apim.name
  xml_content         = local.apim_policy

  depends_on = [azurerm_api_management_named_value.functions_key]
}

resource "azurerm_api_management_api_operation" "op" {
  for_each = local.operaciones

  operation_id        = each.key
  api_name            = azurerm_api_management_api.api[each.value.api].name
  api_management_name = azurerm_api_management.apim.name
  resource_group_name = azurerm_resource_group.app-salud-cc.name
  display_name        = each.key
  method              = each.value.method
  url_template        = each.value.url

  dynamic "template_parameter" {
    for_each = each.value.params
    content {
      name     = template_parameter.value
      required = true
      type     = "string"
    }
  }

  response {
    status_code = 200
  }
}

resource "azurerm_api_management_product" "salud" {
  product_id            = "salud"
  api_management_name   = azurerm_api_management.apim.name
  resource_group_name   = azurerm_resource_group.app-salud-cc.name
  display_name          = "App Salud"
  subscription_required = true
  approval_required     = false
  published             = true
}

resource "azurerm_api_management_product_api" "salud" {
  for_each = local.apis

  api_name            = azurerm_api_management_api.api[each.key].name
  product_id          = azurerm_api_management_product.salud.product_id
  api_management_name = azurerm_api_management.apim.name
  resource_group_name = azurerm_resource_group.app-salud-cc.name
}

resource "azurerm_api_management_subscription" "simulador" {
  display_name        = "simulador-dispositivo"
  state               = "active" # por defecto azurerm la crea en "submitted" y APIM rechaza su llave (401)
  api_management_name = azurerm_api_management.apim.name
  resource_group_name = azurerm_resource_group.app-salud-cc.name
  product_id          = azurerm_api_management_product.salud.id
}
