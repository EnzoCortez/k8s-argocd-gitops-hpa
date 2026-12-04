<#
  Demo GitOps: Argo CD + Deployment + Service NodePort + HPA
  Requisito: el repositorio ya debe estar subido a GitHub (Argo CD lo lee de ahi).
  Uso (PowerShell como ADMINISTRADOR, desde la carpeta del repositorio):
      powershell -ExecutionPolicy Bypass -File .\scripts\run-demo.ps1 -Perfil minikube
  El script se detiene en cada captura. Toda la salida queda en evidencia-log.txt.
#>
param(
  [string]$Perfil = "minikube",
  [string]$RepoUrl = "https://github.com/EnzoCortez/k8s-argocd-gitops-hpa.git",
  [string]$Ns = "gitops-lab"
)

$ErrorActionPreference = "Continue"
$Raiz = Split-Path -Parent $PSScriptRoot
Set-Location $Raiz
Start-Transcript -Path (Join-Path $Raiz "evidencia-log.txt") -Force | Out-Null

$script:n = 0
function Captura([string]$texto) {
  $script:n++
  Write-Host ""
  Write-Host ("=" * 70) -ForegroundColor Cyan
  Write-Host (" CAPTURA {0}: {1}" -f $script:n, $texto) -ForegroundColor Cyan
  Write-Host ("=" * 70) -ForegroundColor Cyan
  Read-Host " Toma la captura de pantalla y presiona Enter para continuar" | Out-Null
}
function Titulo([string]$texto) { Write-Host ""; Write-Host ">>> $texto" -ForegroundColor Yellow }
function Salir([string]$msg) {
  Write-Host $msg -ForegroundColor Red
  Stop-Transcript | Out-Null
  exit 1
}
function Esperar-App([int]$maxSeg = 300) {
  $t = 0
  while ($t -lt $maxSeg) {
    $e = kubectl get application web-hpa -n argocd -o jsonpath="{.status.sync.status} {.status.health.status}" 2>$null
    Write-Host "  Argo CD: $e ($t s)" -ForegroundColor DarkGray
    if ($e -eq "Synced Healthy") { return }
    Start-Sleep -Seconds 10; $t += 10
  }
}
function Ver-HPA([int]$vueltas, [int]$cada = 15) {
  for ($i = 0; $i -lt $vueltas; $i++) {
    Write-Host ("--- {0:HH:mm:ss} ---" -f (Get-Date)) -ForegroundColor DarkGray
    kubectl get hpa web-hpa -n $Ns
    Start-Sleep -Seconds $cada
  }
}

# ---------------------------------------------------------------- 0. Repositorio
Titulo "Verificando que el repositorio exista en GitHub"
git ls-remote $RepoUrl | Select-Object -First 1
if ($LASTEXITCODE -ne 0) { Salir "No se encontro $RepoUrl. Sube primero el repositorio (ver README)." }

# ---------------------------------------------------------------- 1. Cluster
Titulo "Verificando minikube (perfil $Perfil)"
$estado = minikube status -p $Perfil --format "{{.Host}}" 2>$null
if ($estado -ne "Running") { minikube start -p $Perfil }
minikube update-context -p $Perfil
kubectl config use-context $Perfil | Out-Null
kubectl cluster-info --request-timeout=15s
if ($LASTEXITCODE -ne 0) { Salir "kubectl no llega al cluster. Ejecuta: minikube stop -p $Perfil ; minikube start -p $Perfil" }
kubectl get nodes -o wide
$Ip = (minikube ip -p $Perfil).Trim()
Captura "Cluster minikube en ejecucion"

# ---------------------------------------------------------------- 2. Metrics Server
Titulo "Habilitando Metrics Server (requerido por el HPA)"
minikube addons enable metrics-server -p $Perfil
kubectl rollout status deployment/metrics-server -n kube-system --timeout=180s
$t = 0
do { Start-Sleep -Seconds 10; $t += 10; kubectl top nodes 2>$null } while ($LASTEXITCODE -ne 0 -and $t -lt 180)
kubectl top nodes
Captura "Metrics Server activo: kubectl top nodes devuelve CPU y memoria"

# ---------------------------------------------------------------- 3. Argo CD
Titulo "Instalando Argo CD"
kubectl create namespace argocd 2>$null
kubectl apply --server-side --force-conflicts -n argocd -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
kubectl rollout status deployment/argocd-server -n argocd --timeout=300s
kubectl rollout status deployment/argocd-repo-server -n argocd --timeout=300s
kubectl get pods -n argocd
Captura "Pods de Argo CD en Running"

Titulo "Abriendo la interfaz web de Argo CD"
$b64 = kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}"
$Clave = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64))
$Pf = Start-Process -FilePath "kubectl" -ArgumentList "port-forward svc/argocd-server -n argocd 8080:443" -WindowStyle Minimized -PassThru
Start-Sleep -Seconds 5
Start-Process "https://localhost:8080"
Write-Host "  URL: https://localhost:8080  (aviso de certificado: Avanzado -> Continuar)" -ForegroundColor Green
Write-Host "  Usuario: admin   Contrasena: $Clave" -ForegroundColor Green
Captura "Login en la interfaz web de Argo CD"

# ---------------------------------------------------------------- 4. Application
Titulo "Creando la Application de Argo CD (Automated Sync)"
Get-Content argocd/application.yml
kubectl apply -f argocd/application.yml
Esperar-App
kubectl get application web-hpa -n argocd
Captura "Application web-hpa en estado Synced y Healthy"
Captura "Interfaz de Argo CD: arbol de la app (Deployment, Service, HPA, ReplicaSet, Pods)"

Titulo "Recursos creados por Argo CD"
kubectl get "deployment,svc,hpa,pods" -n $Ns -o wide
Captura "Deployment con 2 replicas, Service NodePort 30090 y HPA (min 2, max 5, CPU 50%)"

Start-Process "http://$($Ip):30090"
(Invoke-WebRequest -Uri "http://$($Ip):30090" -UseBasicParsing -TimeoutSec 10).Content
Captura "Aplicacion accesible en http://$($Ip):30090 (responde OK!)"

# ---------------------------------------------------------------- 5. HPA
Titulo "Generando carga para que el HPA escale"
kubectl delete pod load-generator -n $Ns --ignore-not-found 2>$null
kubectl run load-generator -n $Ns --image=busybox:1.36 --restart=Never -- /bin/sh -c "while sleep 0.01; do wget -q -O- http://web-hpa; done"
Ver-HPA 12 15
kubectl get pods -n $Ns -l app=web-hpa
kubectl top pods -n $Ns
Captura "HPA escalando: CPU sobre 50% y replicas subiendo hasta 5"
Captura "Interfaz de Argo CD mostrando los nuevos Pods (la app sigue Synced)"

Titulo "Quitando la carga: el HPA vuelve a 2 replicas"
kubectl delete pod load-generator -n $Ns
Ver-HPA 10 15
kubectl get pods -n $Ns -l app=web-hpa
Captura "HPA reduce las replicas a 2 al bajar la carga"

# ---------------------------------------------------------------- 6. GitOps
Titulo "GitOps: un cambio en Git se aplica solo al cluster"
Write-Host "  Se agregara la etiqueta version: v2 a los Pods en k8s/deployment.yml y se hara git push." -ForegroundColor Green
Read-Host "  Presiona Enter para hacer el cambio y el push" | Out-Null
$f = "k8s/deployment.yml"
$c = Get-Content $f -Raw
if ($c -notmatch "version: v2") {
  $c = $c -replace "(\r?\n)        tier: frontend", "`$1        tier: frontend`$1        version: v2"
  [IO.File]::WriteAllText((Resolve-Path $f), $c)
}
git add $f
git commit -m "GitOps: etiqueta version v2 en los Pods"
git push
git log --oneline -3
Captura "Commit y push del cambio en el repositorio"

# Argo CD revisa Git cada ~3 min; se fuerza el refresh para no esperar
kubectl annotate application web-hpa -n argocd argocd.argoproj.io/refresh=normal --overwrite
Start-Sleep -Seconds 15
Esperar-App
kubectl get application web-hpa -n argocd -o jsonpath="{.status.sync.revision}"; Write-Host ""
kubectl get pods -n $Ns -l app=web-hpa --show-labels
Captura "Argo CD detecto el commit y sincronizo: Pods nuevos con version=v2"

Titulo "Self-heal: se borra el Service a mano y Argo CD lo recrea"
kubectl delete svc web-hpa -n $Ns
Start-Sleep -Seconds 20
kubectl get svc web-hpa -n $Ns
Captura "Service recreado automaticamente por Argo CD (selfHeal)"

# ---------------------------------------------------------------- Fin
kubectl get "application" -n argocd
kubectl get "deployment,svc,hpa,pods" -n $Ns
Captura "Estado final"

if ($Pf -and -not $Pf.HasExited) { Stop-Process -Id $Pf.Id -Force }
Stop-Transcript | Out-Null
Write-Host "Listo. Log completo en evidencia-log.txt" -ForegroundColor Green
