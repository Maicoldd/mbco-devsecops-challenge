# Infraestructura explicada: de GitHub Actions a AKS

Esta guía es la primera parte de la documentación detallada del proyecto. Explica
la infraestructura, cómo se relacionan sus archivos, qué hace cada instrucción
y por qué está ahí. La relación con el enunciado y las evidencias pendientes está
en [Infraestructura y requisitos del reto](../docs/requisitos-infraestructura.md).
La aplicación, el build y CodeQL se explicarán en una etapa posterior.

> **Estado:** tener código no demuestra que el despliegue haya funcionado. El
> último apply conocido creó el grupo y ACR, pero falló al crear AKS por el SKU.
> No se ha comprobado aquí un apply exitoso con el nuevo tamaño. Las líneas
> indicadas corresponden a la versión actual y pueden cambiar al editar los archivos.

## 1. Conceptos para leer el código

| Concepto | Qué significa aquí |
|---|---|
| **IaC** | Infraestructura como código: Terraform describe el estado deseado y Azure crea o modifica los recursos. |
| **Resource group** | Contenedor lógico de recursos de Azure. El del estado y el del clúster son diferentes. |
| **AKS** | Servicio de Kubernetes administrado. El clúster ejecuta los componentes y las aplicaciones en nodos. |
| **Nodo y pod** | Un nodo es una VM; un pod ejecuta uno o más contenedores. El HPA 1–3 del reto cuenta pods, no nodos. |
| **Node pool** | Conjunto de nodos de AKS con una configuración. El pool inicial aloja componentes de sistema. |
| **ACR** | Registro privado donde el pipeline publica imágenes para que AKS las descargue. |
| **Terraform state** | Registro que relaciona recursos declarados con recursos reales. Se guarda remotamente en Azure Storage. No debe borrarse ni compartirse públicamente. |
| **Backend** | Almacenamiento del state; no es la aplicación ni el provider de Azure. |
| **Provider** | Complemento de Terraform que habla con la API de Azure Resource Manager. |
| **Plan / apply** | El plan calcula cambios; apply ejecuta el plan. Ninguno equivale a una validación funcional de la aplicación. |
| **App registration / service principal** | La aplicación registrada define una identidad en Entra ID; su service principal es la identidad que recibe permisos en la suscripción. |
| **OIDC** | Mecanismo por el que GitHub emite un token temporal y Entra comprueba la confianza configurada antes de emitir acceso a Azure. |
| **Issuer / subject / audience** | Emisor, contexto autorizado y destinatario esperado del token. Deben coincidir con la credencial federada en Entra. |
| **Environment** | Contexto de GitHub Actions; puede tener reglas de protección. El YAML lo referencia, pero las aprobaciones se configuran en GitHub. |
| **Ingress NGINX** | Controlador que recibe tráfico y aplica reglas Ingress; no es el manifiesto Ingress individual de la aplicación. |

## 2. Mapa de archivos y orden de ejecución

| Archivo | Responsabilidad |
|---|---|
| [providers.tf](./providers.tf) | Versiones de Terraform/provider y backend remoto. |
| [variables.tf](./variables.tf) | Parámetros de la infraestructura. |
| [main.tf](./main.tf) | Grupo, ACR, AKS y rol de acceso al registro. |
| [outputs.tf](./outputs.tf) | Valores que Terraform expone después de operar. |
| [scripts/bootstrap.sh](./scripts/bootstrap.sh) | Preparación inicial del backend y de la identidad federada. |
| [scripts/tests/bootstrap-test.sh](./scripts/tests/bootstrap-test.sh) | Pruebas simuladas del bootstrap, sin crear recursos reales. |
| [oidc-subject.yml](../.github/workflows/oidc-subject.yml) | Diagnóstico manual para conocer el subject de `main`. |
| [infra.yml](../.github/workflows/infra.yml) | Plan, apply sujeto a environment y configuración posterior. |

Terraform lee los archivos `.tf` de `infra/` como una sola configuración. No
ejecuta primero `providers.tf` y luego `main.tf` por el nombre: determina
dependencias a partir de las referencias entre recursos.

```text
Preparación inicial, antes de usar Terraform:
  sesión Azure del operador --> bootstrap --> Storage para state
                                         --> identidad + roles + confianza OIDC
                                                     |
Configuración GitHub: secrets, variables y environment
                                                     |
PR --> infra.yml: fmt --> init --> validate --> plan --> artifact tfplan
                                                     |
Ejecución manual --> plan nuevo --> environment infra-approval --> apply
                                                               |
                                                               v
                                       AKS + ACR + permiso AcrPull
                                                               |
                                       azure/login --> kubectl --> Helm
                                                        --> namespace
```

El bootstrap usa **la sesión Azure CLI del operador**, no el OIDC que está
creando. Después, el workflow usa la identidad federada. El workflow de
diagnóstico no crea identidad ni modifica Azure. No hay `apply` por un merge:
el job `apply` solo está habilitado para una ejecución manual.

## 3. Sintaxis básica antes de entrar al detalle

- En Terraform, `resource "TIPO" "nombre_local" { ... }` declara un recurso;
  `var.nombre` lee una variable y `recurso.nombre.atributo` referencia otro
  recurso. Las llaves agrupan propiedades y los comentarios empiezan con `#`.
- En YAML, la **indentación** define jerarquía. `-` inicia un elemento de lista;
  `|` permite escribir un comando o script en varias líneas.
- En Bash, `$NOMBRE` expande una variable; `"..."` preserva espacios; `$(...)`
  captura la salida; `\` al final continúa la línea; `#` inicia un comentario.
  `>/dev/null` descarta la salida normal y `>&2` envía un mensaje a errores.
- En GitHub Actions, `${{ secrets.NOMBRE }}` y `${{ vars.NOMBRE }}` se resuelven
  desde GitHub. `$NOMBRE` lo expande el shell dentro del runner.

## 4. [providers.tf](./providers.tf): cómo Terraform se prepara

| Líneas | Qué hacen y por qué |
|---|---|
| 1–2 | Abren el bloque `terraform` y exigen Terraform 1.9.0 o posterior. El workflow instala 1.9.8: cumple ese mínimo. No se fija aquí un máximo de Terraform. |
| 4–9 | Declaran el provider local `azurerm`, obtenido como `hashicorp/azurerm`. `~> 4.0` acepta la serie 4.x, pero no 5.0. El provider implementa los recursos `azurerm_*`. |
| 11–13 | Los comentarios señalan que el backend recibe parámetros del pipeline. `backend "azurerm" {}` selecciona Azure Storage; está vacío porque `terraform init` recibe grupo, cuenta, contenedor y nombre de archivo mediante `-backend-config`. El backend debe existir antes del `init`. |
| 14 | Cierra el bloque `terraform`. |
| 16–18 | Configuran el provider Azure. `features {}` es un bloque requerido por el provider aunque aquí no establezca opciones. La autenticación se suministra por variables de entorno del workflow. |

**Por qué separar backend y recursos:** si cada runner guardara el state solo
en su disco temporal, la siguiente ejecución perdería la relación con lo ya
creado. El backend remoto permite compartir estado y usar bloqueo durante las
operaciones compatibles. El state puede contener información sensible.

## 5. [variables.tf](./variables.tf): entradas de Terraform

Cada `variable` declara una entrada, `description` documenta su intención,
`type` restringe su tipo y `default` define el valor cuando no se proporciona
otro. La llave final cierra cada bloque.

| Líneas | Valor y función |
|---|---|
| 1–5 | `location`: texto, por defecto `eastus2`. Es la región de los recursos del reto, no necesariamente la región de todos los servicios de la cuenta. |
| 7–11 | `resource_group_name`: texto con valor `rg-mbco-reto`, grupo que contendrá AKS y ACR. Es distinto del grupo de Storage del backend. |
| 13–17 | `aks_name`: texto con valor `aks-mbco-reto`, nombre solicitado en el reto. |
| 19–22 | `acr_name`: texto **sin default**. Terraform requiere que se proporcione; el workflow lo pasa mediante `TF_VAR_acr_name` desde la variable GitHub `ACR_NAME`. El nombre debe ser globalmente único y válido para ACR. |
| 24–28 | `node_count`: número con valor 1. Es una decisión para pruebas con recursos limitados, no un requisito del HPA ni una configuración de alta disponibilidad. |
| 30–34 | `node_vm_size`: texto con valor `Standard_D4s_v7`, una VM de 4 vCPU y 16 GiB. La disponibilidad observada no garantiza capacidad en el momento del despliegue ni éxito de AKS. |
| 36–40 | `kubernetes_version`: texto o `null`; `null` omite una versión explícita y deja que AKS/provider elijan una versión predeterminada admitida. Eso facilita crear el clúster, pero reduce la reproducibilidad. |

**Cuota y costo:** un nodo de 4 vCPU usa la cuota regional y la de su familia;
si solo hay 4 vCPU disponibles no hay margen para nodos extra o ciertas
actualizaciones. La VM, discos, red y ACR generan costos. Microsoft muestra
[un nodo para evaluación](https://learn.microsoft.com/en-us/azure/aks/learn/quick-kubernetes-deploy-cli),
pero su [guía de pools de sistema](https://learn.microsoft.com/en-us/azure/aks/use-system-pools)
indica dos como mínimo: hay que comprobar si Azure acepta esta configuración.
Incluso con HPA `max=3`, no se garantiza que tres pods quepan en un nodo.

## 6. [main.tf](./main.tf): recursos declarados

### Grupo de recursos

| Líneas | Explicación |
|---|---|
| 1 | Declara `azurerm_resource_group.reto`; `reto` es el nombre interno de Terraform, no necesariamente el nombre visible en Azure. |
| 2–3 | Usa las variables para nombre y región. |
| 5–8 | Define un mapa de etiquetas: identifica el proyecto y que se gestiona con Terraform. Las etiquetas facilitan organización; no crean permisos. |
| 9 | Cierra el recurso. |

### Registro de imágenes

| Líneas | Explicación |
|---|---|
| 11–12 | Declara el ACR y toma su nombre de `var.acr_name`. |
| 13–14 | Referencia nombre y región del grupo creado arriba. La referencia establece una dependencia: el grupo debe existir antes del ACR. |
| 15 | Selecciona la categoría `Basic`; es una decisión de tamaño/costo, no la hace gratuita. |
| 16 | Desactiva la cuenta administradora del registro; se prefieren identidades y roles a usuario/contraseña de administrador. |
| 18–19 | Reutiliza las etiquetas del grupo y cierra el recurso. |

### Clúster AKS

| Líneas | Explicación |
|---|---|
| 21–24 | Declara el clúster; toma nombre de la variable y región/grupo del resource group, creando la dependencia correspondiente. |
| 25 | Usa el nombre del clúster como `dns_prefix`, parte del nombre DNS generado por AKS; no es el hostname del Ingress de la aplicación. |
| 26 | Pasa la versión de Kubernetes; con el `null` predeterminado no se fija una versión. |
| 28–32 | Configura el pool inicial `default`: un número de nodos y SKU obtenidos de variables. Kubernetes aloja pods de sistema y, si no hay separación adicional, también los de aplicación en este pool. |
| 34–36 | Crea una identidad administrada por Azure de tipo `SystemAssigned` para el clúster. Su ciclo de vida está ligado al recurso. No es el service principal del pipeline. |
| 38–39 | Reutiliza etiquetas y cierra el clúster. |

### Permiso AKS → ACR

| Líneas | Explicación |
|---|---|
| 41–42 | Comentarios que explican la intención: descargar imágenes del ACR sin poner una contraseña de registro en los manifiestos. |
| 43 | Declara una asignación de rol de Azure. |
| 44 | `scope` limita la asignación al ACR creado, en vez de otorgar ese permiso a toda la suscripción. |
| 45 | `AcrPull` permite a la identidad autorizada descargar imágenes; no concede por sí solo publicación de imágenes. |
| 46 | Usa el `object_id` de la identidad **kubelet** que expone AKS. La indexación `[0]` accede al primer elemento de ese bloque. No es el client ID de GitHub ni necesariamente el identificador de la identidad del plano de control. |
| 47 | `skip_service_principal_aad_check = true` omite una comprobación previa del principal; se usa para reducir problemas de propagación de identidades recién creadas. No elimina la autorización de Azure ni garantiza que no haya retrasos. |
| 48 | Cierra la asignación. |

El service principal que ejecuta Terraform necesita permisos para crear esta
asignación; por eso el bootstrap otorga `User Access Administrator` además de
`Contributor`. Son permisos amplios a nivel de suscripción y deben revisarse
para mínimo privilegio.

## 7. [outputs.tf](./outputs.tf): resultados de Terraform

| Líneas | Explicación |
|---|---|
| 1–3 | Expone `resource_group_name` desde el nombre del grupo. |
| 5–7 | Expone `aks_name` desde el nombre real del clúster. |
| 9–11 | Expone `acr_login_server`, la dirección del registro para etiquetar y publicar imágenes. No es una contraseña. |

`output` hace los valores consultables con Terraform; no los convierte
automáticamente en variables de GitHub ni los pasa a los otros workflows. En
esta implementación, `infra.yml` repite algunos nombres en su bloque `env`,
por lo que si se cambian las variables hay que mantenerlos coherentes.

## 8. [bootstrap.sh](./scripts/bootstrap.sh): preparar la primera ejecución

**No volver a ejecutarlo para reparar el despliegue actual.** Crea una cuenta
de Storage e identidad nuevas y no es idempotente. Ante un fallo puede dejar
recursos parciales y costos. La corrección del script no cambia por sí sola las
credenciales federadas que ya existen.

### Entrada y validaciones

| Líneas | Explicación |
|---|---|
| 1 | `#!/usr/bin/env bash` busca Bash en `PATH`; el script usa sintaxis de Bash y no es un script PowerShell. |
| 2–15 | Comentarios de propósito, argumentos y permisos previos. Los comentarios no se ejecutan. |
| 16 | `set -e` intenta detener ante fallos no controlados, `-u` falla con variables no definidas y `pipefail` propaga fallos en tuberías. Bash tiene excepciones según el contexto; no es una transacción. |
| 17 | `trap ... ERR` informa de una ejecución incompleta cuando se activa la trampa de error. `>&2` dirige el aviso a stderr; **no** revierte recursos. |
| 19–21 | Lee argumento 1 (suscripción), 2 (repositorio `propietario/repo`) y 3 (subject real de `main`). `${1:?mensaje}` falla si está ausente o vacío. No es una contraseña. |
| 23–26 | Comprueba con una expresión regular que el repositorio tenga dos componentes permitidos separados por `/`; si no, escribe un error y sale con código 1. |
| 28–29 | Aclara por qué no basta adivinar el formato OIDC por fecha de creación. |
| 30–34 | `gh api` consulta metadatos de GitHub; `--jq` extrae propietario, ID del propietario, repositorio e ID del repositorio como TSV. `if ! ...` maneja el fallo explícitamente y termina antes de invocar Azure. Requiere `gh` autenticado con acceso. |
| 35 | `IFS=$'\t'` separa la respuesta por tabuladores; `read -r` asigna los cuatro campos sin interpretar barras invertidas. `<<<` entrega la cadena como entrada. |
| 36–40 | Valida nombres e IDs numéricos; si la respuesta no cumple el formato, aborta. |
| 42–43 | Construye prefijos posibles: formato antiguo con nombres y formato inmutable con nombres e IDs. Los IDs identifican entidades de GitHub; no son IDs de Azure. |
| 44–52 | `case` acepta únicamente el subject exacto de `main` sin environment, en uno de esos dos formatos. Guarda el prefijo coincidente; rechaza otros, incluidos subjects personalizados. Validar `main` no demuestra que los subjects de PR y environments estén configurados correctamente. |

### Backend remoto

| Líneas | Explicación |
|---|---|
| 54–58 | Define región, grupo del state, nombre de Storage con sufijo `$RANDOM`, contenedor y nombre de app. `$RANDOM` reduce colisiones, pero no garantiza unicidad global. |
| 60 | Selecciona la suscripción para los comandos `az` posteriores. Exige una sesión Azure autenticada y permisos adecuados. |
| 62–66 | Comprueba si `Microsoft.Storage` está registrado y, si no, solicita registro con `--wait`. Si no puede registrarlo, la preparación no debe continuar como si hubiera tenido éxito. |
| 68–69 | Muestra el nombre elegido y crea o actualiza el grupo del backend. `-o none` evita imprimir la respuesta de Azure CLI. |
| 70–75 | Crea Storage en el grupo/región, con redundancia local `Standard_LRS` y acceso público a blobs deshabilitado. Cada `\` une líneas del mismo comando. |
| 76–81 | Crea el contenedor `tfstate` con `--auth-mode key`: Azure CLI puede obtener una clave de la cuenta usando los permisos del operador. No imprime la clave en el script. Requiere acceso adecuado y no es lo mismo que autorización de datos con Entra. |

### Identidad y permisos

| Líneas | Explicación |
|---|---|
| 83–86 | Crea la app registration, extrae `appId` con `--query ... -o tsv`, lo muestra y crea el service principal correspondiente; captura su object ID. `APP_ID` identifica la aplicación; `SP_OBJECT_ID` identifica el principal al que se asignarán roles. |
| 87–88 | `:` es un comando sin efecto; la expansión `${VARIABLE:?mensaje}` falla si el valor está vacío. El control de ambos valores ocurre después de intentar crear el service principal. |
| 90–95 | Asigna `Contributor` al object ID del service principal en toda la suscripción. El rol permite gestionar muchos recursos, pero no equivale por sí solo a poder asignar cualquier rol. |
| 97–103 | Asigna `User Access Administrator` en la suscripción para poder crear la asignación `AcrPull`. Este permiso es especialmente amplio: es un trade-off para la prueba, no mínimo privilegio. |
| 105–106 | Comentario y declaración de función para evitar repetir el comando de creación de confianza. |
| 107–108 | `local` recibe nombre y subject como parámetros de esa función. |
| 109–114 | `az ad app federated-credential create` crea una regla en la app: nombre limitado a 120 caracteres, issuer de GitHub, subject esperado y audiencia de intercambio Azure. El JSON contiene `\"` para incluir comillas dentro de la cadena Bash; `-o none` oculta la respuesta normal. |
| 115 | Cierra la función. |
| 117–120 | Invoca la función cuatro veces: `main`, PR, environment `infra-approval` y environment `production`. Los subjects son distintos porque representan contextos distintos; deben coincidir exactamente con los tokens reales. |
| 122 | Consulta el tenant de la sesión Azure. |
| 124–139 | `cat <<EOF` imprime instrucciones y expande variables hasta `EOF`: IDs a guardar como secrets y nombres del backend como variables. No crea los secrets ni environments en GitHub. No imprime un token o client secret. |

La aplicación de Entra, el service principal, la identidad del clúster y la
identidad kubelet cumplen papeles distintos. El bootstrap da acceso al
**pipeline**; `AcrPull` da acceso al **kubelet** al registro.

## 9. [bootstrap-test.sh](./scripts/tests/bootstrap-test.sh): qué se prueba

Se ejecuta con Bash: `bash infra/scripts/tests/bootstrap-test.sh`. Usa
comandos falsos, por lo que **no** valida Azure, autenticación real, permisos,
costos ni capacidad de AKS.

| Líneas | Explicación |
|---|---|
| 1–2 | Selecciona Bash y activa las mismas opciones estrictas básicas. |
| 4–6 | Resuelve el directorio de scripts desde `BASH_SOURCE`, crea un directorio temporal con `mktemp -d` y registra una limpieza al salir mediante `trap ... EXIT`. Solo elimina los archivos de prueba nombrados y el directorio temporal. |
| 8–14 | Escribe un `gh` falso. Si `MOCK_GH_FAILURE=1`, falla; en otro caso devuelve un propietario, repositorio e IDs de ejemplo separados por tabuladores. El heredoc entre comillas no expande variables al crear el archivo. |
| 16–25 | Escribe un `az` falso: registra los argumentos en `az.log` y devuelve respuestas mínimas según el comando. No realiza llamadas a Azure. |
| 27–29 | Hace ejecutables los mocks, exporta su directorio y lo pone primero en `PATH` para que el bootstrap encuentre esos comandos antes que los reales. |
| 31–40 | Define `check_subjects`: vacía el log, ejecuta el bootstrap con un prefijo, recorre los cuatro contextos y busca el JSON de cada subject con `grep -F`. Una ausencia provoca fallo. |
| 42–43 | Ejecuta el caso con IDs y el caso de formato antiguo. |
| 45–59 | Para un ID incorrecto, rama incorrecta y subject personalizado, exige que el bootstrap falle y que el log de Azure siga vacío. Esto comprueba el rechazo antes de operaciones simuladas en Azure. |
| 61–69 | Simula fallo de consulta a GitHub y exige fallo sin comandos Azure. |
| 71 | Imprime éxito solo si el script llegó hasta ahí. |

## 10. [oidc-subject.yml](../.github/workflows/oidc-subject.yml): diagnóstico

Se usa para **observar** el subject real de un token del job de `main`, no para
crear una credencial. No se debe imprimir ni compartir el token completo.

| Líneas | Explicación |
|---|---|
| 1 | Nombre visible del workflow. |
| 3–4 | `on: workflow_dispatch` permite iniciarlo manualmente; para aparecer normalmente en Actions, el archivo debe estar en la rama predeterminada. |
| 6–8 | Permite solicitar token OIDC con `id-token: write` y leer contenidos con `contents: read`. `write` aquí no significa escribir archivos del repositorio. |
| 10–14 | Define el job `show-subject`, que solo corre si la referencia es `refs/heads/main`, en un runner Ubuntu. |
| 15–18 | Nombra el paso, ejecuta `actions/github-script@v7` y le entrega JavaScript multilínea. El `@v7` es una etiqueta de versión, no un SHA inmutable. |
| 19 | Pide un token OIDC con la audiencia esperada por el intercambio con Azure. El token permanece en una variable del proceso. |
| 20 | Divide el JWT por puntos, decodifica el segundo segmento `base64url` y convierte su JSON a objeto. **Decodificar no verifica la firma**; este paso solo inspecciona el contenido. Azure es quien valida el token al intercambiarlo. |
| 21–22 | Verifica que `sub` sea texto no vacío; si no, marca el paso como fallido. |
| 23–25 | En caso contrario, imprime únicamente el subject y cierra la condición. El subject identifica el contexto y puede aparecer en logs; no es el token. |

## 11. [infra.yml](../.github/workflows/infra.yml): pipeline paso a paso

### Disparadores, permisos y variables

| Líneas | Explicación |
|---|---|
| 1 | Nombre visible del workflow en Actions. |
| 3–9 | Admite ejecución manual y PR hacia `main` cuando cambian `infra/**` o el propio workflow. Un PR dispara el plan, no el apply; no hay disparador `push`. |
| 11–13 | `id-token: write` permite solicitar el token OIDC; `contents: read` permite checkout. No concede por sí solo permisos sobre Azure. |
| 15–20 | Variables `ARM_*`: client ID, tenant, suscripción y activación de OIDC para Terraform/provider/backend. Los tres primeros proceden de secrets de GitHub; son identificadores de configuración, no un client secret. |
| 21 | `TF_VAR_acr_name` hace que Terraform reciba la variable `acr_name` desde `vars.ACR_NAME`. El nombre y mayúsculas deben coincidir. |
| 22–24 | Define grupo, clúster y namespace para la post-configuración. Son valores fijos aquí: deben mantenerse alineados con Terraform si se personaliza la configuración. |
| 26–29 | Abre la lista de jobs y documenta el primer stage; las líneas con `#` son comentarios. |

### Stage 1: validar y planificar

| Líneas | Explicación |
|---|---|
| 30–35 | Identificador y nombre del job, runner Ubuntu y directorio de trabajo `infra` para los pasos `run`. Cada job usa un runner independiente. |
| 36–38 | Inicia la lista de pasos y descarga el código con `actions/checkout@v4`. |
| 40–43 | Instala Terraform 1.9.8 con la acción oficial; hace que el job use esa versión. |
| 45–46 | `terraform fmt -check -recursive` comprueba formato en el directorio y subdirectorios; `-check` falla si habría cambios, no reformatea. |
| 48–54 | `terraform init` inicializa provider y backend. Pasa el grupo y cuenta desde variables GitHub, contenedor `tfstate` y nombre lógico de blob `aks-mbco-reto.tfstate`. Estos valores deben apuntar al backend existente; cambiarlos puede apuntar a otro estado. |
| 56–57 | `terraform validate` valida sintaxis y configuración con los providers inicializados; no prueba que Azure tenga cuota ni que el despliegue vaya a funcionar. |
| 59–60 | `terraform plan -input=false -out=tfplan` calcula y guarda un plan binario, sin pedir entradas interactivas. No crea los recursos del plan. |
| 62–67 | Sube `infra/tfplan` como artifact `tfplan`, con retención de 5 días. Puede contener información sensible: controla quién puede leer los artifacts y no lo publiques como evidencia. |

### Stage 2: aplicar

| Líneas | Explicación |
|---|---|
| 69–71 | Comentarios que describen el stage; no configuran una aprobación por sí mismos. |
| 72–77 | Job `apply`: espera éxito de `validate-plan` por `needs` y solo corre en `workflow_dispatch`. `environment: infra-approval` solicita ese environment; solo habrá espera de aprobación si sus reglas están configuradas y disponibles en GitHub. |
| 78–80 | Define `infra` como directorio para comandos `run`. |
| 81–88 | Hace checkout e instala la misma versión Terraform en el nuevo runner. Los archivos y herramientas del primer runner no se comparten automáticamente. |
| 90–96 | Inicializa otra vez el mismo backend. Es necesario en este runner independiente. |
| 98–102 | Descarga el artifact `tfplan` a `infra`; así el apply usa el plan generado por el job anterior. |
| 104–105 | Aplica el archivo guardado con `-input=false`; no vuelve a calcular un plan. `-auto-approve` no reemplaza la aprobación del environment y, al usar un plan guardado, Terraform no pide una confirmación interactiva adicional. |

Antes de aprobar, inspecciona el log del **plan de esa ejecución**: `+` crea,
`~` actualiza, `-` elimina y `-/+` reemplaza. Confirma que el grupo y ACR
existentes no se vayan a eliminar o reemplazar inesperadamente. Si el state o
los recursos cambian, un plan guardado puede quedar obsoleto; genera y revisa
un plan nuevo. No borres el state para resolver un conflicto.

### Stage 3: configurar y comprobar AKS

| Líneas | Explicación |
|---|---|
| 107–113 | Comentarios e identificador del job. `needs: apply` significa que solo se ejecuta tras un apply exitoso; usa otro runner Ubuntu. |
| 114–120 | `azure/login@v2` inicia sesión Azure con OIDC usando los tres IDs de GitHub. En este job no se declara environment: el subject depende del contexto de ejecución y debe coincidir con una credencial autorizada. |
| 122–123 | `az aks get-credentials` obtiene la configuración de acceso al clúster en el runner; `--overwrite-existing` reemplaza una entrada local con el mismo nombre. Requiere autorización para obtener credenciales y acceso Kubernetes efectivo. |
| 125–126 | `kubectl get nodes -o wide` consulta los nodos y falla si no logra acceder. Ver nodos no demuestra que la aplicación esté desplegada. |
| 128–131 | Agrega y actualiza el repositorio Helm de Ingress NGINX. Helm gestiona paquetes Kubernetes llamados charts. |
| 132–136 | `helm upgrade --install` instala o actualiza la release `ingress-nginx` con el chart homónimo, en su namespace; lo crea si falta, establece una réplica del controlador y espera hasta 10 minutos. Una sola réplica no da alta disponibilidad. No se fija una versión del chart, por lo que una ejecución futura podría usar otra. |
| 138–140 | Genera el namespace del reto con `--dry-run=client -o yaml` sin crearlo directamente y lo envía por `\|` a `kubectl apply -f -`, que crea o actualiza el recurso. |
| 141 | Consulta el namespace como comprobación. Esto no despliega los manifiestos de aplicación ni ejecuta `curl`. |

El controlador Ingress puede crear recursos de red e IP con costo. Su
instalación mediante `upgrade --install` facilita repetición, pero no asegura
que cualquier reintento funcione ante fallos de red, permisos, cuota o cambios
del chart.

## 12. OIDC de extremo a extremo, sin contraseñas estáticas

1. El job tiene `id-token: write` y solicita a GitHub un JWT temporal.
2. El JWT incluye `issuer`, `subject` y `audience`. El subject depende del
   evento y de si el job usa un environment.
3. Entra compara esos valores con una credencial federada de la app. Si no
   coinciden, rechaza el intercambio; el error `AADSTS700213` que ocurrió
   corresponde a esa clase de desajuste.
4. Si la confianza es válida, Entra emite acceso para el service principal.
   Azure comprueba después los roles de ese principal sobre los recursos.
5. Terraform usa esa identidad para gestionar infraestructura; el job posterior
   usa `azure/login`. El kubelet usa otra identidad y `AcrPull` para leer ACR.

Una confianza OIDC válida no garantiza permisos Azure, acceso Kubernetes, cuota
ni disponibilidad. No pegues tokens, claves, state o planes binarios en issues
ni capturas. No compartas secretos aunque los logs intenten enmascararlos.

## 13. Qué sigue y cómo comprobarlo

1. Integrar los cambios revisados en `main`, sin asumir que un push a la rama
   de trabajo actual modifica `main`.
2. Ejecutar manualmente `01 - Infra (AKS)` desde la referencia deseada. El
   workflow no se ejecuta con apply automáticamente al hacer merge.
3. Revisar el plan nuevo y confirmar que no elimina o reemplaza inesperadamente
   los recursos existentes. Aprobar solo si la configuración del environment
   realmente solicita aprobación y el plan es correcto.
4. Verificar el resultado de apply, luego los logs de `kubectl get nodes`,
   Helm y namespace. Un fallo parcial no implica que Azure haya revertido todo.
5. Más adelante, verificar build, publicación ACR, despliegue y `curl`; esos
   resultados no se infieren del éxito de infraestructura.

Si AKS rechaza un nodo o no hay cuota/capacidad, detenerse y revisar el error;
no repetir bootstrap ni borrar recursos/state como atajo. El tamaño 4 vCPU y la
ausencia de restricciones observada no garantizan la aceptación de AKS.