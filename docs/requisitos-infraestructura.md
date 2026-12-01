# Infraestructura: relación con el reto y evidencias

Este documento relaciona la Parte A del documento **Desafío DevSecOps 2026**
con el código. Es complementario a la [guía detallada de infraestructura](../infra/README.md):
allí se explica qué hace cada línea; aquí se distingue **requisito**,
**implementación**, **evidencia** y **pendiente**.

## Cómo interpretar el estado

- **Implementado en código**: existe una configuración que intenta cumplirlo.
- **Observado parcialmente**: se cuenta con un log o resultado concreto, pero
  no demuestra toda la cadena.
- **Pendiente de validar**: falta ejecutar o revisar la evidencia final.

La situación se basa en los resultados compartidos durante el desarrollo; no
es una consulta en tiempo real a Azure o GitHub. No marcar un requisito como
cumplido solo porque exista un archivo.

## 1. Requisitos mínimos de la Parte A

| Lo que pide el reto | Dónde se implementa y por qué | Evidencia necesaria | Estado conocido |
|---|---|---|---|
| Crear AKS `aks-mbco-reto` | [variables.tf](../infra/variables.tf) define el nombre; [main.tf](../infra/main.tf) declara el clúster y [infra.yml](../.github/workflows/infra.yml) ejecuta Terraform. | Log del apply exitoso y comprobación del clúster por nombre y estado en Azure. | **Implementado; pendiente de validar.** El último apply conocido falló al crear AKS con `Standard_B2ms`; el nuevo SKU no se ha demostrado con apply exitoso. |
| La automatización se autentica con service principal; OIDC está permitido | [bootstrap.sh](../infra/scripts/bootstrap.sh) prepara la app, service principal, roles y confianza; `infra.yml` usa `ARM_*` y `azure/login`. | Logs exitosos de autenticación de los contextos usados, sin mostrar tokens; configuración federada y roles adecuados. | **Observado parcialmente.** El flujo de infraestructura llegó a apply tras corregir OIDC. Eso no prueba por sí solo PR, otros environments ni el bootstrap modificado en Azure. |
| Pipeline valida acceso con `kubectl`, por ejemplo `get nodes` | Job `post-config` de [infra.yml](../.github/workflows/infra.yml), después de apply y `az aks get-credentials`. | Log exitoso de `kubectl get nodes -o wide` en un run del pipeline. | **Implementado; pendiente de evidencia exitosa.** |
| Instalar Ingress NGINX automáticamente después de AKS | `helm upgrade --install` en el job `post-config` de `infra.yml`. | Log exitoso de Helm y estado del controlador/servicio en el clúster. | **Implementado; pendiente de evidencia exitosa.** Instalar el controlador no equivale a probar la ruta de la aplicación. |
| Crear namespace `mbco-reto-ns` mediante pipeline | `kubectl create ... --dry-run=client` y `kubectl apply` en `infra.yml`. | Log exitoso de creación/aplicación y `kubectl get namespace`. | **Implementado; pendiente de evidencia exitosa.** |

## 2. Automatización, entregables y aprobaciones

| Punto del reto | Relación con el proyecto | Qué falta comprobar o considerar |
|---|---|---|
| El apartado 2 permite AKS manual o automatizado y presenta Terraform/Bicep como plus. | [infra/](../infra/) usa Terraform; el job manual de `infra.yml` genera plan y aplica. | El checklist de la página 3, más estricto, pide AKS automático con IaC y sin pasos manuales. El bootstrap y la configuración inicial sí requieren intervención; la aprobación solicitada es otra intervención deliberada. Documentar este alcance sin afirmar automatización completamente desatendida. |
| Infraestructura como código e instrucciones en el repositorio. | Hay archivos Terraform, esta guía y [README principal](../README.md). | Validar que un revisor pueda seguirlas con sus permisos y recursos; el backend inicial debe existir antes de `init`. |
| Workflows por stages y al menos una aprobación. | `validate-plan`, `apply` y `post-config`; `apply` referencia `infra-approval`. | En GitHub debe configurarse y estar disponible la regla de revisores; declarar el environment en YAML no demuestra que haya una aprobación efectiva. Guardar evidencia de aprobación y del plan aprobado. |
| Evidencias y documentación. | Actions conserva logs y artifacts; [evidencias](./evidencias/README.md) indica dónde registrar pruebas. | Guardar enlaces o capturas de resultados reales sin exponer tokens, state ni el plan binario. Actualizar el checklist principal conforme se obtengan evidencias. |

## 3. Decisiones de implementación, no exigencias literales

| Decisión | Justificación | Límite o riesgo |
|---|---|---|
| Terraform y state remoto en Storage | Facilitan describir, revisar y mantener recursos desde Actions. | El bootstrap debe crear el backend antes; state y planes son sensibles. No borrar el state para reintentar. |
| OIDC en vez de client secret | Evita almacenar una contraseña estática de la aplicación en el repositorio. | Exige coincidencia de issuer, audience y subject; la confianza no reemplaza permisos RBAC. |
| Contributor y User Access Administrator en suscripción | Permiten crear recursos y asignar `AcrPull` con la identidad del pipeline. | Son permisos amplios; conviene reducir alcance o aplicar condiciones cuando sea viable. |
| Un nodo `Standard_D4s_v7` | Intenta adaptarse a una cuota de 4 vCPU para la prueba; el tamaño figuró sin restricciones en la consulta compartida. | Azure puede rechazarlo; hay documentación de Microsoft contradictoria sobre mínimo de nodos. No hay alta disponibilidad, margen de cuota ni garantía de espacio para tres pods. VM y recursos asociados generan costos. |
| Terraform crea ACR y `AcrPull` | El pipeline puede publicar imágenes y el kubelet descargarlas usando identidad. | El rol del kubelet es de lectura; no prueba que la identidad del job de build tenga permisos de publicación. |
| Helm para Ingress y kubectl para namespace | Implementa automáticamente la post-configuración pedida. | El chart no tiene versión fijada; una instalación exitosa no valida el tráfico end-to-end. |

## 4. Qué conecta con el resto del end-to-end

1. **Infraestructura:** crear y preparar AKS/ACR, con acceso autenticado.
2. **Aplicación y CI:** compilar, crear imagen, pasar controles y publicar en
   ACR. El PDF permite el lenguaje en la Parte B, pero su checklist menciona
   Java 21 y Maven 3.9.x; el proyecto usa Java/Maven para cubrir ese checklist.
3. **Despliegue:** aplicar Deployment, Service, Ingress y HPA de 1 a 3 **pods**
   en `mbco-reto-ns`.
4. **Validación:** comprobar pods y respuesta con `curl`; conservar evidencia.
5. **Seguridad:** demostrar al menos 2–3 controles automatizados con resultados
   verificables, además de las aprobaciones.

Estos pasos están relacionados, pero un apply de infraestructura no demuestra
que el build, los controles de seguridad, el push o el `curl` hayan funcionado.
Su explicación detallada por archivo, incluido CodeQL, queda para la siguiente
parte de la documentación.

## 5. Siguiente verificación práctica

1. Integrar los cambios y ejecutar manualmente `01 - Infra (AKS)` desde la rama
   correspondiente.
2. Revisar el nuevo plan. El grupo y ACR existentes no deben aparecer para
   eliminación o reemplazo no esperado. No aprobar un cambio que no se entienda.
3. Si se autoriza el apply, verificar `AKS`, `kubectl`, instalación de Ingress
   y namespace en los logs de esa misma ejecución.
4. Si falla, conservar el error y revisar recursos parciales antes de actuar.
   No volver a correr el bootstrap ni eliminar recursos o state por defecto.
5. Después, continuar con build/push y despliegue/validación, guardando evidencia
   independiente de cada etapa.
