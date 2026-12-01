#!/usr/bin/env bash
# ============================================================================
# Bootstrap (ejecutar en Bash con Azure CLI):
#  1. Storage account para el estado remoto de Terraform
#  2. App registration + federated credentials (OIDC) para GitHub Actions
#
# Uso:
#   ./bootstrap.sh <subscription-id> <github-org/repo> <oidc-subject-main>
#
# Requisitos de quien lo ejecuta:
#   - Rol Owner (o Contributor + User Access Administrator) en la suscripcion
#   - Permiso para crear app registrations en Entra ID
#   - GitHub CLI autenticado con acceso al repositorio
#   - Subject OIDC real de un workflow en main, sin environment
# ============================================================================
set -euo pipefail
trap 'echo "Bootstrap incompleto. Pueden existir recursos creados; revisalos antes de reintentar." >&2' ERR

SUBSCRIPTION_ID="${1:?Falta subscription id}"
GITHUB_REPO="${2:?Falta org/repo de GitHub}"
MAIN_SUBJECT="${3:?Falta el subject OIDC observado para main}"

if [[ ! "$GITHUB_REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
  echo "El repositorio debe tener el formato propietario/repositorio." >&2
  exit 1
fi

# No se puede inferir el formato OIDC solo a partir de la fecha del repositorio:
# la organizacion o el repositorio pueden tener configuraciones distintas.
if ! REPO_INFO=$(gh api --hostname github.com "repos/$GITHUB_REPO" \
  --jq '[.owner.login, (.owner.id | tostring), .name, (.id | tostring)] | @tsv'); then
  echo "No se pudo consultar el repositorio. Revisa gh auth status y el acceso a GitHub." >&2
  exit 1
fi
IFS=$'\t' read -r OWNER OWNER_ID REPO REPO_ID <<< "$REPO_INFO"
if [[ ! "$OWNER" =~ ^[A-Za-z0-9_.-]+$ || ! "$REPO" =~ ^[A-Za-z0-9_.-]+$ ||
      ! "$OWNER_ID" =~ ^[0-9]+$ || ! "$REPO_ID" =~ ^[0-9]+$ ]]; then
  echo "GitHub no devolvio un propietario, repositorio e IDs validos." >&2
  exit 1
fi

LEGACY_PREFIX="repo:$OWNER/$REPO"
IMMUTABLE_PREFIX="repo:$OWNER@$OWNER_ID/$REPO@$REPO_ID"
case "$MAIN_SUBJECT" in
  "$LEGACY_PREFIX:ref:refs/heads/main") SUBJECT_PREFIX="$LEGACY_PREFIX" ;;
  "$IMMUTABLE_PREFIX:ref:refs/heads/main") SUBJECT_PREFIX="$IMMUTABLE_PREFIX" ;;
  *)
    echo "El subject OIDC no coincide con el repositorio o no es un formato estandar de main." >&2
    echo "Comprueba el subject real de un workflow en main sin environment; no proporciones el token." >&2
    exit 1
    ;;
esac

LOCATION="eastus2"
TFSTATE_RG="rg-mbco-reto-tfstate"
TFSTATE_SA="stmbcoretotfstate$RANDOM"
TFSTATE_CONTAINER="tfstate"
APP_NAME="sp-mbco-reto-github"

az account set --subscription "$SUBSCRIPTION_ID"

# ---------- 1. Backend remoto de Terraform ----------
if [ "$(az provider show --namespace Microsoft.Storage --query registrationState -o tsv)" != "Registered" ]; then
  echo "Registrando Microsoft.Storage en la suscripcion..."
  az provider register --namespace Microsoft.Storage --wait
fi

echo "Creando storage account: $TFSTATE_SA"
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
echo "App registration creada: $APP_ID"
SP_OBJECT_ID=$(az ad sp create --id "$APP_ID" --query id -o tsv)
: "${APP_ID:?Azure no devolvio el client ID}"
: "${SP_OBJECT_ID:?Azure no devolvio el object ID del service principal}"

# Contributor: crear RG, ACR, AKS, storage (ajustar scope si se desea menor privilegio)
az role assignment create \
  --assignee-object-id "$SP_OBJECT_ID" \
  --assignee-principal-type ServicePrincipal \
  --role "Contributor" \
  --scope "/subscriptions/$SUBSCRIPTION_ID" -o none

# User Access Administrator: necesario porque Terraform crea la asignacion
# de rol AcrPull (kubelet -> ACR) y Contributor NO puede asignar roles
az role assignment create \
  --assignee-object-id "$SP_OBJECT_ID" \
  --assignee-principal-type ServicePrincipal \
  --role "User Access Administrator" \
  --scope "/subscriptions/$SUBSCRIPTION_ID" -o none

# Federated credentials: rama main, PRs y environments usados por los workflows
create_federated_credential() {
  local NAME="$1"
  local SUBJECT="$2"
  az ad app federated-credential create --id "$APP_ID" --parameters "{
    \"name\": \"${NAME:0:120}\",
    \"issuer\": \"https://token.actions.githubusercontent.com\",
    \"subject\": \"$SUBJECT\",
    \"audiences\": [\"api://AzureADTokenExchange\"]
  }" -o none
}

create_federated_credential "github-main" "$SUBJECT_PREFIX:ref:refs/heads/main"
create_federated_credential "github-pr" "$SUBJECT_PREFIX:pull_request"
create_federated_credential "github-infra" "$SUBJECT_PREFIX:environment:infra-approval"
create_federated_credential "github-production" "$SUBJECT_PREFIX:environment:production"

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
