#!/usr/bin/env bash
# ============================================================================
# Bootstrap (ejecutar UNA sola vez, de forma local con Azure CLI):
#  1. Storage account para el estado remoto de Terraform
#  2. App registration + federated credentials (OIDC) para GitHub Actions
#
# Uso:
#   ./bootstrap.sh <subscription-id> <github-org/repo>
#   Ejemplo: ./bootstrap.sh 00000000-0000-0000-0000-000000000000 Maicoldd/mbco-devsecops-challenge
#
# Requisitos de quien lo ejecuta:
#   - Rol Owner (o Contributor + User Access Administrator) en la suscripcion
#   - Permiso para crear app registrations en Entra ID
# ============================================================================
set -euo pipefail

SUBSCRIPTION_ID="${1:?Falta subscription id}"
GITHUB_REPO="${2:?Falta org/repo de GitHub}"

LOCATION="eastus2"
TFSTATE_RG="rg-mbco-reto-tfstate"
TFSTATE_SA="stmbcoretotfstate$RANDOM"
TFSTATE_CONTAINER="tfstate"
APP_NAME="sp-mbco-reto-github"

az account set --subscription "$SUBSCRIPTION_ID"

# ---------- 1. Backend remoto de Terraform ----------
az group create --name "$TFSTATE_RG" --location "$LOCATION" -o none
az storage account create \
  --name "$TFSTATE_SA" \
  --resource-group "$TFSTATE_RG" \
  --location "$LOCATION" \
  --sku Standard_LRS \
  --allow-blob-public-access false -o none
# auth-mode key: el modo 'login' requiere rol de data-plane (Storage Blob Data
# Contributor) que ni Owner tiene por defecto
az storage container create \
  --name "$TFSTATE_CONTAINER" \
  --account-name "$TFSTATE_SA" \
  --auth-mode key -o none

# ---------- 2. Identidad OIDC para GitHub Actions ----------
APP_ID=$(az ad app create --display-name "$APP_NAME" --query appId -o tsv)
az ad sp create --id "$APP_ID" -o none || true

# Contributor: crear RG, ACR, AKS, storage (ajustar scope si se desea menor privilegio)
az role assignment create \
  --assignee "$APP_ID" \
  --role "Contributor" \
  --scope "/subscriptions/$SUBSCRIPTION_ID" -o none

# User Access Administrator: necesario porque Terraform crea la asignacion
# de rol AcrPull (kubelet -> ACR) y Contributor NO puede asignar roles
az role assignment create \
  --assignee "$APP_ID" \
  --role "User Access Administrator" \
  --scope "/subscriptions/$SUBSCRIPTION_ID" -o none

# Federated credentials: rama main, PRs y environments usados por los workflows
for SUBJECT in \
  "repo:${GITHUB_REPO}:ref:refs/heads/main" \
  "repo:${GITHUB_REPO}:pull_request" \
  "repo:${GITHUB_REPO}:environment:infra-approval" \
  "repo:${GITHUB_REPO}:environment:production"; do
  NAME=$(echo "$SUBJECT" | tr ':/' '--')
  az ad app federated-credential create --id "$APP_ID" --parameters "{
    \"name\": \"${NAME:0:120}\",
    \"issuer\": \"https://token.actions.githubusercontent.com\",
    \"subject\": \"$SUBJECT\",
    \"audiences\": [\"api://AzureADTokenExchange\"]
  }" -o none || true
done

TENANT_ID=$(az account show --query tenantId -o tsv)

cat <<EOF

============================================================================
Bootstrap completado. Configura en GitHub (Settings > Secrets and variables):

Secrets (Actions):
  AZURE_CLIENT_ID        = $APP_ID
  AZURE_TENANT_ID        = $TENANT_ID
  AZURE_SUBSCRIPTION_ID  = $SUBSCRIPTION_ID

Variables (Actions):
  TFSTATE_RESOURCE_GROUP  = $TFSTATE_RG
  TFSTATE_STORAGE_ACCOUNT = $TFSTATE_SA
  ACR_NAME                = <nombre unico para tu ACR, ej: acrmbcoreto123>
============================================================================
EOF
