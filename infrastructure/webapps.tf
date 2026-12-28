# Portal web (frontend/) y simulador del reloj (simulador-dispositivo/) en Azure App Service.
# Terraform crea las Web Apps vacias; el codigo lo publica el CD con los paquetes .zip que genera el CI.
#
# Las dos son publicas y no tienen login: cualquiera con la direccion puede usarlas.
# Solo deben contener datos de prueba, nunca de pacientes reales.

locals {
  # El portal usa el APIM si existe; si no, llama a cada servicio (ver frontend/src/config.js)
  front_destino = var.crear_apim ? {
    APIM_URL              = azurerm_api_management.apim[0].gateway_url
    APIM_SUBSCRIPTION_KEY = azurerm_api_management_subscription.simulador[0].primary_key
    } : {
    GESTION_URL    = "https://${azurerm_container_app.gestion.ingress[0].fqdn}"
    INGESTA_URL    = "https://${azurerm_container_app.ingesta.ingress[0].fqdn}"
    ALERTAS_URL    = "https://${azurerm_container_app.alertas.ingress[0].fqdn}"
    EVALUACION_URL = "https://${azurerm_container_app.evaluacion.ingress[0].fqdn}"
    FUNCTIONS_KEY  = var.functions_master_key
  }

  web_apps = {
    front = {
      node    = "22-lts"
      python  = null
      comando = "node server.js"
      ajustes = merge(local.front_destino, { HOST = "0.0.0.0" })
    }
    simulador = {
      node   = null
      python = "3.12"
      # Un solo proceso: el simulador guarda su estado en memoria
      comando = "python -m gunicorn --bind=0.0.0.0:8000 --workers=1 --threads=4 --timeout=120 app:app"
      ajustes = {
        PYTHONPATH                 = "/home/site/wwwroot/paquetes" # dependencias incluidas en el .zip
        EVENTHUB_CONNECTION_STRING = azurerm_eventhub_authorization_rule.dispositivo.primary_connection_string
      }
    }
  }
}

resource "azurerm_service_plan" "web" {
  name                = "plan-web-app-salud"
  resource_group_name = azurerm_resource_group.app-salud-cc.name
  location            = var.web_location
  os_type             = "Linux"
  sku_name            = "F1" # gratuito; fijo a proposito para no pasar a un plan de pago sin querer
}

resource "azurerm_linux_web_app" "web" {
  for_each = local.web_apps

  name                = "${each.key}-app-salud-${random_id.sufijo.hex}" # unico global
  resource_group_name = azurerm_resource_group.app-salud-cc.name
  location            = azurerm_service_plan.web.location
  service_plan_id     = azurerm_service_plan.web.id
  https_only          = true

  # Solo se publica con la identidad de Azure (OIDC del CD), nunca con usuario y contrasena
  ftp_publish_basic_authentication_enabled       = false
  webdeploy_publish_basic_authentication_enabled = false

  site_config {
    always_on           = false # no disponible en F1
    ftps_state          = "Disabled"
    minimum_tls_version = "1.2"
    app_command_line    = each.value.comando

    application_stack {
      node_version   = each.value.node
      python_version = each.value.python
    }
  }

  # El .zip ya trae las dependencias: compilar en Azure gastaria la CPU diaria del plan gratuito
  app_settings = merge(each.value.ajustes, { SCM_DO_BUILD_DURING_DEPLOYMENT = "false" })
}

output "web_urls" {
  value = { for nombre, app in azurerm_linux_web_app.web : nombre => "https://${app.default_hostname}" }
}
