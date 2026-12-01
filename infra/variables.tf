variable "location" {
  description = "Region de Azure donde se despliegan los recursos"
  type        = string
  default     = "eastus2"
}

variable "resource_group_name" {
  description = "Nombre del resource group del reto"
  type        = string
  default     = "rg-mbco-reto"
}

variable "aks_name" {
  description = "Nombre del cluster AKS (requisito del reto)"
  type        = string
  default     = "aks-mbco-reto"
}

variable "acr_name" {
  description = "Nombre del Azure Container Registry (debe ser unico globalmente, solo alfanumerico)"
  type        = string
}

variable "node_count" {
  description = "Cantidad de nodos del node pool por defecto (1 para pruebas, sin alta disponibilidad)"
  type        = number
  default     = 1
}

variable "node_vm_size" {
  description = "SKU de las VMs del node pool; verificar disponibilidad y cuota antes de aplicar"
  type        = string
  default     = "Standard_D4s_v7"
}

variable "kubernetes_version" {
  description = "Version de Kubernetes (null = version por defecto soportada por AKS)"
  type        = string
  default     = null
}
