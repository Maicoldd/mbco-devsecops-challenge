terraform {
  required_version = ">= 1.9.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }

  # La configuracion del backend (storage account) se inyecta desde el
  # pipeline con -backend-config. Ver .github/workflows/infra.yml
  backend "azurerm" {}
}

provider "azurerm" {
  features {}
}
