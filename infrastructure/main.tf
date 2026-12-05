# Create a resource group using the generated random name
resource "azurerm_resource_group" "app-salud-cc" {
  location = var.resource_group_location
  name     = "app-salud-cc"
}