# Mibanco DevSecOps Challenge 🏦

Microservicio **Hello Mibanco** con ruta de entrega segura extremo a extremo:
IaC (Terraform) → CI/CD por stages con aprobaciones (GitHub Actions) → despliegue
en **AKS** con imagen publicada en **ACR** → validación funcional automatizada.

Para estudiar el código de infraestructura y su relación con el desafío:
[guía detallada de infraestructura](./infra/README.md) y
[requisitos y evidencias](./docs/requisitos-infraestructura.md).

## 1. Arquitectura

```mermaid
flowchart LR
    subgraph GitHub["GitHub (Enterprise Cloud)"]
        PR[Pull Request] --> GATES["Security Gates\nCodeQL - Gitleaks - Dependency Review"]
        GATES --> MAIN[main]
        MAIN --> BSP["02 Build, Scan & Push"]
        INFRA["01 Infra (AKS)"]
        BSP --> DEP["04 Deploy & Validate"]
    end

    subgraph Azure
        INFRA -- "Terraform (OIDC)" --> AKS["AKS: aks-mbco-reto"]
        BSP -- "docker push" --> ACR[(ACR)]
        DEP -- "kubectl apply" --> NS["namespace: mbco-reto-ns"]
        ACR -- "AcrPull" --> NS
        NS --> ING["Ingress NGINX (IP pública)"]
    end

    USER((curl)) -- "Hola Mibanco Challenge" --> ING
```

**Flujo end-to-end:**

1. `01 - Infra`: aprovisiona AKS (`aks-mbco-reto`) + ACR con Terraform, valida acceso con `kubectl get nodes`, instala Ingress NGINX y crea el namespace `mbco-reto-ns`.
2. `02 - Build, Scan & Push`: compila con Java 21 / Maven 3.9.x, ejecuta pruebas, escanea la imagen (Trivy) y la publica en ACR.
3. `04 - Deploy & Validate`: despliega Deployment + Service + Ingress + HPA (1–3) en `mbco-reto-ns` y valida con `kubectl get pods` + `curl` que el servicio responda **"Hola Mibanco Challenge"**.

## 2. Estructura del repositorio

```
├── .github/workflows/     # Pipelines CI/CD (stages + aprobaciones)
│   ├── infra.yml          # 01 - IaC: Validate/Plan → Apply (aprobación) → Post-config
│   ├── build-scan-push.yml# 02 - Build Maven → gates seguridad → Docker → ACR
│   ├── codeql.yml         # 03 - SAST con CodeQL (GitHub Advanced Security)
│   └── deploy-validate.yml# 04 - Deploy AKS (aprobación) → validación pods + curl
├── app/                   # Microservicio Spring Boot (Java 21) + Dockerfile multi-stage
├── infra/                 # Terraform: RG + ACR + AKS + rol AcrPull
│   └── scripts/bootstrap.sh # Bootstrap one-time: backend TF + identidad OIDC
├── deploy/                # Manifiestos K8s: Deployment, Service, Ingress, HPA (1–3)
├── docs/evidencias/       # Capturas / evidencias de ejecución
└── branching-strategy.md  # Estrategia de ramas (Trunk-Based Development)
```

## 3. Estrategia de ramas

**Trunk-Based Development**: `main` es la única rama de larga vida; los cambios
entran por ramas cortas (`feat/*`, `fix/*`, `docs/*`) vía Pull Request con gates
de seguridad obligatorios. Detalle en [branching-strategy.md](./branching-strategy.md).

## 4. Configuración requerida (one-time)

### 4.1 Identidad OIDC + backend de Terraform

Antes del primer bootstrap, ejecuta en GitHub Actions el workflow
`00 - Consultar subject OIDC` desde `main` y copia únicamente el valor
`Subject OIDC` del log, sin el prefijo `Subject OIDC: `. No copies ni compartas
el token. En Cloud Shell, instala GitHub CLI si hace falta y autentícate con
`gh auth login`; la cuenta debe tener acceso al repositorio.

Ejecutar una sola vez con Azure CLI y GitHub CLI (crea el storage del estado
remoto, el app registration con federated credentials y asigna permisos):

```bash
bash infra/scripts/bootstrap.sh <SUBSCRIPTION_ID> Maicoldd/mbco-devsecops-challenge '<SUBJECT_OIDC_DE_MAIN>'
```

El script consulta los IDs del repositorio en GitHub y comprueba que el subject
observado corresponda a `main`, en formato estándar antiguo o inmutable, antes
de crear recursos. No admite subjects personalizados; los subjects de PR y
environments se construyen según el formato estándar y deben verificarse al
ejecutar sus workflows. Si cambian las políticas OIDC, revisa las credenciales
federadas existentes.

El script registra `Microsoft.Storage` si es necesario y crea una cuenta de
almacenamiento y una identidad nuevas. No es idempotente: si falla, revisa los
recursos creados antes de repetirlo. La asignación de Contributor y User Access
Administrator se realiza sobre la suscripción.

> Se usa **OIDC (federated credentials)** en lugar de secretos estáticos de un
> service principal: no hay contraseñas que rotar ni exponer.

### 4.2 Secrets y variables en GitHub (`Settings → Secrets and variables → Actions`)

| Tipo | Nombre | Descripción |
|---|---|---|
| Secret | `AZURE_CLIENT_ID` | App ID de la identidad OIDC |
| Secret | `AZURE_TENANT_ID` | Tenant de Azure |
| Secret | `AZURE_SUBSCRIPTION_ID` | Suscripción destino |
| Variable | `ACR_NAME` | Nombre único global del ACR (ej. `acrmbcoreto123`) |
| Variable | `TFSTATE_RESOURCE_GROUP` | RG del backend de Terraform (lo crea el bootstrap) |
| Variable | `TFSTATE_STORAGE_ACCOUNT` | Storage account del backend (lo crea el bootstrap) |

> ⚠️ Nunca se almacenan secretos en el código. El repo tiene secret scanning +
> push protection habilitados y Gitleaks como gate en pipeline.

### 4.3 Environments con aprobaciones (`Settings → Environments`)

| Environment | Usado por | Protección |
|---|---|---|
| `infra-approval` | `01 - Infra` (stage Apply) | Required reviewers |
| `production` | `04 - Deploy & Validate` (stage Deploy) | Required reviewers |

### 4.4 GitHub Advanced Security (`Settings → Code security`)

Habilitar (gratuito en repos públicos): **CodeQL** (ya configurado vía
`codeql.yml`), **Secret scanning + Push protection** y **Dependabot alerts**.

## 5. Cómo ejecutar los workflows

| Orden | Workflow | Disparador | Qué hace |
|---|---|---|---|
| 1 | `01 - Infra (AKS)` | Manual (`Run workflow`) o PR a `infra/**` (solo plan) | Plan → **aprobación** → Apply → `kubectl get nodes` + Ingress NGINX + namespace |
| 2 | `02 - Build, Scan & Push` | Push a `main` (paths `app/**`), PR o manual | Maven build+tests → Gitleaks → Trivy (gate) → push a ACR (solo `main`) |
| 3 | `03 - CodeQL (SAST)` | Push/PR a `main` + semanal | Análisis estático Java |
| 4 | `04 - Deploy & Validate` | Automático tras `02` exitoso en `main`, o manual con tag | **Aprobación** → deploy → pods + curl `"Hola Mibanco Challenge"` |

Secuencia completa desde cero:

Para esta prueba se configura un solo nodo `Standard_D4s_v7` de 4 vCPU, sin
alta disponibilidad. La cuota regional y de la familia debe tener al menos
4 vCPU libres; verifica también que el SKU esté disponible para tu suscripción.
Microsoft incluye un [ejemplo de un nodo para evaluación](https://learn.microsoft.com/en-us/azure/aks/learn/quick-kubernetes-deploy-cli),
pero su [guía de nodos de sistema](https://learn.microsoft.com/en-us/azure/aks/use-system-pools)
indica un mínimo de dos. Por esta discrepancia, Azure podría rechazar la
configuración. El nivel Free no elimina los costos de VM, discos, red ni ACR.
Un nodo no garantiza capacidad para las tres réplicas máximas del HPA.

1. Ejecutar `01 - Infra (AKS)` manualmente → aprobar el stage *Apply*.
2. Hacer push/merge a `main` (o ejecutar `02` manual) → la imagen llega a ACR.
3. `04 - Deploy & Validate` se dispara solo → aprobar el stage *Deploy*.
4. El pipeline imprime la IP pública del Ingress y valida el mensaje con `curl`.

Validación manual equivalente:

```bash
curl http://<INGRESS_PUBLIC_IP>/
# → Hola Mibanco Challenge
```

## 6. Seguridad (DevSecOps gates)

| Control | Herramienta | Dónde corre | Evidencia |
|---|---|---|---|
| SAST | CodeQL (GitHub Advanced Security) | PR + `main` + semanal | Tab *Security → Code scanning* |
| SCA | Dependency Review + Dependabot | PRs | Check en el PR / tab *Security* |
| Secret scanning | GH Secret scanning + Push protection + Gitleaks | Repo + pipeline | Tab *Security* + job `Gate - Secret Scanning` |
| Escaneo de contenedor (release gate) | Trivy (falla con CRITICAL/HIGH) | Antes del push a ACR | Log del job `Docker Build, Scan & Push` |

## 7. Decisiones técnicas y trade-offs

- **Terraform sobre Bicep**: multi-cloud, ecosistema maduro, estado remoto en Azure Storage y `plan` revisable antes del `apply` aprobado.
- **OIDC sobre client secrets**: elimina credenciales estáticas (recomendación del reto).
- **Spring Boot 4.0.10**: actualiza las dependencias administradas para corregir
  vulnerabilidades detectadas por Trivy; se mantiene Java 21 y el test MVC.
- **Dockerfile multi-stage + capas Spring Boot**: builder Maven separado del runtime JRE Alpine; el jar se extrae en capas (`dependencies`/`loader`/`application`) para maximizar caché; usuario no root y capabilities dropeadas.
- **Paquetes Alpine**: `apk upgrade --no-cache` actualiza los paquetes del
  runtime al construir la imagen; las versiones resultantes dependen de los
  repositorios disponibles en ese momento.
- **sed sobre Helm para la app**: los manifiestos planos cumplen el requisito mínimo con menor complejidad; Helm se usa donde aporta (instalación de Ingress NGINX).
- **Idempotencia**: `helm upgrade --install`, `kubectl create --dry-run | apply`, `terraform` y reintentos con backoff en la validación (IP del ingress y curl).

## 8. Evidencias de ejecución

Capturas y referencias a logs en [docs/evidencias/](./docs/evidencias/). Los runs
quedan registrados en la pestaña [Actions](../../actions) del repositorio.

## 9. Checklist del reto

Las casillas pendientes distinguen el código implementado de su ejecución
verificada. Actualízalas cuando existan evidencias completas.

- [x] Definición de estrategia de ramas (TBD + PRs)
- [ ] AKS creado automáticamente con IaC (Terraform; bootstrap inicial manual)
- [ ] Acceso validado con `kubectl get nodes` desde pipeline
- [ ] Ingress NGINX instalado por pipeline
- [ ] Namespace `mbco-reto-ns` creado por pipeline
- [x] Microservicio compila (Java 21 / Maven 3.9.x) en CI
- [ ] Imagen construida y publicada en ACR
- [ ] Despliegue en AKS: Deployment, Service, Ingress y HPA 1–3
- [ ] Validación final automática con `curl` → `Hola Mibanco Challenge`
- [ ] Pipeline dividido en stages con aprobaciones verificadas
- [ ] Quality/Security gates con evidencia de ejecución
- [x] Documentación de uso y gestión de cambios (este README)
