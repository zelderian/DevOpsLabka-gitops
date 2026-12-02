# DevOpsLabka-gitops — лабораторні №5–7 (Argo CD, Argo Rollouts, observability)

Репозиторій конфігурації: бажаний стан кластера описаний тут, Argo CD сам приводить кластер до нього.
Код застосунку і CI — у репозиторії [DevOpsLabka](https://github.com/zelderian/DevOpsLabka).

```
bootstrap/root.yaml                    кореневий Application (App of Apps), застосовується вручну один раз
argocd-apps/devopslabka.yaml           Application застосунку (керується root)
argocd-apps/argo-rollouts.yaml         контролер Argo Rollouts (ЛР-6)
argocd-apps/kps.yaml, loki.yaml, alloy.yaml  Prometheus + Grafana + Alertmanager, Loki, збір логів (ЛР-7)
charts/devopslabka/                    Helm-чарт з ЛР-4
charts/devopslabka/values-minikube.yaml значення для minikube: тег образу, репліки, existingSecret
```

Паролів у Git немає: чарт використовує `existingSecret: devopslabka-secret`, який створюється вручну.

Версію застосунку видно на `GET /version` і `GET /health` бекенду та внизу сторінки фронтенду.
Образи `ghcr.io/zelderian/devopslabka-{backend,frontend}:<версія>` збирає CI репозиторію застосунку
з git-тегів `v1.0.0`, `v1.1.0`, ... (пакети в GHCR мають бути публічними).

## 1. Підготовка кластера і секрету

```powershell
kubectl config use-context docker-desktop     # кластер Kubernetes з Docker Desktop
kubectl create namespace devopslabka
kubectl -n devopslabka create secret generic devopslabka-secret `
  --from-literal=MONGODB_URI=mongodb://devopslabka-mongo:27017/websecurity26 `
  --from-literal=JWT_SECRET=<будь-який-рядок-довжиною-від-48-символів>
```

## 2. Встановлення Argo CD

```powershell
kubectl create namespace argocd
kubectl apply -n argocd --server-side --force-conflicts `
  -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
kubectl -n argocd get pods -w                       # дочекатися Running

# CLI: argocd-windows-amd64.exe з https://github.com/argoproj/argo-cd/releases/latest,
# перейменувати в argocd.exe і покласти в каталог з PATH

kubectl -n argocd port-forward svc/argocd-server 8080:443     # окремий термінал
argocd admin initial-password -n argocd
argocd login localhost:8080 --username admin --insecure
argocd account update-password
kubectl -n argocd delete secret argocd-initial-admin-secret
```

Інтерфейс: https://localhost:8080. Репозиторій публічний, тому `argocd repo add` не потрібен.

## 3. Підключення через App of Apps

```powershell
kubectl apply -f bootstrap/root.yaml               # єдиний ручний apply
argocd app list                                    # root і devopslabka
argocd app get devopslabka                         # Synced / Healthy
kubectl -n devopslabka get pods
helm list -n devopslabka                           # порожньо: Argo CD лише рендерить чарт
```

В інтерфейсі: root → devopslabka → дерево об'єктів (Deployment → ReplicaSet → Pod, Service, PVC, ConfigMap).

## 4. Оновлення через Git

```powershell
kubectl -n devopslabka port-forward svc/devopslabka-backend 8081:8080   # окремий термінал
curl.exe localhost:8081/version                    # {"version":"1.0.0"}

# у charts/devopslabka/values-minikube.yaml: tag: "1.0.0" -> tag: "1.1.0"
git commit -am "Release devopslabka 1.1.0"; git push
argocd app get devopslabka --refresh               # не чекати опитування Git (до 3 хв)
kubectl -n devopslabka get pods -w
curl.exe localhost:8081/version                    # {"version":"1.1.0"}
```

## 5. Дрейф, Health і відкат

```powershell
# a) дрейф без selfHeal
kubectl -n devopslabka scale deployment devopslabka-backend --replicas=5
argocd app get devopslabka                         # OutOfSync, реплік лишається 5

# увімкнути selfHeal: у argocd-apps/devopslabka.yaml selfHeal: false -> true
git commit -am "Enable selfHeal"; git push
argocd app get root --refresh
kubectl -n devopslabka scale deployment devopslabka-backend --replicas=5
kubectl -n devopslabka get deploy devopslabka-backend -w    # Argo CD повертає 2

# b) Synced, але Degraded: tag: "9.9.9" у values-minikube.yaml
git commit -am "Release 9.9.9 (broken)"; git push
argocd app get devopslabka --refresh               # Sync: Synced, Health: Degraded/Progressing
kubectl -n devopslabka get pods                    # ImagePullBackOff

# c) відкат комітом
git log --oneline
git revert <коміт із 9.9.9>; git push
argocd app get devopslabka --refresh               # Healthy
argocd app history devopslabka                     # кожна синхронізація прив'язана до коміту
curl.exe localhost:8081/version
```

Synced + Degraded: маніфест у кластері збігається з Git (тому Synced), але поди з неіснуючим образом
не запускаються (тому Degraded). `argocd app rollback` з увімкненою автосинхронізацією не працює —
Argo CD одразу поверне стан із Git, тому відкат робимо `git revert`.

## Захист (лайв-демонстрація)

1. Інтерфейс Argo CD: root → devopslabka, Synced / Healthy.
2. Зміна тегу → commit → push → Refresh → нова версія в `curl /version`.
3. `kubectl scale` → selfHeal повертає репліки.
4. Тег `9.9.9` → Synced + Degraded → `git revert` → Healthy.

Будь-яке інше значення (наприклад, `backend.replicaCount` чи `backend.config.LOGGING_LEVEL_ROOT`)
змінюється так само: правка `values-minikube.yaml` → commit → push.

## ЛР-6. Canary з Argo Rollouts

- `argocd-apps/argo-rollouts.yaml` — чарт `argo-rollouts` 2.43.12 (sync-wave -1), встановлюється з Git;
- у `values-minikube.yaml`: `rollout.enabled: true`, 4 репліки backend, кроки
  25% → ручна пауза → 50% → 30s → 75% → 30s.

```powershell
kubectl argo rollouts get rollout devopslabka-backend -n devopslabka --watch
kubectl -n devopslabka run curl --rm -it --image=curlimages/curl -- `
  sh -c 'while true; do curl -s http://devopslabka-backend:8080/version; echo; sleep 0.5; done'
kubectl argo rollouts promote devopslabka-backend -n devopslabka
kubectl argo rollouts abort devopslabka-backend -n devopslabka   # Synced + Degraded, далі git revert
```

Canary, бо backend stateless: на першому кроці новою версією обслуговується чверть запитів,
а помилки видно до повного релізу без подвійного набору подів, як у blue-green.

## ЛР-7. Observability

```powershell
kubectl create namespace monitoring
kubectl -n monitoring create secret generic grafana-admin `
  --from-literal=admin-user=admin --from-literal=admin-password=<пароль>
```

- `kps` (kube-prometheus-stack 94.4.0, ServerSideApply), `loki` (21.6.5, один процес, filesystem), `alloy` (1.16.0);
- у чарті вмикаються `serviceMonitor`, `dashboard` (ConfigMap `grafana_dashboard: "1"`), `analysis`
  (AnalysisTemplate `devopslabka-success-rate`, поріг 95%), `alerts` (PrometheusRule > 5% 5xx);
- canary: 25% → 30s → **analysis** → 50% → 30s → 75% → 30s;
- поганий реліз: `backend.failRate: "0.5"` → AnalysisRun Failed → abort → `git revert`.

PromQL / LogQL:

```
sum by (status) (rate(http_server_requests_seconds_count{namespace="devopslabka"}[1m]))
histogram_quantile(0.95, sum by (le) (rate(http_server_requests_seconds_bucket{namespace="devopslabka"}[1m])))
{namespace="devopslabka", container="backend"} | json | status >= 500
sum by (pod) (count_over_time({namespace="devopslabka"} | json | status >= 500 [1m]))
```
