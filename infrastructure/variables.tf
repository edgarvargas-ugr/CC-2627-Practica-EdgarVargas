variable "resource_group_location" {
  type        = string
  default     = "polandcentral"
  description = "Region del grupo de recursos (y de todos los recursos que heredan su region)."

  # RGPD: los datos (pacientes, mediciones FHIR) solo pueden residir en la Union Europea.
  # Suiza, Reino Unido y Noruega NO son UE, aunque tengan regiones europeas.
  validation {
    condition = contains([
      "westeurope", "northeurope", "francecentral", "francesouth", "germanywestcentral", "germanynorth",
      "swedencentral", "swedensouth", "polandcentral", "italynorth", "spaincentral", "austriaeast",
      "belgiumcentral", "denmarkeast",
    ], var.resource_group_location)
    error_message = "RGPD: la region debe estar en la Union Europea (ej. polandcentral, westeurope, germanywestcentral)."
  }
}

variable "resource_group_name_prefix" {
  type        = string
  default     = "rg"
  description = "Prefix of the resource group name that's combined with a random ID so name is unique in your Azure subscription."
}

# --- Sin default: los valores van en terraform.tfvars (no se sube al repositorio) ---

variable "db_password" {
  type        = string
  sensitive   = true
  description = "Contrasena del administrador de PostgreSQL."
}

variable "functions_master_key" {
  type        = string
  sensitive   = true
  description = "Clave maestra de las Azure Functions (x-functions-key)."
}

variable "smtp_user" {
  type        = string
  description = "Usuario SMTP de servicio-alertas."
}

variable "smtp_password" {
  type        = string
  sensitive   = true
  description = "Contrasena SMTP de servicio-alertas."
}

variable "apim_publisher_name" {
  type        = string
  description = "Nombre del publicador del APIM."
}

variable "apim_publisher_email" {
  type        = string
  description = "Email del publicador del APIM."
}

# --- Con default: no son secretos ---

variable "smtp_host" {
  type    = string
  default = "smtp.gmail.com"
}

variable "smtp_port" {
  type    = string
  default = "587"
}

variable "image_tag" {
  type        = string
  default     = "latest"
  description = "Etiqueta de las imagenes en GHCR."
}

variable "health_sidecar_tag" {
  type        = string
  default     = "latest"
  description = "Etiqueta en GHCR del sidecar de healthcheck. Para fijar una version inmutable: sha-<commit>."
}


variable "crear_apim" {
  type        = bool
  default     = true
  description = "Crea el API Management (Developer_1, ~50 USD/mes y ~40 min en crearse). false = sin APIM."
}

variable "apim_location" {
  type        = string
  default     = "polandcentral"
  description = "Region del APIM. La suscripcion solo permite: switzerlandnorth, austriaeast, belgiumcentral, polandcentral, denmarkeast."

  # RGPD: el APIM procesa las peticiones con datos de pacientes, tambien debe estar en la UE
  validation {
    condition = contains([
      "westeurope", "northeurope", "francecentral", "francesouth", "germanywestcentral", "germanynorth",
      "swedencentral", "swedensouth", "polandcentral", "italynorth", "spaincentral", "austriaeast",
      "belgiumcentral", "denmarkeast",
    ], var.apim_location)
    error_message = "RGPD: la region del APIM debe estar en la Union Europea (switzerlandnorth NO es UE)."
  }
}

variable "apim_sku" {
  type        = string
  default     = "Developer_1"
  description = "SKU del APIM. Consumption_0 no se puede crear en las regiones permitidas (sin capacidad). Developer_1 (~50 USD/mes) existe en polandcentral."
}

variable "pg_zone" {
  type        = string
  default     = null
  description = "Zona de disponibilidad de PostgreSQL (1, 2 o 3). null o vacio deja que Azure elija; cambiala si da CapacityNotAvailable o RegionalAllocationFailed."

  validation {
    condition     = var.pg_zone == null || contains(["", "1", "2", "3"], coalesce(var.pg_zone, "1"))
    error_message = "La zona de PostgreSQL debe ser 1, 2, 3 o quedar vacia."
  }
}

variable "pg_en_contenedor" {
  type        = bool
  default     = false
  description = "true: PostgreSQL en un contenedor sin disco persistente (solo demos), si Azure no tiene capacidad para el servidor gestionado."
}

variable "pg_sku" {
  type        = string
  default     = "B_Standard_B1ms"
  description = "Tamano de PostgreSQL. Si la region no tiene capacidad para B_Standard_B1ms, B_Standard_B2s es el siguiente (cuesta unas 4 veces mas)."

  # Solo la gama basica: evita crear por error un servidor de cientos de USD al mes
  validation {
    condition     = contains(["B_Standard_B1ms", "B_Standard_B2s"], var.pg_sku)
    error_message = "pg_sku debe ser B_Standard_B1ms o B_Standard_B2s."
  }
}

# --- Portal web y simulador (App Service, plan F1 gratuito) ---

variable "web_location" {
  type        = string
  default     = "belgiumcentral"
  description = "Region del portal y del simulador. De las que permite la suscripcion, solo austriaeast, belgiumcentral y denmarkeast tienen cuota del plan F1."

  # RGPD: el portal muestra datos de pacientes, tambien debe estar en la UE
  validation {
    condition = contains([
      "westeurope", "northeurope", "francecentral", "francesouth", "germanywestcentral", "germanynorth",
      "swedencentral", "swedensouth", "polandcentral", "italynorth", "spaincentral", "austriaeast",
      "belgiumcentral", "denmarkeast",
    ], var.web_location)
    error_message = "RGPD: la region del portal y del simulador debe estar en la Union Europea."
  }
}

# --- Red ---

variable "vnet_address_space" {
  type        = string
  default     = "10.10.0.0/16"
  description = "Espacio de direcciones de la VNet vnet-app-salud."
}

variable "subnet_apps_prefix" {
  type        = string
  default     = "10.10.0.0/23"
  description = "Subred publica del entorno de Container Apps (minimo /27; no se puede cambiar tras crear el entorno)."
}

variable "subnet_postgres_prefix" {
  type        = string
  default     = "10.10.2.0/28"
  description = "Subred privada delegada a PostgreSQL Flexible Server (minimo /28)."
}
