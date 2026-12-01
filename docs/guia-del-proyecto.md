# Guía del proyecto — Qué se construyó, por qué y cómo configurarlo

> Documento interno de apoyo. Explica cada pieza del repositorio, cómo se
> relacionan entre sí y qué requisito del desafío cumple cada una. Al final
> está el **paso a paso de configuración en GitHub y Azure**.

---

## 1. La idea general en una frase

El desafío pide una **ruta de entrega segura de extremo a extremo**: código →
build con pruebas → escaneos de seguridad → imagen Docker en ACR → despliegue
aprobado en AKS → validación automática con `curl`.

```text
 (tú haces push/PR)
        │
        ▼
┌───────────────────┐     ┌────────────────────┐     ┌─────────────────────┐
│ 02 build-scan-push │ ──► │  ACR (imagen)      │ ──► │ 04 deploy-validate  │
│ Maven + gates      │     │  hello-mibanco:sha │     │ kubectl + curl      │
└───────────────────┘     └────────────────────┘     └─────────────────────┘
        ▲                                                      │
        │ (gates en PR: CodeQL, Gitleaks, Dep. Review)         ▼
        │                                             ┌─────────────────────┐
┌───────────────────┐                                 │ AKS aks-mbco-reto   │
│ 01 infra (una vez) │ ───── crea el terreno ───────► │ ns: mbco-reto-ns    │
│ Terraform + Helm   │                                │ Ingress NGINX + HPA │
└───────────────────┘                                 └─────────────────────┘
```

- `01` se corre **una vez** (y cuando cambie la infra): crea AKS + ACR y los prepara.
- `02` se corre **en cada cambio de la app**: compila, escanea y publica la imagen.
- `04` se **encadena automáticamente** después de `02` en `main`: despliega y valida.
- `03` (CodeQL) corre en paralelo en cada PR/push como gate de seguridad.

---

## 2. Mapa: requisito del desafío → qué lo cumple en este repo

| # | Requisito del PDF | Dónde está implementado |
|---|---|---|
| A1 | AKS con nombre `aks-mbco-reto` | `infra/main.tf` → `azurerm_kubernetes_cluster` |
| A2 | Autenticación con service principal (OIDC) | `infra/scripts/bootstrap.sh` crea la identidad federada; los workflows usan `azure/login@v2` + `ARM_USE_OIDC` |
| A3 | Validar acceso con `kubectl get nodes` | `infra.yml` → job `post-config`, paso "Validar acceso con kubectl" |
| A4 | Ingress NGINX instalado automatizado | `infra.yml` → `helm upgrade --install ingress-nginx` (idempotente) |
| A5 | Namespace `mbco-reto-ns` creado por pipeline | `infra.yml` y `deploy-validate.yml` → `kubectl create ns --dry-run \| apply` |
| B1 | Microservicio dummy "Hello Mibanco" | `app/` — Spring Boot, Java 21, responde `Hola Mibanco Challenge` |
| B2 | Compilar desde GitHub Actions | `build-scan-push.yml` → job `build-test` (`mvn -B verify`) |
| B3 | Dockerfile con buenas prácticas | `app/Dockerfile` — multi-stage, capas, no-root UID 1001 |
| B4 | Imagen publicada en ACR desde pipeline | `build-scan-push.yml` → job `docker-build-scan-push` (solo en `main`) |
| C1 | Deployment, Service, Ingress, HPA 1–3 | `deploy/*.yaml` |
| C2 | Validar pod desplegado (`kubectl get pods`) | `deploy-validate.yml` → job `validate` |
| C3 | Validar con `curl` el mensaje esperado | `deploy-validate.yml` → último paso, con reintentos |
| 3.x | Stages + al menos una aprobación | Environments `infra-approval` (apply de infra) y `production` (deploy) |
| 4.1 | 2–3 security gates con evidencia | CodeQL (SAST), Dependency Review (SCA), Gitleaks (secrets), Trivy (contenedor) |
| 5.x | Entregables: `infra/`, workflows, Dockerfile, `deploy/`, README | Estructura del repo |
| 6 | Estrategia de ramas | `branching-strategy.md` (TBD) + este flujo de PRs |

---

## 3. Explicación pieza por pieza

### 3.1 `app/` — El microservicio (Parte B)

- **Qué es**: una app Spring Boot mínima con un solo endpoint `GET /` que
  devuelve exactamente `Hola Mibanco Challenge` (el texto que el pipeline
  valida con `curl` al final — si cambias uno, cambia el otro).
- **Por qué Spring Boot**: el checklist exige "compila con Java 21 / Maven 3.9.x";
  Spring Boot además trae **Actuator**, que expone
  `/actuator/health/liveness` y `/actuator/health/readiness` — esos endpoints
  son los que usan las *probes* de Kubernetes (recomendación #8 del PDF).
- **El test** (`HelloControllerTest`) protege el contrato: si alguien cambia el
  mensaje, el build falla **antes** de llegar a producción.

### 3.2 `app/Dockerfile` — Contenedor (Parte B)

- **Multi-stage**: una etapa compila con Maven+JDK (pesada) y otra solo ejecuta
  con JRE Alpine (ligera). La imagen final no contiene Maven ni el código fuente.
- **Capas optimizadas**: el jar se extrae en capas (`dependencies` /
  `spring-boot-loader` / `application`). Como las dependencias casi nunca
  cambian, Docker reutiliza esa capa y los builds/pulls son mucho más rápidos.
- **Usuario no-root con UID numérico (1001)**: Kubernetes tiene
  `runAsNonRoot: true` en el Deployment; con un usuario *nombrado* (no numérico)
  kubelet no puede verificarlo y el pod no arranca. Por eso `USER 1001:1001`.

### 3.3 `infra/` — Infraestructura como código (Parte A)

- **`main.tf`** crea 3 cosas y 1 permiso:
  1. Resource group `rg-mbco-reto`
  2. ACR (registro de imágenes) — el nombre lo pones tú en la variable `ACR_NAME` porque debe ser único global
  3. AKS `aks-mbco-reto` con identidad administrada
  4. Rol **AcrPull**: permite que AKS descargue imágenes del ACR **sin contraseñas ni imagePullSecrets** (se relacionan por identidad, no por secretos)
- **`providers.tf`** declara el backend remoto (estado de Terraform en un
  Storage Account de Azure). El estado NO vive en el repo: así cualquier run
  del pipeline ve la misma "foto" de la infraestructura.
- Para reducir recursos en la prueba, el node pool usa un solo nodo de 4 vCPU
  (`Standard_D4s_v7`): se deben comprobar disponibilidad y cuota antes de
  aplicar. No ofrece alta disponibilidad ni garantiza espacio para tres pods
  de la aplicación. La documentación de Microsoft muestra un
  [ejemplo de un nodo para evaluación](https://learn.microsoft.com/en-us/azure/aks/learn/quick-kubernetes-deploy-cli),
  pero también indica [dos nodos mínimos para el pool de sistema](https://learn.microsoft.com/en-us/azure/aks/use-system-pools);
  Azure podría rechazar esta configuración. La VM y otros recursos generan
  costos aunque se use el nivel Free de AKS.
- **`bootstrap.sh`** es lo único manual (se corre UNA vez, ver sección 4.1).
  Resuelve el problema del huevo y la gallina: el pipeline necesita
  credenciales para crear infraestructura, pero alguien tiene que crear esas
  credenciales primero.

### 3.4 `deploy/` — Manifiestos Kubernetes (Parte C)

| Archivo | Qué hace | Detalle clave |
|---|---|---|
| `deployment.yaml` | Corre el contenedor | `image: __IMAGE__` es un **placeholder**: el pipeline lo reemplaza con `<acr>.azurecr.io/hello-mibanco:<sha del commit>` — así cada deploy apunta a una versión exacta y trazable |
| `service.yaml` | IP interna estable | Expone el puerto 80 → 8080 del pod |
| `ingress.yaml` | Entrada pública | `ingressClassName: nginx` lo conecta con el Ingress NGINX que instaló el workflow de infra |
| `hpa.yaml` | Autoescalado | **min=1, max=3** (requisito exacto), escala al 70% de CPU. Funciona porque el Deployment define `requests` de CPU |
| `namespace.yaml` | Aislamiento | `mbco-reto-ns` (requisito exacto) |

**Cadena de tráfico**: Internet → IP pública del Ingress NGINX → `ingress.yaml`
(regla `/`) → `service.yaml` → pods del `deployment.yaml`.

### 3.5 `.github/workflows/` — Los 4 pipelines

#### `01 - infra.yml` (3 stages)
1. **Validate/Plan**: `terraform fmt/validate/plan`. En PRs que tocan `infra/`
   solo llega hasta aquí (ver cambios sin aplicarlos).
2. **Apply** ⛔ *requiere aprobación* (environment `infra-approval`): aplica el
   plan **exacto** generado en el stage 1 (no re-planifica: lo que apruebas es
   lo que se ejecuta).
3. **Post-config**: `kubectl get nodes` (requisito A3), instala Ingress NGINX
   con Helm (A4) y crea el namespace (A5). Todo idempotente: correrlo dos
   veces no rompe nada.

#### `02 - build-scan-push.yml` (stages + gates en paralelo)
- `build-test`: compila y corre pruebas (Java 21/Maven).
- `secret-scan` (Gitleaks): busca credenciales filtradas en TODO el historial.
- `sca-dependency-review` (solo PRs): bloquea dependencias con vulnerabilidades HIGH+.
- `docker-build-scan-push`: construye la imagen → **Trivy la escanea y FALLA el
  job si hay vulnerabilidades CRITICAL/HIGH con fix disponible** (este es el
  "release gate" que recomienda el PDF) → solo si pasa, y solo en `main`,
  publica en ACR con dos tags: `<sha>` (trazable) y `latest`.

#### `03 - codeql.yml` (SAST)
Análisis estático del código Java con GitHub Advanced Security. Corre en cada
PR, cada push a `main` y semanalmente. Los hallazgos quedan como **evidencia**
en la pestaña *Security → Code scanning*.

#### `04 - deploy-validate.yml` (2 stages)
- Se dispara **solo** cuando `02` termina exitoso en `main` (o manual).
- **Deploy** ⛔ *requiere aprobación* (environment `production`): toma el SHA
  del commit que construyó `02`, reemplaza `__IMAGE__`, aplica los manifiestos
  y espera el rollout.
- **Validate**: `kubectl get pods` (requisito C2) + obtiene la IP pública del
  Ingress con reintentos + `curl` hasta recibir `Hola Mibanco Challenge` (C3).
  Si el mensaje no llega, el pipeline **falla** — la validación es real, no decorativa.

### 3.6 Seguridad transversal (Parte 4 del PDF)

| Gate | Tipo | Cuándo corre | Dónde ver la evidencia |
|---|---|---|---|
| CodeQL | SAST | PR + main + semanal | Security → Code scanning |
| Dependency Review | SCA | PRs | Check del PR |
| Dependabot | SCA | Continuo | Security → Dependabot |
| Secret scanning + Push protection | Secretos | En cada push (lado GitHub) | Security → Secret scanning |
| Gitleaks | Secretos | En pipeline (evidencia en logs) | Job `Gate - Secret Scanning` |
| Trivy | Contenedor | Antes de publicar a ACR | Job `Docker Build, Scan & Push` |

Y la autenticación con **OIDC**: GitHub Actions le pide a Azure un token
temporal demostrando "soy el repo X en la rama/environment Y". No hay
contraseñas guardadas → no hay nada que robar ni rotar.

---

## 4. ⚙️ Qué configurar (paso a paso)

### 4.1 En Azure — una sola vez

Abre [Azure Cloud Shell](https://shell.azure.com) (Bash), clona el repo y ejecuta:

```bash
git clone https://github.com/Maicoldd/mbco-devsecops-challenge.git
cd mbco-devsecops-challenge
bash infra/scripts/bootstrap.sh <TU_SUBSCRIPTION_ID> Maicoldd/mbco-devsecops-challenge '<SUBJECT_OIDC_DE_MAIN>'
```

Antes, ejecuta `00 - Consultar subject OIDC` desde `main` en GitHub Actions y
copia el subject del log, no el token. Autentica GitHub CLI con `gh auth login`
y una cuenta con acceso al repositorio. El script valida el subject y los IDs
del repositorio antes de crear recursos; admite los formatos estándar con o sin
IDs, no subjects personalizados. Verifica los subjects de PR y environments al
ejecutar los workflows.

El script registra `Microsoft.Storage` si hace falta y crea una cuenta de
almacenamiento nueva, la app registration con federated credentials (OIDC) y
asigna Contributor y User Access Administrator a nivel de suscripción. Al
final imprime los valores que debes copiar a GitHub. No es idempotente: si
falla, revisa los recursos existentes antes de volver a ejecutarlo.

> Tu subscription ID lo ves con: `az account show --query id -o tsv`

### 4.2 En GitHub — Secrets y Variables

Ruta: **repo → Settings → Secrets and variables → Actions**

Pestaña **Secrets** → `New repository secret` (los imprime el bootstrap):

| Nombre | Valor |
|---|---|
| `AZURE_CLIENT_ID` | App ID que imprimió el bootstrap |
| `AZURE_TENANT_ID` | Tenant que imprimió el bootstrap |
| `AZURE_SUBSCRIPTION_ID` | Tu suscripción |

Pestaña **Variables** → `New repository variable`:

| Nombre | Valor |
|---|---|
| `ACR_NAME` | Nombre único para tu ACR, ej. `acrmbcoreto2026` (solo minúsculas y números, 5–50 chars) |
| `TFSTATE_RESOURCE_GROUP` | Lo imprime el bootstrap (`rg-mbco-reto-tfstate`) |
| `TFSTATE_STORAGE_ACCOUNT` | Lo imprime el bootstrap (`stmbcoretotfstateNNNN`) |

### 4.3 En GitHub — Environments (las aprobaciones ⛔)

Ruta: **Settings → Environments → New environment**

Crea estos dos, y en cada uno marca **Required reviewers** y agrégate a ti mismo:

| Environment | Lo usa | Qué protege |
|---|---|---|
| `infra-approval` | `01 - Infra`, stage Apply | Nadie crea/modifica infraestructura sin aprobar el plan |
| `production` | `04 - Deploy`, stage Deploy | Nada llega al cluster sin aprobación humana |

Así funciona en la práctica: cuando el workflow llega a ese stage, se **pausa**
y te llega una notificación → entras al run → botón *Review deployments* →
*Approve*. Eso cumple el requisito "pipeline con al menos una aprobación".

### 4.4 En GitHub — Advanced Security (gratuito en repos públicos)

Ruta: **Settings → Advanced Security** (o *Code security and analysis*):

- ✅ **Dependency graph** (suele venir activo)
- ✅ **Dependabot alerts** + **Dependabot security updates**
- ✅ **Secret scanning** → y dentro, **Push protection**
- ✅ **Code scanning**: no necesitas el "default setup" — ya está configurado
  vía `codeql.yml` (si GitHub te ofrece default setup, elige *Advanced* /
  usar el workflow existente)

> ⚠️ El repo debe ser **público** para que esto sea gratis (el PDF mismo lo sugiere).

### 4.5 En GitHub — Protección de la rama `main` (recomendado)

Ruta: **Settings → Branches → Add branch ruleset** (o *protection rule*) para `main`:

- ✅ Require a pull request before merging
- ✅ Require status checks to pass: selecciona `Stage 1 - Build & Test (Maven)`,
  `Gate - Secret Scanning (Gitleaks)`, `SAST - CodeQL Java`
- ✅ Block force pushes

Esto convierte los escaneos en **gates reales**: un PR con vulnerabilidades no
se puede mergear.

### 4.6 Orden de ejecución la primera vez

```text
1. bootstrap.sh en Azure            (4.1)  ← manual, una vez
2. Configurar secrets/vars          (4.2)
3. Crear environments               (4.3)
4. Habilitar Advanced Security      (4.4)
5. Mergear el PR feat/devsecops-e2e → main
6. Actions → "01 - Infra (AKS)" → Run workflow → aprobar el Apply
   (crea AKS + ACR + Ingress + namespace; tarda ~10-15 min)
7. Actions → "02 - Build, Scan & Push" → Run workflow
   (o se dispara solo con el merge del paso 5 si tocó app/)
8. "04 - Deploy & Validate" se dispara solo → aprobar el Deploy
9. Ver en el log la IP pública y la validación del curl ✅
10. Tomar capturas → docs/evidencias/
```

---

## 5. Preguntas que te pueden hacer en la entrevista (y dónde está la respuesta)

- **¿Por qué OIDC y no un client secret?** → No hay credencial estática que
  exponer/rotar; Azure confía en tokens firmados por GitHub por repo+rama+environment (§3.6).
- **¿Por qué Terraform y no Bicep?** → Plan revisable antes del apply aprobado,
  estado remoto, ecosistema; trade-off documentado en el README §7.
- **¿Cómo garantizas que lo aprobado es lo que se aplica?** → El `apply` usa el
  artefacto `tfplan` generado en el stage de plan, no re-planifica (§3.5).
- **¿Cómo sabe el deploy qué imagen usar?** → `04` recibe el SHA del commit que
  construyó `02` y lo inyecta en el placeholder `__IMAGE__` (§3.4): trazabilidad
  commit → imagen → pod.
- **¿Qué pasa si Trivy encuentra un CRITICAL?** → El job falla y la imagen
  nunca llega a ACR ni a AKS: eso es el release gate (§3.5).
- **¿Idempotencia?** → `helm upgrade --install`, `kubectl create --dry-run | apply`,
  Terraform por naturaleza, y reintentos con espera en la validación (IP del
  ingress y curl).
