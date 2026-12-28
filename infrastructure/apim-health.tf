# Healthcheck agregado: GET {apim}/health
# El APIM llama en paralelo a /api/v1/health de cada microservicio (que devuelve lo que calcula su
# sidecar, ver services/health-sidecar) y arma una unica respuesta: 200 si todos estan sanos, 503 si no.
# Con var.crear_apim = false no existe: se consulta cada servicio por separado (output health_urls).

locals {
  health_destinos = {
    gestion    = azurerm_container_app.gestion.ingress[0].fqdn
    ingesta    = azurerm_container_app.ingesta.ingress[0].fqdn
    evaluacion = azurerm_container_app.evaluacion.ingress[0].fqdn
    alertas    = azurerm_container_app.alertas.ingress[0].fqdn
  }

  # timeout 60 s: los servicios escalan a cero y la consulta los despierta (arranque en frio).
  # ignore-error: si un servicio no contesta, su variable queda en null y los demas se informan igual.
  apim_health_policy = <<-XML
    <policies>
      <inbound>
        <base />
        <wait for="all">
    %{~for nombre, fqdn in local.health_destinos~}

          <send-request mode="new" response-variable-name="${nombre}" timeout="60" ignore-error="true">
            <set-url>https://${fqdn}/api/v1/health</set-url>
            <set-method>GET</set-method>
            <set-header name="x-functions-key" exists-action="override">
              <value>{{functions-key}}</value>
            </set-header>
          </send-request>
    %{~endfor~}

        </wait>
        <set-variable name="salud" value="@{
          var servicios = new JObject();
          var sano = true;
          foreach (var nombre in new[] { ${join(", ", [for n in keys(local.health_destinos) : "\"${n}\""])} })
          {
            var resp = context.Variables.GetValueOrDefault<IResponse>(nombre, null);
            if (resp == null)
            {
              sano = false;
              servicios[nombre] = new JObject(new JProperty("estado", "sin respuesta"));
              continue;
            }
            if (resp.StatusCode != 200) { sano = false; }
            var tipo = resp.Headers.GetValueOrDefault("Content-Type", "");
            servicios[nombre] = tipo.Contains("json")
              ? resp.Body.As<JObject>()
              : new JObject(new JProperty("estado", "error"), new JProperty("codigo", resp.StatusCode));
          }
          return new JObject(
            new JProperty("estado", sano ? "sano" : "degradado"),
            new JProperty("fecha", DateTime.UtcNow.ToString("o")),
            new JProperty("servicios", servicios)).ToString();
        }" />
        <set-variable name="codigo" value="@((string)JObject.Parse((string)context.Variables["salud"])["estado"] == "sano" ? 200 : 503)" />
        <return-response>
          <set-status code="@((int)context.Variables["codigo"])" />
          <set-header name="Content-Type" exists-action="override">
            <value>application/json; charset=utf-8</value>
          </set-header>
          <set-header name="Cache-Control" exists-action="override">
            <value>no-store</value>
          </set-header>
          <set-body>@((string)context.Variables["salud"])</set-body>
        </return-response>
      </inbound>
      <backend><base /></backend>
      <outbound><base /></outbound>
      <on-error><base /></on-error>
    </policies>
  XML
}

resource "azurerm_api_management_api" "health" {
  count = var.crear_apim ? 1 : 0

  name                  = "health"
  resource_group_name   = azurerm_resource_group.app-salud-cc.name
  api_management_name   = azurerm_api_management.apim[0].name
  revision              = "1"
  display_name          = "Healthcheck agregado"
  path                  = "health"
  protocols             = ["https"]
  subscription_required = true
}

resource "azurerm_api_management_api_operation" "health" {
  count = var.crear_apim ? 1 : 0

  operation_id        = "health-consultar"
  api_name            = azurerm_api_management_api.health[0].name
  api_management_name = azurerm_api_management.apim[0].name
  resource_group_name = azurerm_resource_group.app-salud-cc.name
  display_name        = "health-consultar"
  method              = "GET"
  url_template        = "/"

  response {
    status_code = 200
    description = "Todos los microservicios estan sanos"
  }
  response {
    status_code = 503
    description = "Algun microservicio o dependencia no responde"
  }
}

resource "azurerm_api_management_api_policy" "health" {
  count = var.crear_apim ? 1 : 0

  api_name            = azurerm_api_management_api.health[0].name
  resource_group_name = azurerm_resource_group.app-salud-cc.name
  api_management_name = azurerm_api_management.apim[0].name
  xml_content         = local.apim_health_policy

  depends_on = [azurerm_api_management_named_value.functions_key]
}

resource "azurerm_api_management_product_api" "health" {
  count = var.crear_apim ? 1 : 0

  api_name            = azurerm_api_management_api.health[0].name
  product_id          = azurerm_api_management_product.salud[0].product_id
  api_management_name = azurerm_api_management.apim[0].name
  resource_group_name = azurerm_resource_group.app-salud-cc.name
}
