# Despliegue GitOps con Argo CD, Kubernetes y HPA

Tarea individual: desplegar una aplicación web en Kubernetes usando **Argo CD**. El repositorio Git es la **única fuente de verdad**: Argo CD detecta los cambios y los sincroniza solo con el clúster (*Automated Sync*). La aplicación escala automáticamente con un **Horizontal Pod Autoscaler**.

## Estructura

```
k8s/                      # carpeta que Argo CD sincroniza (path de la Application)
  deployment.yml          # aplicación web, 2 réplicas, requests/limits
  service.yml             # Service NodePort 30090
  hpa.yml                 # HPA: 2 a 5 réplicas, CPU 50 %
argocd/
  application.yml         # Application de Argo CD con Automated Sync
scripts/
  run-demo.ps1            # demo completa en Windows/minikube con pausas para capturas
```

`application.yml` está fuera de `k8s/` a propósito: si estuviera dentro, Argo CD intentaría administrarse a sí mismo.

## Flujo GitOps

```
 git push ──► GitHub (repo) ◄── Argo CD revisa cada ~3 min ──► compara con el clúster
                                                               │
                              OutOfSync ──► aplica cambios ──► Synced / Healthy
```

## Explicación de cada archivo

### 1. `deployment.yml`

| Campo | Valor | Para qué sirve |
|---|---|---|
| `replicas` | `2` | Réplicas iniciales. Después las ajusta el HPA. |
| `selector.matchLabels` | `app: web-hpa` | Indica qué Pods administra el Deployment. |
| `template.metadata.labels` | `app: web-hpa` | Etiqueta que reciben los Pods. **Debe coincidir** con el selector, si no Kubernetes rechaza el Deployment. |
| `image` | `registry.k8s.io/hpa-example` | Imagen oficial de Kubernetes para demos de HPA: un Apache/PHP que hace un cálculo pesado en cada petición, así sube la CPU. |
| `containerPort` | `80` | Puerto que expone la aplicación. |
| `requests` | CPU `200m`, memoria `64Mi` | Recursos reservados. El HPA calcula su porcentaje **sobre el request**. |
| `limits` | CPU `500m`, memoria `128Mi` | Máximo que puede consumir cada contenedor. |
| `readinessProbe` / `livenessProbe` | `GET /` | Solo reciben tráfico los Pods listos; los que se cuelgan se reinician. |

`200m` = 0,2 núcleos de CPU.

### 2. `service.yml`

| Campo | Valor | Para qué sirve |
|---|---|---|
| `type` | `NodePort` | Abre un puerto en el nodo para acceder desde fuera del clúster. |
| `selector` | `app: web-hpa` | Asocia el Service con los Pods del Deployment por su etiqueta. |
| `port` | `80` | Puerto del Service dentro del clúster (`http://web-hpa`). |
| `targetPort` | `80` | Puerto del contenedor al que se reenvía el tráfico. |
| `nodePort` | `30090` | Acceso externo: `http://<IP de minikube>:30090`. |

El Service balancea las peticiones entre todas las réplicas, incluidas las que cree el HPA.

### 3. `hpa.yml`

| Campo | Valor | Para qué sirve |
|---|---|---|
| `scaleTargetRef` | Deployment `web-hpa` | Asocia el HPA con el Deployment. |
| `minReplicas` / `maxReplicas` | `2` / `5` | Límites del escalado. |
| `averageUtilization` | `50` | Objetivo: 50 % del request de CPU (100m por Pod). Si el promedio sube, agrega Pods; si baja, quita. |
| `behavior.scaleDown` | `60 s` | Ventana para reducir réplicas (por defecto son 5 min; se acorta para la demo). |

Fórmula del HPA: `réplicas deseadas = réplicas actuales × (uso actual / uso objetivo)`. Ejemplo: 2 Pods al 150 % → 2 × 150/50 = 6 → se limita a 5.

Requiere **Metrics Server** (`minikube addons enable metrics-server`); sin él, `TARGETS` aparece como `<unknown>`.

### 4. `argocd/application.yml`

| Campo | Para qué sirve |
|---|---|
| `source.repoURL` / `targetRevision` / `path` | Repositorio, rama `main` y carpeta `k8s` donde están los manifiestos. |
| `destination` | Clúster local y namespace `gitops-lab`. |
| `automated.prune` | Si se borra un archivo del repo, Argo CD borra el recurso del clúster. |
| `automated.selfHeal` | Si alguien cambia algo a mano en el clúster, Argo CD lo revierte a lo que dice Git. |
| `CreateNamespace=true` | Crea el namespace si no existe. |
| `ignoreDifferences` en `/spec/replicas` | El HPA cambia el número de réplicas. Sin esto, `selfHeal` lo vería como un cambio manual y lo regresaría a 2, peleando con el autoescalado. |

## Ejecución

### 1. Subir el repositorio (público)

Crear el repositorio vacío `k8s-argocd-gitops-hpa` en GitHub y luego:

```powershell
git init; git add .; git commit -m "Argo CD + Deployment + Service + HPA"
git branch -M main
git remote add origin https://github.com/EnzoCortez/k8s-argocd-gitops-hpa.git
git push -u origin main
```

Si el usuario de GitHub es otro, cambiar `repoURL` en `argocd/application.yml` antes del push.

### 2. Demo guiada (Windows)

PowerShell **como administrador**:

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\run-demo.ps1 -Perfil minikube
```

### 3. Comandos manuales

```powershell
# Metrics Server
minikube addons enable metrics-server
kubectl top nodes

# Argo CD
kubectl create namespace argocd
kubectl apply --server-side --force-conflicts -n argocd -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
kubectl port-forward svc/argocd-server -n argocd 8080:443      # https://localhost:8080
# contraseña de admin:
$b64 = kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}"
[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64))

# Application
kubectl apply -f argocd/application.yml
kubectl get application web-hpa -n argocd
kubectl get deployment,svc,hpa,pods -n gitops-lab

# Prueba de carga (HPA)
kubectl run load-generator -n gitops-lab --image=busybox:1.36 --restart=Never -- /bin/sh -c "while sleep 0.01; do wget -q -O- http://web-hpa; done"
kubectl get hpa web-hpa -n gitops-lab --watch
kubectl delete pod load-generator -n gitops-lab

# Self-heal
kubectl delete svc web-hpa -n gitops-lab
kubectl get svc -n gitops-lab          # Argo CD lo recrea
```

## Limpieza

```powershell
kubectl delete -f argocd/application.yml     # prune borra también los recursos de gitops-lab
kubectl delete namespace argocd
```
