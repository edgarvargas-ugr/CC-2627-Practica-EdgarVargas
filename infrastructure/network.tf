# =====================================================================
# Capa de red: VNet, subred publica (Container Apps), subred privada
# (PostgreSQL), NSGs con minimo privilegio, tabla de rutas y DNS privado.
# =====================================================================

resource "azurerm_virtual_network" "vnet" {
  name                = "vnet-app-salud"
  location            = azurerm_resource_group.app-salud-cc.location
  resource_group_name = azurerm_resource_group.app-salud-cc.name
  address_space       = [var.vnet_address_space]
}

# --- Subred "publica": entorno de Container Apps ---
# Las apps con ingress externo se publican por la IP publica del entorno.
# Workload profiles exige minimo /27 y delegacion a Microsoft.App/environments.
resource "azurerm_subnet" "apps" {
  name                 = "snet-apps"
  resource_group_name  = azurerm_resource_group.app-salud-cc.name
  virtual_network_name = azurerm_virtual_network.vnet.name
  address_prefixes     = [var.subnet_apps_prefix]

  delegation {
    name = "aca"
    service_delegation {
      name    = "Microsoft.App/environments"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

# --- Subred privada: PostgreSQL Flexible Server (sin endpoint publico) ---
# Minimo /28 y delegacion exclusiva a Microsoft.DBforPostgreSQL/flexibleServers.
resource "azurerm_subnet" "postgres" {
  name                 = "snet-postgres"
  resource_group_name  = azurerm_resource_group.app-salud-cc.name
  virtual_network_name = azurerm_virtual_network.vnet.name
  address_prefixes     = [var.subnet_postgres_prefix]

  # PostgreSQL Flexible Server anade este service endpoint al vincularse a la subred delegada.
  # Se declara para que la auditoria del Reconciler no lo vea como deriva en cada ejecucion.
  service_endpoints = ["Microsoft.Storage"]

  delegation {
    name = "postgres"
    service_delegation {
      name    = "Microsoft.DBforPostgreSQL/flexibleServers"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

# ---------------------------------------------------------------------
# NSG de la subred de apps
# Entrada: solo trafico entre las apps (p. ej. redis :6379) y sondas del
# balanceador. El ingress HTTPS publico entra por la IP publica del entorno,
# no por la subred, por lo que no necesita regla aqui.
# Salida: solo lo que las apps necesitan; el resto se deniega.
# ---------------------------------------------------------------------
resource "azurerm_network_security_group" "apps" {
  name                = "nsg-snet-apps"
  location            = azurerm_resource_group.app-salud-cc.location
  resource_group_name = azurerm_resource_group.app-salud-cc.name

  # ---------- Entrada ----------
  security_rule {
    name                       = "Allow-Apps-Intra-Subnet"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = var.subnet_apps_prefix
    destination_address_prefix = var.subnet_apps_prefix
    description                = "Comunicacion entre las Container Apps (HTTP interno, redis TCP 6379)."
  }

  security_rule {
    name                       = "Allow-AzureLoadBalancer-Probes"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "30000-32767"
    source_address_prefix      = "AzureLoadBalancer"
    destination_address_prefix = var.subnet_apps_prefix
    description                = "Sondas de salud del balanceador del entorno."
  }

  security_rule {
    name                       = "Deny-All-Inbound"
    priority                   = 4096
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
    description                = "Todo lo demas se bloquea."
  }

  # ---------- Salida ----------
  security_rule {
    name                       = "Allow-Apps-Intra-Subnet-Out"
    priority                   = 100
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = var.subnet_apps_prefix
    destination_address_prefix = var.subnet_apps_prefix
    description                = "Comunicacion entre las Container Apps."
  }

  security_rule {
    name                       = "Allow-Postgres-Out"
    priority                   = 110
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "5432"
    source_address_prefix      = var.subnet_apps_prefix
    destination_address_prefix = var.subnet_postgres_prefix
    description                = "fhir-service hacia PostgreSQL privado."
  }

  security_rule {
    name                       = "Allow-HTTPS-Out"
    priority                   = 120
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "443"
    source_address_prefix      = var.subnet_apps_prefix
    destination_address_prefix = "Internet"
    description                = "GHCR / Docker Hub, MCR, Entra ID, Key Vault, Storage, APIM y FQDN de las apps."
  }

  security_rule {
    name                       = "Allow-EventHub-AMQP-Out"
    priority                   = 130
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_ranges    = ["5671", "5672"]
    source_address_prefix      = var.subnet_apps_prefix
    destination_address_prefix = "EventHub"
    description                = "Trigger de Event Hubs de servicio-ingesta-mediciones (AMQP)."
  }

  security_rule {
    name                       = "Allow-SMTP-Out"
    priority                   = 140
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = var.smtp_port
    source_address_prefix      = var.subnet_apps_prefix
    destination_address_prefix = "Internet"
    description                = "servicio-alertas hacia el servidor SMTP (STARTTLS)."
  }

  security_rule {
    name                       = "Deny-All-Outbound"
    priority                   = 4096
    direction                  = "Outbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
    description                = "Todo lo demas se bloquea (el DNS de Azure 168.63.129.16 no lo filtra el NSG)."
  }
}

# ---------------------------------------------------------------------
# NSG de la subred privada de PostgreSQL
# Solo acepta 5432 desde la subred de apps. Sin acceso desde Internet.
# ---------------------------------------------------------------------
resource "azurerm_network_security_group" "postgres" {
  name                = "nsg-snet-postgres"
  location            = azurerm_resource_group.app-salud-cc.location
  resource_group_name = azurerm_resource_group.app-salud-cc.name

  security_rule {
    name                       = "Allow-Postgres-From-Apps"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "5432"
    source_address_prefix      = var.subnet_apps_prefix
    destination_address_prefix = var.subnet_postgres_prefix
    description                = "Solo las Container Apps llegan a PostgreSQL."
  }

  security_rule {
    name                       = "Deny-All-Inbound"
    priority                   = 4096
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
    description                = "Todo lo demas se bloquea."
  }
}

resource "azurerm_subnet_network_security_group_association" "apps" {
  subnet_id                 = azurerm_subnet.apps.id
  network_security_group_id = azurerm_network_security_group.apps.id
}

resource "azurerm_subnet_network_security_group_association" "postgres" {
  subnet_id                 = azurerm_subnet.postgres.id
  network_security_group_id = azurerm_network_security_group.postgres.id
}

# ---------------------------------------------------------------------
# Tablas de rutas
# Apps: salida a Internet explicita (punto de extension para un firewall/NVA).
# Postgres: solo trafico dentro de la VNet; sin ruta propia hacia Internet.
# ---------------------------------------------------------------------
resource "azurerm_route_table" "apps" {
  name                = "rt-snet-apps"
  location            = azurerm_resource_group.app-salud-cc.location
  resource_group_name = azurerm_resource_group.app-salud-cc.name

  route {
    name           = "salida-internet"
    address_prefix = "0.0.0.0/0"
    next_hop_type  = "Internet"
  }

  route {
    name           = "hacia-postgres"
    address_prefix = var.subnet_postgres_prefix
    next_hop_type  = "VnetLocal"
  }
}

resource "azurerm_route_table" "postgres" {
  name                = "rt-snet-postgres"
  location            = azurerm_resource_group.app-salud-cc.location
  resource_group_name = azurerm_resource_group.app-salud-cc.name

  route {
    name           = "hacia-apps"
    address_prefix = var.subnet_apps_prefix
    next_hop_type  = "VnetLocal"
  }
}

resource "azurerm_subnet_route_table_association" "apps" {
  subnet_id      = azurerm_subnet.apps.id
  route_table_id = azurerm_route_table.apps.id
}

resource "azurerm_subnet_route_table_association" "postgres" {
  subnet_id      = azurerm_subnet.postgres.id
  route_table_id = azurerm_route_table.postgres.id
}

# ---------------------------------------------------------------------
# DNS privado para PostgreSQL: el FQDN del servidor resuelve a su IP
# privada desde la VNet.
# ---------------------------------------------------------------------
resource "azurerm_private_dns_zone" "postgres" {
  name                = "app-salud.private.postgres.database.azure.com"
  resource_group_name = azurerm_resource_group.app-salud-cc.name
}

resource "azurerm_private_dns_zone_virtual_network_link" "postgres" {
  name                  = "vnet-app-salud-link"
  private_dns_zone_name = azurerm_private_dns_zone.postgres.name
  resource_group_name   = azurerm_resource_group.app-salud-cc.name
  virtual_network_id    = azurerm_virtual_network.vnet.id
  registration_enabled  = false
}
