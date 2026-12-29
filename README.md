# Kubernetes Home Lab — Debian 13 (Trixie)

**Русский** | [English](README.en.md)

Лабораторный кластер Kubernetes, развёрнутый через `kubeadm`, в целях изучения и экспериментов.

## Оглавление

- [Справочник](#справочник)
- [Топология](#топология)
- [Стек](#стек)
- [ArgoCD](#argocd)
- [Доступ через NetBird](#netbird-доступ-к-сервисам-без-port-forward)
- [Vault (Raft, одна реплика)](#vault-raft-одна-реплика)
- [PostgreSQL (StatefulSet)](#postgresql-statefulset)
- [Elastic Stack (ELK)](#elastic-stack-elk)
- [Эксплуатация: после перезагрузки VM](#эксплуатация-после-перезагрузки-vm)
- [Мониторинг (kube-prometheus-stack)](#мониторинг-kube-prometheus-stack)
- [Troubleshooting (из опыта этой лабы)](#troubleshooting-из-опыта-этой-лабы)

## Справочник

| Сервис | Адрес или команда |
| --- | --- |
| Argo CD (NetBird) | `https://argocd-server.argocd.k8s.lab.internal` |
| Grafana (NetBird) | `http://monitoring-grafana.monitoring.k8s.lab.internal` |
| Kibana (NetBird) | `https://elk-kb-http.elk.k8s.lab.internal` |
| PostgreSQL (NetBird) | `postgres.postgres.k8s.lab.internal:5432`, `lab`, `lab_app` |
| Prometheus | `https://prometheus.lab.local:30971` |
| Hubble | `https://hubble.lab.local:30971` |
| Kubernetes API | `k8s-api.lab.local:6443` |
| Kubernetes | `kubectl get nodes` · `kubectl get pods -A` |
| GitOps | `kubectl -n argocd get applications` |
| Vault | `kubectl -n vault exec vault-0 -- vault status` |
| Vault systemd | `sudo journalctl -b -u vault-unseal.service --no-pager` |

Команду systemd выполнить на control-plane. Настройки DNS, учётных данных и доступа приведены в разделах сервисов.

## Топология

| Роль | Hostname | IP | OS | RAM |
|------|----------|----|----|-----|
| control-plane | kubernetes | 192.168.64.55 | Debian 13 | 6 GB |
| worker | k8s-worker | 192.168.64.57 | Debian 13 | 6 GB |

Control-plane endpoint: `k8s-api.lab.local` → `192.168.64.55` (прописан в `/etc/hosts` на всех нодах).

Кластер из двух нод. На control-plane стоит штатный taint `node-role.kubernetes.io/control-plane:NoSchedule`, обычные нагрузки планируются на worker. Vault и Prometheus остаются на control-plane: их `local-path`-тома привязаны к этой ноде, поэтому в values заданы tolerations (`workloads/vault`: `server.tolerations` строкой; `workloads/monitoring`: `prometheus.prometheusSpec.tolerations`). StatefulSet Vault обновляется по `OnDelete`: после изменения шаблона под пересоздаётся вручную и требует unseal.

ArgoCD и Grafana перенесены на worker для разгрузки control-plane. Grafana использует отдельный статический local PV/PVC `grafana-worker-data`, данные скопированы с сохранением владельцев и прав. Память control-plane уменьшена с 8 до 6 GB; после перезапуска обе ноды `Ready`, все девять существовавших на тот момент Application `Synced / Healthy`. Последний замер: control-plane 2925 MiB (50%), worker 2166 MiB (56%); это наблюдение после загрузки, а не гарантия пикового потребления.

Файрвол на worker (`ufw`, `default deny incoming`): остались только SSH (22) и весь трафик с control-plane (`sudo ufw allow from 192.168.64.55`). Без второго правила control-plane не достаёт до kubelet (порт 10250), и `kubectl exec`/`logs` для подов на worker падают с `i/o timeout`. Правила под Calico (BGP, VXLAN, Typha, `10.244.0.0/16`) удалены: Cilium ходит между нодами по трафику, разрешённому правилом для control-plane. Отдельно на worker загружается таблица nftables `ansible_nodeport` (`/etc/nftables.d/ansible-nodeport.nft`, юнит `ansible-nodeport-firewall.service`): она пропускает NodePort (30000–32767) только из перечисленных подсетей, включая `192.168.64.0/24`. На control-plane `ufw` не установлен.

## Стек

| Компонент        | Версия/примечание                                  |
|------------------|-----------------------------------------------------|
| Kubernetes       | v1.36.6 (через kubeadm), etcd 3.6.8                 |
| Container runtime| containerd (SystemdCgroup=true)                      |
| CNI              | Cilium 1.20.1 под управлением ArgoCD (`platform/cilium/values.yaml`), `kubeProxyReplacement=true` |
| kube-proxy       | удалён, его роль выполняет Cilium (см. раздел «Установка Cilium») |
| Ingress | Gateway API в Cilium, HTTP 32337 и HTTPS 30971 на control-plane |
| TLS              | cert-manager + `ClusterIssuer/selfsigned-issuer`     |
| Metrics          | metrics-server (`--kubelet-insecure-tls`)            |
| GitOps           | ArgoCD `v3.6.2` + ApplicationSet (репозиторий `k8s-lab-apps`) |
| Хранилище        | local-path-provisioner v0.0.37 (default StorageClass `local-path`) |
| Секреты          | Vault (чарт 0.34.0, Vault 2.0.3), Raft на PVC, 1 реплика, unseal при загрузке через systemd; конфигурация в `iac/vault` (OpenTofu) |
| Мониторинг       | kube-prometheus-stack 91.9.0 (Prometheus, Grafana, Alertmanager), данные на PVC |
| Логи | Elasticsearch, Logstash и Kibana `9.6.0` под управлением ECK `3.6.0` |
| Сеть, наблюдаемость | Hubble (relay + UI), метрики Cilium в Prometheus |
| Тестовые приложения | `nginx-demo`, `whoami`, `rbac-demo`, `netpol-demo`, `vault-demo` (multi-arch образы под arm64) |
| База данных | PostgreSQL `postgres:17-bookworm` (проверена 17.11, arm64), StatefulSet, PVC 2Gi на worker |
| Service mesh | Linkerd `edge-26.11.1`, Helm-чарты `2026.11.1`, Gateway API CRD `v1.5.1` |
| Синхронизация секретов | External Secrets Operator, чарт `2.14.0`, Vault Kubernetes auth |
| Доступ к сервисам | NetBird Cloud + Operator `0.9.0`, NetBird router: ArgoCD, Grafana, PostgreSQL и Kibana; Cloud-конфигурация в приватном репозитории Netbird |

## Подготовка ОС (все ноды)

```bash
# Отключить swap
sudo swapoff -a
sudo sed -i '/ swap /s/^/#/' /etc/fstab

# Модули ядра
cat <<EOF | sudo tee /etc/modules-load.d/k8s.conf
overlay
br_netfilter
EOF
sudo modprobe overlay
sudo modprobe br_netfilter

# sysctl
cat <<EOF | sudo tee /etc/sysctl.d/k8s.conf
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
EOF
sudo sysctl --system

# /etc/hosts — на ВСЕХ нодах
echo "192.168.64.55 k8s-api.lab.local" | sudo tee -a /etc/hosts
```

## Установка containerd

```bash
sudo apt update
sudo apt install -y ca-certificates curl gnupg apt-transport-https

sudo install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/debian/gpg | sudo gpg --dearmor -o /etc/apt/keyrings/docker.gpg
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/debian bookworm stable" | \
  sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
# (используется codename bookworm — на момент установки репозиторий Docker ещё не поддерживал trixie)

sudo apt update
sudo apt install -y containerd.io

sudo mkdir -p /etc/containerd
containerd config default | sudo tee /etc/containerd/config.toml > /dev/null
sudo sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml
sudo systemctl restart containerd
sudo systemctl enable containerd
```

## Установка kubeadm / kubelet / kubectl

```bash
sudo apt install -y apt-transport-https ca-certificates curl gpg

curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.36/deb/Release.key | \
  sudo gpg --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
echo 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.36/deb/ /' | \
  sudo tee /etc/apt/sources.list.d/kubernetes.list

sudo apt update
sudo apt install -y kubelet kubeadm kubectl
sudo apt-mark hold kubelet kubeadm kubectl
```

## Инициализация control-plane

Выполняется **только** на control-plane ноде (192.168.64.55):

```bash
sudo kubeadm init \
  --pod-network-cidr=10.244.0.0/16 \
  --upload-certs \
  --control-plane-endpoint "k8s-api.lab.local:6443"

mkdir -p $HOME/.kube
sudo cp -i /etc/kubernetes/admin.conf $HOME/.kube/config
sudo chown $(id -u):$(id -g) $HOME/.kube/config
```

Join-команды (токен действует 24 часа, пересоздать: `kubeadm token create --print-join-command` на control-plane):

```bash
# Worker
kubeadm join k8s-api.lab.local:6443 --token <TOKEN> \
  --discovery-token-ca-cert-hash sha256:<HASH>

# Доп. control-plane (HA)
kubeadm join k8s-api.lab.local:6443 --token <TOKEN> \
  --discovery-token-ca-cert-hash sha256:<HASH> \
  --control-plane --certificate-key <CERT_KEY>
```

## Установка Cilium

```bash
CILIUM_CLI_VERSION=$(curl -s https://raw.githubusercontent.com/cilium/cilium-cli/main/stable.txt)
curl -L --fail --remote-name-all https://github.com/cilium/cilium-cli/releases/download/${CILIUM_CLI_VERSION}/cilium-linux-arm64.tar.gz
sudo tar xzvfC cilium-linux-arm64.tar.gz /usr/local/bin
rm cilium-linux-arm64.tar.gz

cilium install \
  --set kubeProxyReplacement=true \
  --set k8sServiceHost=k8s-api.lab.local \
  --set k8sServicePort=6443
cilium status --wait
```

> **kube-proxy не нужен, но нужен прямой адрес API.** Параметры `k8sServiceHost`/`k8sServicePort` обязательны, если kube-proxy удалён: иначе после перезагрузки агент Cilium пытается дойти до API через ClusterIP `10.96.0.1`, а маршрутизацию этого адреса делает он же (см. Troubleshooting). Имя `k8s-api.lab.local` работает: агент и оператор запускаются в `hostNetwork` и используют `/etc/hosts` ноды, поэтому запись `192.168.64.55 k8s-api.lab.local` на ноде обязательна (Cilium CLI подставляет адрес API из kubeconfig сам). После установки Cilium переводится под управление ArgoCD (раздел «Cilium под управлением ArgoCD»), и `cilium upgrade` больше не используется.
>
> Архитектура ноды — **arm64** (UTM/Apple Virtualization на Apple Silicon), поэтому используется `cilium-linux-arm64`, а не `amd64`.

## metrics-server

```bash
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml

kubectl -n kube-system patch deployment metrics-server --type='json' \
  -p='[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]'

kubectl -n kube-system rollout status deployment metrics-server
kubectl top nodes
```

> Сразу после rollout `kubectl top nodes` может отвечать `Metrics API not available` — APIService регистрируется с задержкой 30–60 сек, это не ошибка.

После установки применён патч размещения на control-plane: с worker metrics-server не достигал локального kubelet из-за сетевого ограничения. Патч хранится в Git, но применяется вручную (компонент установлен вне ArgoCD):

```bash
kubectl -n kube-system patch deployment metrics-server --type=strategic \
  --patch-file=platform/metrics-server/placement-patch.yaml
```

## Gateway API (Cilium)

Cilium управляет Gateway `lab-gateway/lab`. Слушатели работают в сети control-plane `192.168.64.55`: HTTPS на `30971`, HTTP на `32337` с перенаправлением 308 на HTTPS. Существующие DNS-записи или записи `/etc/hosts` должны указывать на control-plane. Сертификат Gateway от `selfsigned-issuer` покрывает nginx, whoami, Grafana, Prometheus и Hubble.

GitOps-манифесты находятся в `workloads/lab-gateway/`. HTTPRoute ссылаются на сервисы в других namespace через ReferenceGrant для каждого сервиса. Контроллер включается в `platform/cilium/values.yaml`. При первом включении перезапустить оператор и при необходимости обновить агенты Cilium по одной ноде. Старый ingress-nginx удалён после проверки всех пяти маршрутов и редиректов на прежних портах.

```bash
kubectl get gatewayclass cilium
kubectl -n lab-gateway get gateway,httproute,certificate
curl -k --resolve nginx.lab.local:30971:192.168.64.55 https://nginx.lab.local:30971/
```

## cert-manager

```bash
kubectl apply -f https://github.com/cert-manager/cert-manager/releases/latest/download/cert-manager.yaml

kubectl -n cert-manager rollout status deployment cert-manager
kubectl -n cert-manager rollout status deployment cert-manager-webhook
```

ClusterIssuer (self-signed — для лабы без публичного домена Let's Encrypt не подходит):

```bash
cat <<EOF | kubectl apply -f -
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: selfsigned-issuer
spec:
  selfSigned: {}
EOF
```

## ArgoCD

```bash
kubectl create namespace argocd
kubectl apply -n argocd --server-side \
  -f https://raw.githubusercontent.com/argoproj/argo-cd/v3.6.2/manifests/install.yaml
kubectl -n argocd rollout status deployment argocd-server
```

Пароль admin:

```bash
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d; echo
```

Доступ к UI (кластер и браузер на разных машинах — Mac с VM в одной сети `192.168.64.x`):

```bash
kubectl -n argocd port-forward --address 0.0.0.0 svc/argocd-server 8080:443
```

Открыть: `https://192.168.64.55:8080` (логин `admin`, пароль — см. выше). Сертификат самоподписанный, браузер предупредит — это ожидаемо.

Сменить пароль после первого входа:

```bash
argocd account update-password
```

23 ноября 2026 Argo CD обновлён с `v3.5.3` до `v3.6.2`. Применён официальный манифест с сохранением локальных параметров размещения, числа реплик и настроек ConfigMap. Все пять активных компонентов готовы на `k8s-worker`, 17 Application в состоянии `Synced / Healthy`, а `/api/version` через NetBird вернул `v3.6.2`. Закрытая копия перед обновлением лежит на control-plane в `~/argocd-upgrade-3.6.2/backup.json`. Она содержит Kubernetes Secrets. [Argo CD v3.6.2](https://github.com/argoproj/argo-cd/releases/tag/v3.6.2)

### Размещение ArgoCD

Все пять активных компонентов ArgoCD перенесены на `k8s-worker`: `argocd-repo-server`, `argocd-application-controller` (StatefulSet), `argocd-redis`, `argocd-server`, `argocd-applicationset-controller`. PVC в namespace `argocd` нет. Размещение задано ручными патчами `spec.template.spec.nodeSelector` с `kubernetes.io/hostname: k8s-worker`; эти настройки ещё нужно сохранить в декларативной установке ArgoCD. Dex и notifications-controller остаются с нулём реплик.

## GitOps-репозиторий (`k8s-lab-apps`)

Публичный репозиторий `https://github.com/servik01/k8s-lab-apps`, ветка `main`. ArgoCD читает его без дополнительных credentials.

```
k8s-lab-apps/
├── bootstrap/
│   ├── applicationset.yaml   # применяется вручную один раз
│   └── cilium.yaml           # Application для Cilium, тоже вручную
├── platform/
│   ├── cilium/values.yaml    # значения Helm-чарта Cilium
│   └── kubeadm/config.yaml   # ClusterConfiguration kubeadm (метрики control-plane)
├── iac/
│   └── vault/                # OpenTofu: конфигурация Vault
└── workloads/                # каждая папка = одно приложение
    ├── local-path-storage/   # провижионер + kustomize-патч default class
    ├── monitoring/           # wrapper-чарт kube-prometheus-stack
    ├── vault/                # wrapper-чарт Vault (Raft)
    ├── vault-demo/           # приложение с Vault Agent Injector
    ├── rbac-demo/            # ServiceAccount, Role, ClusterRole
    ├── netpol-demo/          # NetworkPolicy в Cilium
    ├── nginx-demo/           # deployment, service, ingress
    └── whoami/               # deployment, service, ingress
```

Новые компоненты: `workloads/postgres/` (StatefulSet и Services), `workloads/mesh-demo/` (клиент и HTTP-сервер с Linkerd). Конфигурация mesh лежит в `platform/linkerd/` и `platform/linkerd-webhooks/`; отдельные Application — `bootstrap/linkerd-crds.yaml`, `bootstrap/linkerd-webhooks.yaml`, `bootstrap/linkerd.yaml`. Они применяются вручную, вне генератора `workloads/*`.

NetBird описан в `workloads/netbird/`, значения оператора — в `platform/netbird-operator/values.yaml`. Отдельные Application `bootstrap/external-secrets.yaml` и `bootstrap/netbird-operator.yaml` устанавливают операторы; их bootstrap-манифесты применяются вручную.

### ApplicationSet

Git directory generator превращает каждую папку `workloads/*` в Application: имя Application и namespace берутся из имени папки. Включены `automated` sync, `prune`, `selfHeal` и `CreateNamespace=true`, на каждом Application стоит finalizer `resources-finalizer.argocd.argoproj.io`.

```yaml
apiVersion: argoproj.io/v1alpha1
kind: ApplicationSet
metadata:
  name: workloads
  namespace: argocd
spec:
  generators:
    - git:
        repoURL: https://github.com/servik01/k8s-lab-apps.git
        revision: HEAD
        directories:
          - path: workloads/*
  template:
    metadata:
      name: '{{path.basename}}'
      finalizers:
        - resources-finalizer.argocd.argoproj.io
    spec:
      project: default
      source:
        repoURL: https://github.com/servik01/k8s-lab-apps.git
        targetRevision: HEAD
        path: '{{path}}'
      destination:
        server: https://kubernetes.default.svc
        namespace: '{{path.basename}}'
      ignoreDifferences:           # injector Vault сам пишет caBundle в webhook
        - group: admissionregistration.k8s.io
          kind: MutatingWebhookConfiguration
          jqPathExpressions:
            - '.webhooks[]?.clientConfig.caBundle'
      syncPolicy:
        automated:
          prune: true
          selfHeal: true
        syncOptions:
          - CreateNamespace=true
          - RespectIgnoreDifferences=true
          - ServerSideApply=true      # большие CRD (kube-prometheus-stack)
```

Применить один раз вручную:

```bash
kubectl apply -f bootstrap/applicationset.yaml
```

### Рабочий процесс

- **Новое приложение**: создать папку `workloads/<имя>/` с манифестами, `git push`. Через ~3 минуты (интервал опроса Git) появится Application и namespace `<имя>`.
- **Изменение**: правка манифеста в Git и `git push`. Ручные правки в кластере откатывает `selfHeal`.
- **Удаление**: `git rm -r workloads/<имя>` и `git push`. Application исчезнет, а finalizer вместе с `prune` удалит и его ресурсы.

Push с токеном из переменной окружения, без записи токена в `.git/config`:

```bash
git push "https://<user>:${MY_GH_TOKEN}@github.com/<user>/k8s-lab-apps.git" main
```

### Доступ к приложениям с Mac

Доступ через Cilium Gateway по HTTPS на порту 30971 с самоподписанным сертификатом. На Mac в `/etc/hosts`:

```
192.168.64.55 nginx.lab.local whoami.lab.local
```

Адреса: `https://nginx.lab.local:30971`, `https://whoami.lab.local:30971`.

### История миграции: App of Apps → ApplicationSet

Сначала использовался паттерн App of Apps (корневой Application `root`, следивший за папкой `apps/`). При переходе на ApplicationSet приложения отцеплялись от `root` **без удаления ресурсов**: у Application сначала снимался finalizer (`kubectl patch ... '{"metadata":{"finalizers":null}}'`), и только потом он удалялся. Если удалить Application с finalizer, Argo каскадно снесёт все его ресурсы. После применения ApplicationSet новые Application подхватили уже работающие поды, перезапуска не было.

## Хранилище (local-path-provisioner)

Приложение `workloads/local-path-storage`: манифест провижионера v0.0.37 лежит в репозитории как есть, а `kustomization.yaml` патчит StorageClass `local-path`, делая его default. Папка названа так же, как namespace в манифесте (`local-path-storage`).

- Данные лежат на диске ноды в `/opt/local-path-provisioner`, без репликации и привязаны к одной ноде.
- `volumeBindingMode: WaitForFirstConsumer`: PVC остаётся `Pending`, пока нет пода, который его использует.
- `reclaimPolicy: Delete`: удаление PVC удаляет данные.

## Vault (Raft, одна реплика)

Wrapper-чарт `workloads/vault` (`Chart.yaml` с зависимостью `vault` 0.34.0, значения в `values.yaml` под ключом `vault:`). Ключевые значения: `server.ha.enabled` + `server.ha.raft.enabled` + `replicas: 1`, `dataStorage` 2Gi на `local-path`, `disruptionBudget` выключен (при одной реплике он блокировал бы `kubectl drain`), injector включён.

Инициализация (один раз). Файл с ключами хранить **вне репозитория** (он публичный) и сделать резервную копию:

```bash
kubectl -n vault exec vault-0 -- vault operator init \
  -key-shares=1 -key-threshold=1 -format=json > ~/vault-init.json
chmod 600 ~/vault-init.json
```

На control-plane таймер `vault-unseal.timer` срабатывает через 90 секунд после загрузки. Сервис работает от пользователя `k8s` с `/home/k8s/.kube/config`, читает долю Shamir из `~/vault-init.json` и передаёт её через stdin. При ошибке systemd повторяет запуск через 30 секунд, с лимитом 10 запусков за 10 минут. Хранить файл с правами `0600`. В нём находятся полная доля Shamir (1 из 1) и первоначальный root token.

Установка из корня репозитория на control-plane от пользователя `k8s`:

```bash
install -Dm700 scripts/vault-unseal.sh ~/.local/bin/vault-unseal
sudo install -m644 scripts/vault-unseal/vault-unseal.{service,timer} /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now vault-unseal.timer
```

После перезапуска только пода запустить `~/.local/bin/vault-unseal` вручную. Эта схема автоматизирует запуск с существующим Shamir seal.

Конфигурация Vault (mount `secret/` KV v2, auth `kubernetes`, политика и роль) описана кодом в `iac/vault/` и применяется OpenTofu, см. раздел «Vault как код (OpenTofu)». Инициализация и значения секретов задаются вручную.

Токен-ревью Vault делает токеном собственного ServiceAccount: чарт создаёт ему биндинг `vault-server-binding` на `system:auth-delegator`. Приложение `workloads/vault-demo` получает секрет через аннотации `vault.hashicorp.com/*` (injector добавляет init-контейнер и sidecar `vault-agent`, секрет появляется в `/vault/secrets/config.txt`). Проверка отказа: токен чужого ServiceAccount получает `403 service account name not authorized`.

## Vault как код (OpenTofu)

Папка `iac/vault/` лежит вне `workloads/*`, поэтому ArgoCD её не трогает.

- `providers.tf`: провайдер `hashicorp/vault`, адрес и токен берутся из окружения (`VAULT_ADDR`, `VAULT_TOKEN`).
- `main.tf`: mount `secret` (KV v2), auth `kubernetes` с конфигом (`kubernetes_host = https://kubernetes.default.svc:443`, токен ревью берётся у самого Vault), политика `demo-read` и роль `demo` (ServiceAccount `vault-demo` из namespace `vault-demo`).
- `.terraform.lock.hcl` коммитится (фиксирует версию провайдера), `.gitignore` исключает состояние (`*.tfstate`), `.terraform/` и `*.tfvars`.

**Значения секретов в код не входят**: репозиторий публичный, а значения попали бы ещё и в состояние. Секрет записывается отдельно: `vault kv put secret/demo/config username=... password=...`.

Запуск на VM (OpenTofu 1.13.1, установка: `curl --proto '=https' --tlsv1.2 -fsSL https://get.opentofu.org/install-opentofu.sh -o /tmp/install-opentofu.sh`, прочитать, затем `sudo /tmp/install-opentofu.sh --install-method deb`):

```bash
kubectl -n vault port-forward svc/vault 8200:8200 >/tmp/vault-pf.log 2>&1 &
export VAULT_ADDR=http://127.0.0.1:8200
export VAULT_TOKEN="$(jq -r .root_token ~/vault-init.json)"   # только в окружении сессии, не в файлах

cd ~/k8s-lab-apps/iac/vault
tofu init
tofu plan
tofu apply
kill %1    # остановить port-forward
```

**Пересоздание Vault с нуля**: `operator init` и unseal, затем `tofu apply`, затем `kv put` для секретов. Если на живом Vault настройка уже создана руками, `apply` упрётся в «уже существует»: сначала удалить объекты (`vault secrets disable secret`, `vault auth disable kubernetes`, `vault policy delete demo-read`) или импортировать их через `tofu import`. Роль уходит вместе с auth-бэкендом.

**Состояние** лежит локально: `iac/vault/terraform.tfstate` на VM, в Git не попадает. Без него следующий `apply` на живом Vault упрётся в «уже существует», поэтому нужна копия. Секретных значений в нём нет, но файл всё равно не публиковать.

**Дрейф**: ручное удаление политики видно в `tofu plan` как `~ update in-place` (провайдер читает удалённую политику как пустую), а `tofu apply` её возвращает. Проверка привязки роли: токен чужого ServiceAccount получает `403 service account name not authorized`.

```bash
TOKEN=$(kubectl -n rbac-demo create token dev-viewer)
kubectl -n vault exec vault-0 -- vault write auth/kubernetes/login role=demo jwt="$TOKEN"
```

## RBAC и NetworkPolicy

**`workloads/rbac-demo`**: ServiceAccount `dev-viewer`, Role `pod-reader` (чтение pods и pods/log в своём namespace), ClusterRole `node-reader`. Проверка прав:

```bash
SA=system:serviceaccount:rbac-demo:dev-viewer
kubectl auth can-i delete pods -n rbac-demo --as=$SA     # no
kubectl auth can-i list nodes --as=$SA                   # yes
```

Проверка с настоящим токеном. Нужен пустой kubeconfig: клиентский сертификат админа из `~/.kube/config` API-сервер принимает раньше токена, и без этого проверялись бы права админа:

```bash
TOKEN=$(kubectl -n rbac-demo create token dev-viewer)
KUBECONFIG=/dev/null kubectl --server=https://k8s-api.lab.local:6443 \
  --certificate-authority=/etc/kubernetes/pki/ca.crt --token=$TOKEN \
  delete pod -n rbac-demo -l app=sample                  # Forbidden
```

**`workloads/netpol-demo`**: `web` (nginx) и `client` с меткой `role=client`. Политики: `default-deny-ingress`, `allow-client-to-web` и `client-egress` (только `web:80` и DNS в `kube-system`). Блокировка проявляется как **таймаут**, а не как отказ в соединении; при проблемах с DNS вместо таймаута будет `bad address`.

## PostgreSQL (StatefulSet)

`workloads/postgres/` обнаруживается ApplicationSet как Application `postgres` в одноимённом namespace. Одна реплика `postgres-0` работает на `k8s-worker`, образ `postgres:17-bookworm` (при проверке — 17.11 на arm64). Requests: 100m CPU / 256Mi, limit памяти 512Mi; startup/readiness probes используют `pg_isready`. Тег фиксирует major, но не minor или digest; смена major требует миграции данных, простая замена тега не является обновлением базы.

- Headless Service `postgres-headless` задаёт сетевую идентичность StatefulSet.
- ClusterIP Service `postgres`: `postgres.postgres.svc.cluster.local:5432`; база `lab`, администратор `postgres`.
- `volumeClaimTemplates` создаёт PVC `data-postgres-0`, 2Gi, RWO, StorageClass `local-path` с `WaitForFirstConsumer`. `PGDATA=/var/lib/postgresql/data/pgdata`.
- `persistentVolumeClaimRetentionPolicy` сохраняет PVC при удалении StatefulSet и масштабировании вниз. Ручное удаление PVC при политике PV `Delete` удаляет данные. Том привязан к worker; одна реплика не обеспечивает HA, увеличение replicas само не настраивает репликацию PostgreSQL.

Перед первым sync вручную создаются namespace и Secret `postgres-auth` с ключом `POSTGRES_PASSWORD`, вне Git. Пример генерации без вывода пароля:

```bash
kubectl create namespace postgres
(
  set -eu
  umask 077
  secret_file=$(mktemp)
  trap 'rm -f "$secret_file"' EXIT
  openssl rand -hex 24 | tr -d '\n' > "$secret_file"
  kubectl -n postgres create secret generic postgres-auth \
    --from-file=POSTGRES_PASSWORD="$secret_file"
)
```

Переменные `POSTGRES_*` инициализируют только пустой каталог данных. Изменение Secret после инициализации не меняет пароль внутри PostgreSQL. Secret и резервные копии данных не публикуются.

Проверены вход по TCP через Service с паролем и сохранность записи `public.persistence_check` после удаления пода: StatefulSet вернул `postgres-0` с новым IP и прежним PVC, запись сохранилась.

```bash
kubectl -n postgres get pods,pvc,svc -o wide
kubectl -n postgres exec postgres-0 -- \
  psql -U postgres -d lab -c 'SELECT * FROM public.persistence_check;'
```

### Ограниченный пользователь

В работающей базе вручную создан `lab_app` с `LOGIN`, `NOSUPERUSER`, `NOCREATEDB`, `NOCREATEROLE`, `NOREPLICATION`, `NOBYPASSRLS`. Ему выдан `CONNECT` к `lab`, создана схема `app` с владельцем `lab_app`, `search_path` для этой базы задан `app`. Пароль установлен интерактивно через `\password lab_app`; он не входит в Git и не совпадает с обязательной настройкой Secret администратора.

Проверено: пользователь входит через TCP с паролем, создаёт таблицы и изменяет свои данные в `app`, но получает `permission denied` при чтении `public.persistence_check`, принадлежащей администратору. Тестовая таблица отменена через `ROLLBACK`. Это пользователь-владелец своей схемы, а не роль только для чтения; общие права `PUBLIC` отдельно не ужесточались. Роль хранится в самой базе и не создаётся манифестами при установке с нуля. Бэкапы PostgreSQL пока не настроены; снимки etcd не включают данные PVC.

## Учебный стенд Redis

Redis 8.12.0 развёрнут в namespace `redis-lab` и управляется приложением Argo CD `redis-lab`.

## Elastic Stack (ELK)

Argo CD управляет ECK `3.6.0` через `bootstrap/elastic-operator.yaml` и Elastic Stack `9.6.0` через `workloads/elk/`. Elasticsearch и Logstash работают на control-plane. У Elasticsearch одна нода и PVC 5 ГиБ класса `local-path`. Статус `yellow` ожидаем, когда для реплик шардов нет второй ноды.

Для домашнего Argo CD примените отдельную проверку готовности:

```bash
kubectl -n argocd patch configmap argocd-cm --type=merge \
  --patch-file bootstrap/argocd-elasticsearch-health.patch.yaml
```

Она считает `elk/elk` готовым при `yellow`, когда ECK сообщает фазу `Ready`
и единственная нода доступна. Статус `red` считается ошибкой. После переустановки
Argo CD примените патч снова.

Fluent Bit работает на обеих нодах и передаёт stdout/stderr контейнеров через Logstash в поток `logs-k8s.container-lab`. Namespace `elk` исключён из сбора. Elasticsearch хранит логи не менее 7 дней по политике жизненного цикла потока. Тестовый вход Logstash на loopback-порту `8080` по-прежнему пишет в `logstash-lab-*`. В Kibana Discover откройте ES|QL:

```esql
FROM logs-k8s.container-lab
| KEEP @timestamp, kubernetes.namespace_name, kubernetes.pod_name, kubernetes.container_name, message
| SORT @timestamp DESC
| LIMIT 100
```

## Linkerd (service mesh)

Установлен Linkerd `edge-26.11.1` (Linux ARM64 CLI, Helm-чарты `2026.11.1`). Control plane на ноде `kubernetes`, по одной реплике, с toleration control-plane: `linkerd-destination` (4/4), `linkerd-identity` (2/2), `linkerd-proxy-injector` (2/2). Linkerd Viz и дополнительный Prometheus не устанавливались.

### Cilium и Gateway API

В `platform/cilium/values.yaml` задано `socketLB.hostNamespaceOnly: true`, `kubeProxyReplacement: true` сохранён. После синхронизации агенты Cilium перезапущены по одному; оба подтвердили `Socket LB Coverage: Hostns-only`, health показал успешные host/endpoint проверки обеих нод. Это позволяет прокси Linkerd перехватывать трафик до балансировки Service в pod namespace.

Gateway API CRD `v1.5.1` установлены вручную через server-side apply стандартного bundle. Linkerd использует их для маршрутов и политик, Cilium — для входящего трафика. Experimental `TCPRoute` не установлен; предупреждение policy-controller о пропуске watch этого типа не помешало успешной проверке.

### Сертификаты и GitOps

- Корневой CA и issuer mTLS с ECDSA P-256 созданы вручную в `~/linkerd-pki` на control-plane. Корневой сертификат действует примерно десять лет, issuer — до **6 ноября 2027, 13:24:20 UTC**. Автоматическая ротация issuer не настроена.
- Namespace `linkerd` и Secret `linkerd-identity-issuer` созданы до установки. Secret типа `kubernetes.io/tls` содержит `tls.crt`, `tls.key`, `ca.crt`; `identity.issuer.scheme: kubernetes.io/tls` использует готовый Secret. Корневой приватный ключ в кластер не передавался. В Git хранится только публичный CA в `platform/linkerd/values.yaml`; приватные ключи необходимо сохранять вне Git.
- Для webhook используется отдельная цепочка cert-manager: два Issuer, Certificate CA и три серверных Certificate из `platform/linkerd-webhooks/certificates.yaml`. Серверные сертификаты действуют 90 дней, обновление начинается за 30 дней до истечения; `externalSecret` и `injectCaFrom` исключают случайную генерацию при рендере Helm. Ротация всей цепочки CA требует отдельного планирования.
- Три серверных ключа явно используют `encoding: PKCS8`, usages `digital signature` и `server auth`. Без PKCS8 контейнер `policy` завершался с `failed to read TLS key: could not load private key`; после перевыпуска восстановился автоматически.
- Bootstrap Application `linkerd-crds`, `linkerd-webhooks`, `linkerd` не имеют finalizer, используют `selfHeal: true`, `prune: false`. У `linkerd` два источника (чарт и Git values); `caBundle` Mutating/ValidatingWebhookConfiguration исключён из сравнения с `RespectIgnoreDifferences=true`, его заполняет cert-manager.

На чистом кластере сначала нужны Gateway API CRD, namespace и issuer Secret с сертификатами, затем `bootstrap/linkerd-crds.yaml`, `bootstrap/linkerd-webhooks.yaml` (дождаться Ready всех Certificate), затем `bootstrap/linkerd.yaml`. Публичный trust anchor в Git должен соответствовать issuer Secret: восстановление только манифестов без ключей недостаточно. `workloads/mesh-demo` следует синхронизировать после готовности control plane, иначе при `failurePolicy: Ignore` поды могут создаться без прокси.

### Проверка mesh и mTLS

`workloads/mesh-demo/`: Deployments `client` (busybox) и `web` (nginx), Service `web`, namespace `mesh-demo`. Оба на worker; injection включён аннотацией `linkerd.io/inject: enabled` только на шаблонах этих подов. Прокси requests: 10m CPU / 32Mi. Остальные приложения в mesh не включены.

Клиент делает `http://web` каждые пять секунд. Оба пода стали `2/2 Running`, Application — `Synced / Healthy`, в логе `HTTP request OK`. Успешны `linkerd check` и `linkerd check --proxy --namespace mesh-demo`, включая проверку сертификатов прокси.

```bash
linkerd check
linkerd check --proxy --namespace mesh-demo
kubectl -n mesh-demo logs deployment/client -c client --tail=10
linkerd diagnostics proxy-metrics -n mesh-demo deploy/web \
  > /tmp/mesh-web-proxy-metrics.txt
linkerd diagnostics proxy-metrics -n mesh-demo deploy/client \
  > /tmp/mesh-client-proxy-metrics.txt
grep '^request_total' /tmp/mesh-web-proxy-metrics.txt | grep 'tls="true"'
grep '^request_total' /tmp/mesh-client-proxy-metrics.txt | grep 'tls="true"'
```

mTLS подтверждён: серверные метрики показывают `tls="true"` и `client_id`, клиентские — `tls="true"` и `server_id`. Идентичность обоих — `default.mesh-demo.serviceaccount.identity.linkerd.cluster.local`, поскольку используется общий ServiceAccount `default`. Приложения говорят по HTTP, защищено соединение между прокси. Политика пока `all-unauthenticated`: mTLS наблюдаемого трафика не означает запрета незашифрованным клиентам. Отдельные ServiceAccount и обязательная авторизация ещё не настроены.

## NetBird: доступ к сервисам без port-forward

ArgoCD доступен с Mac, подключённого к NetBird Cloud: **https://argocd-server.argocd.k8s.lab.internal**. DNS возвращает ClusterIP `10.106.250.7`; доступ с Mac проверен ответом HTTP 200. Самоподписанный сертификат по-прежнему требует доверия в браузере. Grafana опубликована через NetworkResource, PostgreSQL и Kibana — через Terraform в приватном репозитории NetBird; адреса и политики описаны ниже.

Конфигурация NetBird Cloud теперь управляется приватным репозиторием Netbird. Изменения Cloud-групп, политик, ресурсов и DNS выполнять там через Terraform plan/apply. Kubernetes router и существующие манифесты оператора остаются здесь; перед изменением совместно управляемых объектов нужно согласовать владельца полей.

### External Secrets и Vault

`bootstrap/external-secrets.yaml` устанавливает External Secrets Operator (чарт `2.14.0`) в namespace `external-secrets`. Webhook-сертификат выпускает cert-manager через `ClusterIssuer/selfsigned-issuer`; встроенный cert-controller выключен. Application проверен в состоянии `Synced / Healthy`.

Секреты записаны в Vault вручную, их значения не хранятся в Git. External Secrets использует Kubernetes auth с audience `vault`, отдельными ServiceAccount и ролями с доступом только на чтение соответствующего пути:

| Vault KV v2 | Поле | Kubernetes Secret в `netbird` | Ключ |
|---|---|---|---|
| `secret/netbird` | `setup_key` | `netbird-setup-key` | `NB_SETUP_KEY` |
| `secret/netbird-operator` | `api_key` | `netbird-mgmt-api-key` | `NB_API_KEY` |

Политики и роли описаны в `iac/vault/netbird.tf` и `iac/vault/netbird-operator.tf` и применены OpenTofu. Манифесты `workloads/netbird/secrets.yaml` и `operator-secret.yaml` создают SecretStore и ExternalSecret; интервал обновления — `1h`, `creationPolicy: Orphan`, `deletionPolicy: Retain`. Оба SecretStore проверены как `Valid`, ExternalSecret — `SecretSynced`. Для обновления секретов Vault должен быть unsealed; сохранённые Kubernetes Secrets при недоступности Vault остаются на месте.

### Оператор, роутер и доступ

`bootstrap/netbird-operator.yaml` устанавливает OCI-чарт `ghcr.io/netbirdio/helm-charts/netbird-operator` версии `0.9.0`, значения — `platform/netbird-operator/values.yaml`. Одна реплика, webhook TLS через cert-manager; ingress и Gateway API интеграции выключены. PAT принадлежит пользователю NetBird с ролью **Admin**: с ролью Network Admin создание SetupKey завершалось `permission denied`. Оператор создаёт собственный SetupKey для роутера; синхронизированный `netbird-setup-key` текущим NetworkRouter не используется.

В NetBird Cloud вручную созданы группа `k8s-lab-admins` с Mac и DNS-зона `k8s.lab.internal`. Для доступа настроена политика от группы администраторов к ресурсу ArgoCD. Одна только стандартная peer-политика `All ↔ All` не предоставила маршрут к этому ресурсу.

- `workloads/netbird/router.yaml`: NetworkRouter `lab` в `netbird`, одна реплика на `k8s-worker`, ссылка на DNS-зону.
- `workloads/netbird/argocd-resource.yaml`: NetworkResource `argocd` в namespace `argocd`, Service `argocd-server`, роутер `netbird/lab`, группа `k8s-lab-admins`.
- `workloads/netbird/grafana-resource.yaml`: Group `grafana` (группа NetBird `k8s-lab-grafana`) и NetworkResource `grafana` в namespace `monitoring`, Service `monitoring-grafana`, роутер `netbird/lab`.
- Application `netbird` создаётся генератором `workloads/*`; манифесты ресурсов явно задают namespace `argocd` или `monitoring`.

Оператор и роутер проверены как готовые; NetworkResource — `Ready=True`. Настройки группы администраторов, DNS-зоны и политик NetBird Cloud описаны Terraform в приватном репозитории Netbird.

### Grafana через NetBird

Адрес: **http://monitoring-grafana.monitoring.k8s.lab.internal**. DNS возвращает ClusterIP `10.103.1.3`; Service слушает TCP 80 и направляет запросы в Grafana на 3000. С Mac 11 ноября 2026 проверены маршрут через `utun100`, HTTP 302 на страницу входа и доступность приложения. Вход — обычными учётными данными Grafana.

Группа назначения `k8s-lab-grafana` управляется оператором из Git. В NetBird Cloud через API создана политика `k8s-lab-grafana-admins`: источник `k8s-lab-admins`, назначение `k8s-lab-grafana`, протокол TCP, только порт 80, направление от клиента к ресурсу. Политика и остальные Cloud-объекты Grafana импортированы в Terraform приватного репозитория Netbird. Старый `NBPolicy` оператора 0.9.0 рассчитан на `NBResource` и без него пропускает создание правила; для публикации Grafana используется `NetworkResource`.

Это прямой HTTP-доступ к Service внутри туннеля NetBird; TLS на этом адресе не настроен. Прежний HTTPS-доступ через ingress `https://grafana.lab.local:30971` продолжает работать.

Проверка на Mac:

```bash
curl -sS --connect-timeout 10 --max-time 20 \
  -o /dev/null -w 'Grafana HTTP: %{http_code}\n' \
  http://monitoring-grafana.monitoring.k8s.lab.internal
```

Ожидается HTTP 302 с перенаправлением на вход. В кластере: `kubectl -n monitoring get group.netbird.io grafana` и `kubectl -n monitoring get networkresource grafana` должны показывать `Ready=True`.

### PostgreSQL через NetBird

Cloud-конфигурация находится в приватном репозитории Netbird: Terraform создаёт группу `k8s-lab-postgres`, network resource `10.98.193.66/32`, DNS A-запись и политику `k8s-lab-postgres-admins`. Только `k8s-lab-admins` получает TCP/5432 к этому ресурсу через существующий router `lab`. Отдельный Kubernetes NetworkResource для PostgreSQL не создаётся, чтобы operator не конкурировал с Terraform.

| Параметр DBeaver / DataGrip / pgAdmin | Значение |
| --- | --- |
| Host | `postgres.postgres.k8s.lab.internal` |
| Port | `5432` |
| Database | `lab` |
| User | `lab_app` |
| Password | Ранее заданный пароль `lab_app`, не хранится в Git |
| SSL mode | `disable` (PostgreSQL TLS выключен; с Mac используется туннель NetBird) |

SSH tunnel и port-forward не требуются. Для psql, если он установлен на Mac:

```bash
psql 'host=postgres.postgres.k8s.lab.internal port=5432 dbname=lab user=lab_app sslmode=disable' -W
```

Пароль вводится интерактивно. После входа проверить `SELECT current_user, current_database();`. `lab_app` — ограниченная роль для схемы `app`; сетевой доступ не выдаёт ей дополнительных прав. Service `postgres/postgres` остаётся ClusterIP на TCP/5432 с targetPort 5432; при изменении его IP обновить Terraform-ресурс и DNS в репозитории Netbird.

Проверка сети с Mac:

```bash
dscacheutil -q host -a name postgres.postgres.k8s.lab.internal
route -n get 10.98.193.66
nc -vz -w 5 postgres.postgres.k8s.lab.internal 5432
```

11 ноября 2026 Terraform apply в репозитории Netbird создал четыре объекта без изменения существующих. С Mac проверены DNS `10.98.193.66`, маршрут через `utun100`, TCP/5432 и SCRAM-SHA-256 запрос аутентификации для `lab_app`/`lab`. Полный SQL login требует существующего пароля и этой проверкой не выполнялся.

### Kibana через NetBird

Откройте **https://elk-kb-http.elk.k8s.lab.internal** с устройства из группы `k8s-lab-admins`. Приватный репозиторий NetBird управляет DNS-записью, маршрутом `10.100.79.175/32` и правилом TCP/443. Если Service `elk/elk-kb-http` будет пересоздан с новым ClusterIP, обновите маршрут в этом репозитории.

Войдите как `elastic`. Пароль можно получить из кластера с помощью kubeconfig с доступом к Secret.

```bash
kubectl -n elk get secret elk-es-elastic-user -o jsonpath='{.data.elastic}' | base64 -d
echo
```

14 декабря 2026 года страница входа с Mac через NetBird вернула HTTP 200. Браузер может предупредить о внутреннем сертификате ECK. В команде ниже проверка сертификата отключена для диагностики соединения.

```bash
curl -ksS -o /dev/null -w '%{http_code}\n' https://elk-kb-http.elk.k8s.lab.internal/login
```

### Маршруты роутера

При диагностике routing peer автоматически выбрал `Exit Node (Belgrade)`. Маршруты к ClusterIP, pod IP и DNS уходили через `wt0`, поэтому запросы с Mac завершались таймаутом даже при рабочем туннеле. После `netbird networks deselect "Exit Node (Belgrade)"` маршруты вернулись на `eth0`, TCP к сервису и поду стал доступен, ArgoCD ответил 200.

В `router.yaml` ConfigMap `netbird-router-config` задаёт `NB_DISABLE_CLIENT_ROUTES: "true"`; контейнер `netbird` получает настройку через `envFrom`. Это отключает принятие клиентских маршрутов, включая Exit Node, сохраняя работу routing peer для сервисов Kubernetes. Прямой override `env` в операторе 0.9.0 вызвал конфликт с `NB_SETUP_KEY.valueFrom` и не применялся. Исправление через ConfigMap — `6f14f3b`; 11 ноября после пересоздания пода подтверждены переменная `true`, маршрут через `eth0` и HTTP 200 с Mac.

На ноде кластера:

```bash
kubectl -n argocd get application netbird netbird-operator external-secrets
kubectl -n netbird get networkrouter,secretstore,externalsecret
kubectl -n argocd get networkresource argocd
kubectl -n netbird exec deployment/networkrouter-lab -c netbird -- printenv NB_DISABLE_CLIENT_ROUTES
kubectl -n netbird exec deployment/networkrouter-lab -c netbird -- ip route get 10.106.250.7
```

Ожидаются `true` и маршрут через `eth0`, а не `wt0`. На Mac:

```bash
netbird networks list
route -n get 10.106.250.7
curl -k -sS --connect-timeout 10 --max-time 20 \
  -o /dev/null -w 'ArgoCD HTTP: %{http_code}\n' \
  https://argocd-server.argocd.k8s.lab.internal
```

Ресурс должен быть выбран, маршрут — идти через интерфейс NetBird (`utun…`), ответ — HTTP 200. Флаг `-k` используется здесь для проверки доступности с самоподписанным сертификатом.

## Эксплуатация: после перезагрузки VM

Ноды обслуживаются по одной. При выключении control-plane API, Vault и Prometheus недоступны, worker можно оставить включённым. После изменения RAM control-plane до 6144 MiB выполнены запуск, unseal Vault и проверка приложений. После перезапуска одного worker Vault не требует unseal, если `vault-0` не перезапускался. `/proc/swaps` проверяется на обеих нодах.

После загрузки проверить готовность нод, журнал unseal и статус Vault. При тестовой перезагрузке 20 ноября systemd запустил сервис через 90,5 секунды, Vault распечатался примерно на 91-й секунде.

```bash
cat /proc/swaps
kubectl get nodes
kubectl get pods -A
sudo journalctl -b -u vault-unseal.service --no-pager
kubectl -n vault exec vault-0 -- vault status
```

## Бэкапы etcd

На control-plane установлен `/usr/local/sbin/etcd-snapshot.sh`. Он создаёт снимок через `etcdctl` внутри `etcd-kubernetes`, проверяет чтение через `etcdutl snapshot status` и только после успеха удаляет снимки старше семи дней. Файлы лежат в `/var/lib/etcd/snapshots` (каталог `0700`, файлы `0600`). Для запуска от root используется `/etc/kubernetes/admin.conf`.

`etcd-snapshot.timer` запускает службу ежедневно в 03:00 UTC с задержкой до пяти минут. `Persistent=true` позволяет выполнить пропущенный запуск после загрузки VM. `etcd-snapshot.service` имеет `Restart=on-failure`, повтор через пять минут и таймаут пять минут. Скрипт и units добавлены в отдельную роль `etcd_backup` и playbook `etcd-backup.yml` репозитория [ansible-create-kubeadm](https://github.com/servik01/ansible-create-kubeadm/tree/main/roles/etcd_backup); применение Ansible в лабе пока отложено, текущая установка выполнена вручную.

```bash
sudo systemctl start etcd-snapshot.service
sudo systemctl status etcd-snapshot.service --no-pager
sudo systemctl list-timers --all etcd-snapshot.timer
sudo journalctl -u etcd-snapshot.service -n 25 --no-pager
```

Для `Type=oneshot` после успеха нормально `inactive (dead)` с `status=0/SUCCESS`. Проверено создание снимков около 24 MB и пробное `etcdutl snapshot restore` в отдельный каталог внутри `/var/lib/etcd`. Контрольная сумма прошла проверку, данные восстановились, обе ноды остались `Ready`; тестовый каталог затем удалён. Запуск восстановленного etcd и восстановление всего кластера не проверялись.

Снимки содержат Kubernetes Secrets и не должны попадать в Git. Они не включают данные PVC, PKI и внешние ключи шифрования. Внешнее копирование пока не настроено: потеря диска control-plane уничтожит и etcd, и его локальные снимки.

## Практика drain / uncordon

Выполнен `drain` единственного worker при отсутствии PDB. Обычные поды были выселены, DaemonSet-поды остались; CoreDNS создал замену на control-plane. Приложения без toleration остались `Pending`: control-plane имел taint, worker был закрыт для планирования.

```bash
kubectl drain k8s-worker --ignore-daemonsets --delete-emptydir-data --timeout=180s
kubectl uncordon k8s-worker
```

Это команды учебного обслуживания с простоем приложений: `--delete-emptydir-data` разрешает удаление временных данных `emptyDir`. Drain ждёт удаления старых подов, а не готовности замен. После `uncordon` ожидающие поды запустились автоматически, все Application вернулись в `Synced / Healthy`, nginx и whoami ответили HTTP 200 через NodePort control-plane.

Упражнение проводилось до переноса ArgoCD и Grafana на worker. Теперь drain затронет и их, а Grafana привязана к worker локальным томом. Две реплики на одной доступной для них ноде не защищают от её обслуживания. PDB пока не добавлен.

## Мониторинг (kube-prometheus-stack)

Приложение `workloads/monitoring`: wrapper-чарт (`Chart.yaml` с зависимостью `kube-prometheus-stack` 91.9.0 из `https://prometheus-community.github.io/helm-charts`, значения в `values.yaml` под ключом `kube-prometheus-stack:`).

**Перед первым sync** руками создаются namespace и пароль Grafana. Пароль не генерируется чартом: Helm при каждом рендере в Argo создавал бы новый случайный, и Secret вечно расходился бы с Git; в values пароль не кладём, репозиторий публичный.

```bash
kubectl create namespace monitoring
kubectl -n monitoring create secret generic grafana-admin \
  --from-literal=admin-user=admin \
  --from-literal=admin-password="$(openssl rand -base64 18)"

# прочитать пароль:
kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo
```

В шаблон ApplicationSet добавлена опция `ServerSideApply=true`: CRD этого чарта слишком велики для обычного `kubectl apply` (лимит на аннотацию `last-applied-configuration`).

Ключевые значения `values.yaml`:

- Alertmanager включён: одна реплика и PVC 1Gi на control-plane; внешние каналы уведомлений пока не настроены.
- Grafana и Prometheus за Cilium Gateway с TLS от `selfsigned-issuer` (`grafana.lab.local`, `prometheus.lab.local`).
- Prometheus: 5Gi на `local-path` control-plane, retention 7 дней; toleration позволяет пересоздать под на этой ноде.
- Grafana: 1Gi, `persistence.existingClaim: grafana-worker-data`, `nodeSelector` на `k8s-worker`, без toleration control-plane. Статические PV/PVC описаны в `workloads/monitoring/templates/grafana-worker-storage.yaml`: `storageClassName: ""`, `Retain`, local path `/opt/local-path-provisioner/grafana-worker-data`.
- `serviceMonitorSelectorNilUsesHelmValues: false` и `podMonitorSelectorNilUsesHelmValues: false`: Prometheus подхватывает ServiceMonitor и PodMonitor любых приложений, а не только с меткой этого релиза.
- Сертификаты webhook'а оператора выпускает cert-manager (`admissionWebhooks.certManager.enabled`, джобы выключены): так нет hook-джоб и дрейфа `caBundle` в Argo.
- Мониторы control-plane включены: `kubeControllerManager` и `kubeScheduler` по HTTPS с `insecureSkipVerify` (самоподписанные сертификаты), `kubeEtcd` по HTTP на 2381. Метрики открыты правкой kubeadm-конфигурации (раздел «Конфигурация kubeadm»). `kubeProxy` выключен: kube-proxy в кластере нет.
- `kubelet.serviceMonitor.insecureSkipVerify: true`: самоподписанный сертификат kubelet, как и в случае metrics-server.

Доступ: на Mac в `/etc/hosts` добавить `192.168.64.55 grafana.lab.local prometheus.lab.local`, затем `https://grafana.lab.local:30971` (логин `admin`) и `https://prometheus.lab.local:30971`. Prometheus UI открыт без аутентификации, на проде его закрывают. В **Status → Targets** должны быть `UP` apiserver, kubelet (включая cadvisor), kube-state-metrics, node-exporter, coredns.

Полезный запрос в Prometheus: `sum by (namespace) (container_memory_working_set_bytes{container!=""})`, потребление памяти по namespace.

### Метрики приложений и Alertmanager

11 ноября 2026 подключены PostgreSQL, ArgoCD и Vault. Основной datasource Grafana остаётся Prometheus. Dashboard **Lab Applications** доступен через NetBird: **http://monitoring-grafana.monitoring.k8s.lab.internal/d/lab-applications**. JSON хранится в `workloads/monitoring/dashboards/lab-applications.json`, ConfigMap с меткой `grafana_dashboard: "1"` загружается штатным sidecar Grafana.

| Источник | Реализация | Проверенные данные |
| --- | --- | --- |
| PostgreSQL | `postgres-exporter:v0.20.1`, Deployment/Service/ServiceMonitor в `workloads/postgres/monitoring.yaml` | `pg_up=1`, подключения и транзакции по базам |
| ArgoCD | Четыре ServiceMonitor в `workloads/monitoring/templates/argocd-servicemonitors.yaml` | Controller, server, repo-server, ApplicationSet; `argocd_app_info` для 17 Application |
| Vault | `vault.serverTelemetry.serviceMonitor` и Raft HCL в `workloads/vault/values.yaml` | `vault_core_unsealed=1`, runtime и request metrics |
| Alertmanager | Включён в kube-prometheus-stack | Метрики работы Alertmanager и активные алерты |

Для exporter используется отдельная роль PostgreSQL `postgres_exporter`: `LOGIN` + `pg_monitor`, без superuser, создания баз/ролей, replication и bypass RLS. Пароль смонтирован из Secret `postgres-exporter-auth` как файл, не включён в Git, URI или аргументы контейнера. Права `lab_app` остаются ограниченными. Exporter размещён на control-plane с toleration, requests `10m/32Mi`, memory limit `128Mi`; сам PostgreSQL не перезапускался.

Перед первым sync exporter или после установки PostgreSQL с пустым PVC создать роль и Secret из корня репозитория, в окружении с рабочим kubectl:

```bash
python3 scripts/bootstrap-postgres-monitoring.py
```

Скрипт использует административный локальный вход внутри `postgres-0`, создаёт случайный пароль без вывода, повторно использует пароль существующего Secret и выдаёт `pg_monitor`. Он не изменяет пароль `lab_app`. Роль хранится в PostgreSQL, Secret — в Kubernetes; при пересоздании Secret с новым паролем нужно повторно выполнить bootstrap и перезапустить exporter для перечитывания файла.

Vault сохраняет Prometheus metrics на `60s`, `disable_hostname=true`. Внутренний `/v1/sys/metrics?format=prometheus` доступен Prometheus без токена через `listener.telemetry.unauthenticated_metrics_access=true`; другие API Vault по-прежнему требуют авторизации. Этот metrics endpoint не опубликован через ingress или NetBird. После изменения HCL нужен перезапуск `vault-0` (`OnDelete`) и unseal; перед первым применением сохранён Raft snapshot `/root/vault-before-monitoring-20261111T121621Z.snap` на control-plane.

Alertmanager: одна реплика на control-plane, PVC `1Gi` на `local-path`, requests `10m/64Mi`, memory limit `256Mi`. Prometheus обнаруживает его автоматически. Datasource **Alertmanager** в Grafana теперь указывает на работающий сервис. Внешние email/Telegram/Slack-получатели не настроены: receiver `null`, алерты доступны в UI/API. Доставка Prometheus → Alertmanager проверена по штатному алерту `Watchdog` — это постоянный контрольный сигнал, а не авария приложения.

В `workloads/monitoring/templates/application-alerts.yaml` заданы правила:

- `LabPostgreSQLUnavailable`: `pg_up=0` в течение 2 минут.
- `LabApplicationMetricsUnavailable`: endpoint новых метрик недоступен 5 минут.
- `LabArgoCDApplicationUnhealthy`: health приложения вне `Healthy/Progressing` в течение 10 минут.
- `LabVaultSealed`: `vault_core_unsealed=0` в течение минуты.

Проверка в кластере:

```bash
kubectl -n postgres get deployment postgres-exporter
kubectl -n monitoring get alertmanager,pvc,pods
kubectl get servicemonitors -A
kubectl -n monitoring get prometheusrule lab-applications
```

В Grafana Explore выбрать Prometheus и проверить `pg_up`, `argocd_app_info`, `vault_core_unsealed`, `alertmanager_alerts`. Новые scrape targets проверены как `UP`, правила вычисляются без ошибок. Помимо dashboard **Lab Applications**, существующие Kubernetes/Cilium dashboards продолжают работать.

### Перенос Grafana на worker

Grafana остановлена через `replicas: 0` в Git, после синхронизации ArgoCD и удаления пода сделан архив данных. Старому PV `pvc-ad02317a-3577-45d3-bcc9-805e5fdfc2c3` выставлен `Retain`. Архив передан на worker по SSH, SHA-256 совпал; восстановлено 55 MB данных с владельцем `472:472`, каталог ограничен правами `0750`.

После создания нового PV/PVC и состояния `Bound` в values заданы `existingClaim`, размещение на worker и `replicas: 1`. Grafana запустилась `3/3 Running`; работа UI и сохранность данных подтверждены. Архивы `/var/backups/grafana-migration/grafana-data.tar.gz` на обеих нодах и старые данные на control-plane пока сохранены для отката. Старый PVC мог быть удалён ArgoCD при prune; исходный каталог сохраняет политика PV `Retain`.

При установке с нуля каталог на worker нужно заранее создать и назначить владельца `472:472`; манифест статического PV сам не создаёт каталог и не восстанавливает данные. При будущих обновлениях Grafana учитывать `ReadWriteOnce`: на время миграции/работ с томом под должен быть остановлен; для обновлений без двух одновременно пишущих подов использовать стратегию `Recreate`.

## Наблюдаемость сети (Hubble)

Hubble и метрики включены значениями в `platform/cilium/values.yaml` и применяются через Git и ArgoCD (раздел «Cilium под управлением ArgoCD»). Первоначально они включались командой `cilium upgrade` с теми же параметрами.

```yaml
hubble:
  enabled: true
  relay:
    enabled: true
  ui:
    enabled: true
    ingress:
      enabled: true
      className: nginx
      annotations:
        cert-manager.io/cluster-issuer: selfsigned-issuer
      hosts:
        - hubble.lab.local
      tls:
        - secretName: hubble-tls
          hosts:
            - hubble.lab.local
  metrics:
    enabled: [dns, drop, tcp, flow, port-distribution, icmp]
    serviceMonitor:
      enabled: true
prometheus:
  enabled: true
  serviceMonitor:
    enabled: true
operator:
  prometheus:
    enabled: true
    serviceMonitor:
      enabled: true
```

UI: `https://hubble.lab.local:30971` (запись в `/etc/hosts` на Mac: `192.168.64.55 hubble.lab.local`), namespace выбирается слева сверху. Hubble показывает потоки по мере появления, поэтому в тихом namespace карта пуста. Демонстрация дропа NetworkPolicy: запустить под без метки `role=client` и обращаться из него к `web`, а для сравнения из `client`:

```bash
kubectl -n netpol-demo run intruder --image=busybox:1.37 --restart=Never -- sleep 3600
kubectl -n netpol-demo exec intruder -- wget -qO- --timeout=2 http://web
kubectl -n netpol-demo exec deploy/client -- wget -qO- --timeout=2 http://web
kubectl -n netpol-demo delete pod intruder
```

В UI `client → web` идёт сплошной линией с вердиктом `forwarded`, а `intruder → web` красным пунктиром с вердиктом `dropped`. Узел `intruder` подписан именем namespace: Hubble берёт подпись из метки `app`, а у пода из `kubectl run` её нет.

Метрики: в Prometheus появляются цели `cilium-agent` (порт 9962), `cilium-operator` (9963) и `hubble` (9965). Скрейп идёт по IP ноды, потому что агент работает в сети хоста. Дропы по политикам: `sum by (reason, protocol) (increase(hubble_drop_total[30m]))`.

CLI (сборка под arm64, как и у Cilium CLI):

```bash
HUBBLE_VERSION=$(curl -s https://raw.githubusercontent.com/cilium/hubble/main/stable.txt)
curl -L --fail --remote-name-all \
  https://github.com/cilium/hubble/releases/download/${HUBBLE_VERSION}/hubble-linux-arm64.tar.gz
sudo tar xzvfC hubble-linux-arm64.tar.gz /usr/local/bin
rm hubble-linux-arm64.tar.gz

cilium hubble port-forward &
hubble observe --namespace netpol-demo --verdict DROPPED --last 20
```

## Cilium под управлением ArgoCD

Раньше Cilium ставился и обновлялся через CLI, а его параметры хранились только в Helm-релизе в кластере. После того как на холодном старте это сломало кластер (см. Troubleshooting), параметры перенесены в Git.

- `platform/cilium/values.yaml`: значения чарта, выгруженные из Helm-релиза (`k8sServiceHost: k8s-api.lab.local`, `kubeProxyReplacement`, Hubble, метрики).
- `bootstrap/cilium.yaml`: Application с двумя источниками: чарт `cilium` версии 1.20.1 из `https://helm.cilium.io/` и этот репозиторий как `ref: values`. Применяется вручную. Папка `platform/` лежит вне `workloads/*`, поэтому ApplicationSet её не трогает.

Особенности Application:

- **Нет finalizer**: удаление Application не сносит CNI.
- **`ignoreDifferences` для `/data`** у Secret'ов `cilium-ca`, `hubble-server-certs`, `hubble-relay-client-certs` (вместе с `RespectIgnoreDifferences=true`): чарт генерирует эти сертификаты при каждом рендере, и без правила Argo ротировал бы их при каждой синхронизации.
- **`automated` с `selfHeal: true` и `prune: false`**: ручные правки откатываются к Git, но Argo ничего не удаляет сам.

Выгрузка значений из релиза (Cilium CLI хранит его в Secret'е Helm, без установки `helm`; перед коммитом проверить вывод на секреты):

```bash
REL=$(kubectl -n kube-system get secret -l owner=helm,name=cilium,status=deployed \
  -o jsonpath='{.items[0].metadata.name}')
kubectl -n kube-system get secret "$REL" -o jsonpath='{.data.release}' \
  | base64 -d | base64 -d | gunzip | jq '.config'
```

Порядок миграции, который сработал без перезапуска подов: Application без `automated`, затем сравнение через `argocd app diff cilium --core` (единственное расхождение: аннотация `argocd.argoproj.io/tracking-id`), ручной `argocd app sync cilium --core` и сверка `startTime` подов до и после, и только потом включение `automated`. CLI `argocd` в режиме `--core` берёт Argo из kubeconfig, ему нужен namespace `argocd` в текущем контексте: `kubectl config set-context --current --namespace=argocd` (после диффа вернуть `default`). Сборка под arm64: `argocd-linux-arm64` со страницы релизов.

**Правило**: все изменения Cilium делаются в `platform/cilium/values.yaml` и `git push`, `cilium upgrade` не используется. CLI остаётся для `cilium status` и диагностики. Значение `k8sServiceHost: k8s-api.lab.local` работает потому, что агент и оператор в `hostNetwork` резолвят имя через `/etc/hosts` ноды.

Установка на чистый кластер: сначала Cilium ставится CLI (раздел «Установка Cilium»), затем `kubectl apply -f bootstrap/cilium.yaml`. Argo «усыновит» ресурсы, различие только в метках трекинга.

## Обновление Kubernetes с 1.35 до 1.36: пошаговый процесс

Инструкция для этой лаборатории: один control-plane `kubernetes` (`192.168.64.55`) и worker `k8s-worker` (`192.168.64.57`), Debian 13 ARM64, kubeadm, Cilium без kube-proxy. Цель — **v1.36.6**, пакет **`1.36.6-1.1`**. При следующем обновлении сначала выберите конкретный patch-релиз и соответствующую версию пакета; команды ниже не являются автоматическим выбором «последней» версии.

Последовательность — control-plane, затем worker, по одной ноде. Основа: [процедура kubeadm 1.35 → 1.36](https://v1-36.docs.kubernetes.io/docs/tasks/administer-cluster/kubeadm/kubeadm-upgrade/), [смена apt-репозитория](https://kubernetes.io/docs/tasks/administer-cluster/kubeadm/change-package-repository/), [drain](https://kubernetes.io/docs/tasks/administer-cluster/safely-drain-node/). Для Cilium проверяется [матрица совместимости](https://docs.cilium.io/en/stable/network/kubernetes/requirements/), для mesh — [поддерживаемые версии Linkerd](https://linkerd.io/docs/reference/k8s-versions/).

### 1. Проверить исходное состояние и запланировать простой

На control-plane под пользователем `k8s`:

```bash
kubectl get nodes -o wide
kubectl get pods -A -o wide
kubectl -n argocd get applications
kubectl get pdb -A
kubectl get pvc -A
kubectl -n vault exec vault-0 -- vault status
kubeadm version -o short
apt-cache policy kubeadm kubelet kubectl
apt-mark showhold
sudo -n true
```

Исходная версия обеих нод — 1.35.10; продолжать следует только при здоровом API, готовых нодах и понятной причине каждого нездорового приложения. Проверить совместимость Cilium, Linkerd, admission webhooks и используемых API с целевой версией. В этой лаборатории PDB на момент обновления нет. Если PDB блокирует drain, сначала разобраться с репликами и доступностью; не обходить его через `--disable-eviction`.

Один control-plane означает краткую недоступность API при замене static pods. Drain control-plane останавливает Vault и Prometheus на локальных PV; drain worker затрагивает PostgreSQL, Grafana, ArgoCD и NetBird router. Они не смогут переехать с локальными томами на другую ноду. Работать по SSH через адреса нод, поскольку доступ через NetBird/ArgoCD во время обслуживания worker прервётся. `--delete-emptydir-data` ниже разрешает потерю временных данных `emptyDir`, но не удаляет PVC.

### 2. Сделать резервные копии

На **каждой ноде**, до изменения пакетов, в её SSH-сессии:

```bash
backup_dir="/root/kubernetes-before-1.36-$(date -u +%Y%m%dT%H%M%SZ)"
sudo install -d -m 700 "$backup_dir"
sudo cp -a /etc/kubernetes /var/lib/kubelet/config.yaml \
  /etc/apt/sources.list.d/kubernetes.list "$backup_dir/"
sudo sh -c 'dpkg-query -W kubeadm kubelet kubectl > "$1/packages.txt"; apt-mark showhold > "$1/holds.txt"' sh "$backup_dir"
printf 'Backup: %s\n' "$backup_dir"
df -h / /var/lib/containerd
```

Дополнительно на **control-plane**, в той же сессии с переменной `backup_dir`:

```bash
sudo systemctl start etcd-snapshot.service
sudo systemctl show etcd-snapshot.service -p Result -p ExecMainStatus
sudo ls -lt /var/lib/etcd/snapshots | head -5
kubectl -n kube-system get cm kubeadm-config -o yaml \
  | sudo tee "$backup_dir/kubeadm-config.yaml" >/dev/null
set -o pipefail
kubectl -n postgres exec postgres-0 -- pg_dumpall -U postgres \
  | sudo tee "$backup_dir/postgres-all.sql" >/dev/null
sudo chmod 600 "$backup_dir/postgres-all.sql"
```

Ожидаются `Result=success`, `ExecMainStatus=0` и новый снимок; сервис сам проверяет его через `etcdutl`. Дамп PostgreSQL нужен отдельно: снимок etcd содержит объекты Kubernetes, а не данные на PVC. Сохранить доступ к существующему `~/vault-init.json` для unseal, не печатая его содержимое. Конфигурация, дамп и ключи содержат секреты: хранить вне Git; копия на той же VM не защищает от потери её диска.

### 3. Установить новый kubeadm на control-plane

Только на `kubernetes`:

```bash
sudo sed -i 's@core:/stable:/v1\.35/deb/@core:/stable:/v1.36/deb/@' \
  /etc/apt/sources.list.d/kubernetes.list
sudo apt-get update
apt-cache madison kubeadm
sudo apt-mark unhold kubeadm
sudo apt-get install -y kubeadm=1.36.6-1.1
sudo apt-mark hold kubeadm
kubeadm version -o short
sudo kubeadm upgrade plan v1.36.6
```

Меняется только канал Kubernetes в существующем apt source; уже установленный keyring сохраняется. Перед установкой убедиться, что `1.36.6-1.1` есть в выводе apt. На этом этапе kubelet и API ещё старые. `upgrade plan` проверяет кластер и показывает изменения компонентов; при ошибке остановиться, а не добавлять `--ignore-preflight-errors`.

### 4. Обновить control-plane

```bash
sudo kubeadm upgrade apply v1.36.6 --skip-phases=addon/kube-proxy --yes
kubectl get --raw='/readyz?verbose'
kubectl -n kube-system get pods -o wide
kubectl -n kube-system get ds kube-proxy --ignore-not-found
```

Kubeadm использует ConfigMap `kubeadm-config`, обновляет static pods, etcd, CoreDNS и конфигурацию kubelet. Флаги метрик controller-manager/scheduler и etcd должны сохраниться. `--skip-phases=addon/kube-proxy` обязателен для этой установки: Service/NodePort обслуживает Cilium. Предупреждение об отсутствующем ConfigMap kube-proxy ожидаемо; DaemonSet kube-proxy после операции появиться не должен. Дождаться здорового API перед следующим шагом.

### 5. Обновить kubelet и kubectl на control-plane

```bash
kubectl drain kubernetes --ignore-daemonsets --delete-emptydir-data --timeout=300s
sudo apt-mark unhold kubelet kubectl
sudo apt-get install -y kubelet=1.36.6-1.1 kubectl=1.36.6-1.1
sudo apt-mark hold kubelet kubectl
sudo systemctl daemon-reload
sudo systemctl restart kubelet
kubectl uncordon kubernetes
kubectl wait --for=condition=Ready node/kubernetes --timeout=180s
kubectl get nodes -o wide
```

Drain делает ноду недоступной для новых назначений и эвакуирует обычные поды; DaemonSet и static pods остаются. Замены подов на локальных томах могут ждать `uncordon`. После обновления kubelet нужен restart; `uncordon` возвращает планирование, а `Ready` ноды ещё не означает готовность всех приложений.

### 6. Восстановить Vault и проверить control-plane перед worker

```bash
kubectl -n vault wait --for=jsonpath='{.status.phase}'=Running pod/vault-0 --timeout=180s
~/.local/bin/vault-unseal
kubectl -n vault exec vault-0 -- vault status
kubectl -n vault wait --for=condition=Ready pod/vault-0 --timeout=180s
kubectl -n linkerd get pods
kubectl -n kube-system get pods
kubectl top nodes
```

Команда unseal рассчитана на существующую лабораторную схему Shamir **1 share / threshold 1** и локальный файл инициализации. Она не выводит ключ. Не выполнять `vault operator init` повторно. Перед worker проверить готовность Vault, Linkerd, CoreDNS, Hubble relay и metrics-server. Если metrics-server сменил размещение и `top` не работает, применить сохранённый патч (из корня репозитория):

```bash
kubectl -n kube-system patch deployment metrics-server --type=strategic \
  --patch-file platform/metrics-server/placement-patch.yaml
```

### 7. Подготовить worker

В SSH-сессии **`k8s@192.168.64.57`** выполнить смену репозитория и установку kubeadm из шага 3, но вместо `upgrade plan/apply` запустить:

```bash
sudo sed -i 's@core:/stable:/v1\.35/deb/@core:/stable:/v1.36/deb/@' \
  /etc/apt/sources.list.d/kubernetes.list
sudo apt-get update
apt-cache madison kubeadm
sudo apt-mark unhold kubeadm
sudo apt-get install -y kubeadm=1.36.6-1.1
sudo apt-mark hold kubeadm
kubeadm version -o short
sudo kubeadm upgrade node
```

На worker `upgrade apply` не используется: control-plane уже обновлён, `upgrade node` подготавливает локальную конфигурацию kubelet. Worker kubelet пока остаётся 1.35.10. При ошибке не переходить к установке нового kubelet.

### 8. Drain worker, обновление пакетов и возврат нагрузки

С **control-plane**:

```bash
kubectl drain k8s-worker --ignore-daemonsets --delete-emptydir-data --timeout=300s
```

На **worker**:

```bash
sudo apt-mark unhold kubelet kubectl
sudo apt-get install -y kubelet=1.36.6-1.1 kubectl=1.36.6-1.1
sudo apt-mark hold kubelet kubectl
sudo systemctl daemon-reload
sudo systemctl restart kubelet
```

С **control-plane**:

```bash
kubectl uncordon k8s-worker
kubectl wait --for=condition=Ready node/k8s-worker --timeout=180s
kubectl get pods -A -o wide
```

Дождаться приложений, а не только завершения drain. Для PostgreSQL проверить готовность `postgres-0` и сохранность данных, для Grafana — существующий PVC, для ArgoCD — сервер и контроллеры. Если Vault injector или другие webhooks ещё не готовы, сначала восстановить их и только затем пересоздавать зависимые поды.

### 9. Проверить результат и обновить Git

На control-plane:

```bash
kubectl get nodes -o wide
kubectl -n argocd get applications
kubectl get pods -A
kubectl get deployments,statefulsets -A
kubectl top nodes
kubectl -n netbird get networkrouter,secretstore,externalsecret
kubectl -n argocd get networkresource argocd
kubectl -n postgres exec postgres-0 -- pg_isready -U postgres
"$HOME/.linkerd2/bin/linkerd" check
"$HOME/.linkerd2/bin/linkerd" check --proxy --namespace mesh-demo
for pod in $(kubectl -n kube-system get pods -l k8s-app=cilium -o name); do
  kubectl -n kube-system exec "$pod" -- cilium-health status --probe
  kubectl -n kube-system exec "$pod" -- cilium-dbg status
done
sudo systemctl start etcd-snapshot.service
sudo systemctl show etcd-snapshot.service -p Result -p ExecMainStatus
```

На **каждой ноде** проверить `dpkg-query -W kubeadm kubelet kubectl`, `apt-mark showhold` и `systemctl is-active kubelet`: версии должны быть `1.36.6-1.1`, все три пакета — hold. На Mac проверить ArgoCD через NetBird:

```bash
curl -k -sS --connect-timeout 10 --max-time 20 \
  -o /dev/null -w 'ArgoCD HTTP: %{http_code}\n' \
  https://argocd-server.argocd.k8s.lab.internal
```

Критерии завершения: обе ноды `Ready` на v1.36.6, приложения `Synced / Healthy`, все ожидаемые контейнеры готовы, Cilium видит обе ноды и health endpoints, Linkerd check успешен, NetBird и ESO готовы, данные PostgreSQL/Grafana сохранились. Проверить метрики mTLS из раздела Linkerd и HTTP ingress nginx/whoami. Обновить `kubernetesVersion` в `platform/kubeadm/config.yaml` и текущую версию/apt-канал в обоих README; сделать Conventional Commit. Исторические записи о предыдущих обновлениях не заменять.

Если apt/dpkg сообщает о занятой блокировке, дождаться завершения владеющего процесса. Lock-файлы не удалять. После освобождения проверить `sudo dpkg --audit` и `dpkg-query -W kubeadm kubelet kubectl`, затем выполнить оставшиеся `apt-mark hold`, restart и uncordon. Успешная распаковка пакетов и успешное закрепление hold — отдельные проверки.

### Если шаг завершился ошибкой

Не обслуживать вторую ноду, пока первая не восстановлена. Сохранить вывод ошибки, проверить `journalctl -u kubelet -n 100 --no-pager`, pod events и API health. Не запускать `kubeadm reset` и не подменять `/var/lib/etcd` при работающем etcd. Резервные manifests kubeadm лежат в `/etc/kubernetes/tmp`; обычный downgrade пакетов не является откатом состояния etcd. Восстановление из снимка — отдельная аварийная процедура с остановкой компонентов и проверкой версий. Если ошибка была до смены control-plane, состояние пакетов и apt source можно сверить с созданной копией; не восстанавливать их вслепую после успешного обновления API.

### Результат обновления 11 ноября 2026

Обе ноды обновлены **1.35.10 → 1.36.6**, все три пакета на каждой ноде — `1.36.6-1.1` и hold. Etcd — `3.6.8-0`, CoreDNS — `v1.14.2`; kube-proxy не установлен. Containerd, Cilium 1.20.1 и Linkerd edge-26.11.1 не обновлялись. Флаги метрик в `kubeadm-config` сохранились.

Резервные каталоги: control-plane — `/root/kubernetes-before-1.36-20261111T094133Z`, worker — `/root/kubernetes-before-1.36-20261111T094138Z`. До обновления выполнены снимок etcd и дамп PostgreSQL; после обновления новый снимок также успешно создан и проверен сервисом.

При выполнении возникли три эксплуатационных момента:

- Краткая apt-блокировка после установки пакетов control-plane: владеющий процесс завершился, hold повторён; `dpkg --audit` не показал проблем.
- Пока NetBird webhook запускался после drain worker, создание некоторых подов отклонялось с `FailedCreate`. После готовности webhook PostgreSQL восстановился; для `vault-demo` и `netpol-demo/client` выполнен `rollout restart`, оба deployment восстановились. Это показывает, почему нужно проверять число реплик deployment/StatefulSet, а не только готовность уже существующих подов.
- Пересоздание NetBird router обнаружило неприменённый override `env`: оператор конфликтовал с ссылкой на setup key, а роутер снова выбирал Exit Node. Настройка переведена на ConfigMap/`envFrom`, применена через ArgoCD и проверена в новом поде; ручной deselect больше не нужен.

Финальные проверки: обе ноды Ready, 17 Application Synced/Healthy, ожидаемые поды и контроллеры готовы; Cilium host/endpoint health 2/2 с обеих нод, Linkerd proxy check успешен и метрики показывают `tls="true"`. Vault unsealed, ESO SecretStore Valid и ExternalSecret SecretSynced, NetBird router/resource Ready. Запись `public.persistence_check` и ограничения `lab_app` сохранились; nginx/whoami вернули 200, Grafana — 302, ArgoCD с Mac через NetBird — 200.

## Обновление Kubernetes до 1.35

6 ноября 2026 обе ноды последовательно обновлены с v1.34.12 до **v1.35.10**. Пакеты `kubeadm`, `kubelet`, `kubectl` установлены как `1.35.10-1.1` из apt-репозитория `v1.35` и закреплены через `apt-mark hold`. Containerd и Cilium при этом не обновлялись.

Перед обновлением сделаны свежий снимок etcd, копии `/etc/kubernetes`, конфигурации kubelet и apt в `/root/kubernetes-before-1.35-*` на каждой ноде. На control-plane в том же закрытом каталоге сохранён `postgres-all.sql` через `pg_dumpall` (содержит чувствительные данные и роли, не добавлять в Git).

Порядок: новый kubeadm и `upgrade plan`; на первой control-plane — `kubeadm upgrade apply v1.35.10 --skip-phases=addon/kube-proxy --yes`; затем drain, обновление kubelet/kubectl, restart kubelet и uncordon. На worker — новый kubeadm, `kubeadm upgrade node`, drain, обновление kubelet/kubectl, restart и uncordon. Drain выполнялся с `--ignore-daemonsets --delete-emptydir-data`, с временной недоступностью приложений. После пересоздания `vault-0` выполнен unseal существующим локальным ключом.

Kubeadm обновил etcd до **3.6.6-0**, CoreDNS до **v1.13.1**. Фаза kube-proxy пропущена явно, DaemonSet не создан: Service и NodePort продолжает обслуживать Cilium. `platform/kubeadm/config.yaml` актуализирован до v1.35.10; флаги метрик control-plane сохранены. После drain Hubble relay оказался на worker и не мог подключиться к `hubble-peer` (таймаут). В values Cilium его размещение закреплено на control-plane с toleration, возвращая прежнюю рабочую топологию. `vault-demo` пересоздан после готовности Vault injector, чтобы вернуть sidecar.

Итоговые проверки: обе ноды Ready на v1.35.10, все 46 подов Ready, 14 Application Synced/Healthy, Cilium health 2/2 и Hostns-only, Linkerd check и TLS-метрики успешны. PostgreSQL сохранил тестовую запись и ограничения `lab_app`; nginx/whoami вернули 200, Grafana — 302. После обновления metrics-server также возвращён на control-plane сохранённым placement-патчем; `kubectl top` снова видит обе ноды. Создание снимка новым etcd проверено успешно. Последний замер: worker 2405Mi (63%), control-plane 3269Mi (56%).

## Конфигурация kubeadm (метрики control-plane)

По умолчанию kubeadm привязывает controller-manager (порт 10257), scheduler (10259) и метрики etcd (2381) к `127.0.0.1`, и Prometheus в кластере до них не достаёт. Параметры лежат в `platform/kubeadm/config.yaml` (`kubeadm.k8s.io/v1beta4`, где `extraArgs` это список пар `name`/`value`):

- `controllerManager` и `scheduler`: `bind-address: 0.0.0.0`.
- `etcd`: `listen-metrics-urls: http://127.0.0.1:2381,http://192.168.64.55:2381`. Loopback в списке стоит первым, чтобы пробы etcd остались на `127.0.0.1:2381`; метрики etcd идут по HTTP без аутентификации, поэтому слушаем только адрес ноды, а не все интерфейсы.
- `InitConfiguration` закрепляет `advertiseAddress` и имя ноды, чтобы фаза `etcd` не пересчитала параметры существующего члена кластера.
- `kubernetesVersion` **должен совпадать с реальной версией кластера** (`kubeadm version`, `kubectl get nodes`). Фазы `init phase control-plane` и `init phase etcd local` берут версии образов из этого поля: с устаревшим значением kubeadm соберёт манифесты со старыми образами (например, etcd 3.5 вместо 3.6, apiserver на минорную версию ниже), а etcd не умеет читать данные, записанные более новой версией. После `kubeadm upgrade` значение в `platform/kubeadm/config.yaml` обновляется в Git.

**Манифесты в `/etc/kubernetes/manifests` руками править нельзя**: следующий `kubeadm upgrade` перезапишет их из ConfigMap `kubeadm-config`. Поэтому правится конфигурация, манифесты регенерируются фазами kubeadm, а затем конфигурация загружается обратно в кластер.

Перед правкой резервные копии, которые лежат в домашней директории вне репозитория (в них приватные ключи кластера):

```bash
kubectl -n kube-system exec etcd-kubernetes -- etcdctl \
  --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key \
  snapshot save /var/lib/etcd/snapshot.db
sudo cp /var/lib/etcd/snapshot.db ~/etcd-snapshot-$(date +%F).db
sudo cp -a /etc/kubernetes ~/kubernetes-backup-$(date +%F)
sudo chown -R $USER: ~/etcd-snapshot-* ~/kubernetes-backup-*
```

Регенерация по одному компоненту, от наименее рискованного. После каждой фазы сверка с резервной копией (`B` это каталог `~/kubernetes-backup-*`), kubelet пересоздаёт static pod сам в течение минуты:

```bash
B=$(ls -d ~/kubernetes-backup-* | tail -1)
sudo kubeadm init phase control-plane scheduler --config platform/kubeadm/config.yaml
sudo diff $B/manifests/kube-scheduler.yaml /etc/kubernetes/manifests/kube-scheduler.yaml
sudo kubeadm init phase control-plane controller-manager --config platform/kubeadm/config.yaml
sudo diff $B/manifests/kube-controller-manager.yaml /etc/kubernetes/manifests/kube-controller-manager.yaml
sudo kubeadm init phase etcd local --config platform/kubeadm/config.yaml   # API ненадолго теряет хранилище
sudo diff $B/manifests/etcd.yaml /etc/kubernetes/manifests/etcd.yaml
sudo kubeadm init phase upload-config kubeadm --config platform/kubeadm/config.yaml
```

Допустимый дифф: смысловое изменение только одно (`--bind-address` или `--listen-metrics-urls`). Строка при этом «переезжает» (kubeadm сортирует аргументы), а у scheduler и controller-manager пропадают поля `host: 127.0.0.1` у проб: для `0.0.0.0` kubeadm убирает `host`, и пробы идут на адрес пода (в `hostNetwork` это IP ноды). Откатывать нужно, если изменились `--cluster-cidr`, `--service-cluster-ip-range`, `--initial-cluster`, `--listen-peer-urls`, `--advertise-client-urls`, `--name`, `--data-dir` или образ.

Откат компонента: `sudo cp $B/manifests/<файл>.yaml /etc/kubernetes/manifests/`. Если кластер совсем не поднимается, в запасе снимок etcd.

Проверка: `sudo ss -tlnp | grep -E ':10257|:10259|:2381'` (у первых двух `*`, у `:2381` два адреса), `curl -s http://192.168.64.55:2381/metrics | head -3`, `kubectl -n kube-system get cm kubeadm-config -o jsonpath='{.data.ClusterConfiguration}' | grep -A3 extraArgs` (три блока), затем цели `kube-controller-manager`, `kube-scheduler`, `kube-etcd` в Prometheus в состоянии `up`.

## Смена IP ноды (например, после переноса VM)

Симптомы: `kubectl` отвечает `connection refused`, в `journalctl -u kubelet` `dial tcp <старый IP>:6443: no route to host`, etcd и apiserver в CrashLoop (etcd не может занять старый адрес). Старый IP зашит в трёх местах: манифесты static pod'ов (etcd, apiserver), kubeconfig'и компонентов (`kubelet.conf`, `scheduler.conf`, `controller-manager.conf`) и сертификаты (SAN apiserver, etcd server/peer). Список файлов: `sudo grep -rl <старый IP> /etc/kubernetes`.

1. Обновить `/etc/hosts` (`<новый IP> k8s-api.lab.local`) и сделать резервные копии: `sudo cp -a /etc/kubernetes ~/kubernetes-backup-newip` и `sudo cp -a /var/lib/etcd ~/etcd-data-backup`.
2. В `platform/kubeadm/config.yaml` заменить IP (`advertiseAddress`, `listen-metrics-urls`) и **проверить `kubernetesVersion`**: он должен совпадать с реальной версией кластера.
3. Перевести kubeconfig'и с IP на имя:
   ```bash
   sudo sed -i 's#https://<старый IP>:6443#https://k8s-api.lab.local:6443#' \
     /etc/kubernetes/{kubelet,scheduler,controller-manager}.conf
   ```
4. Перевыпустить сертификаты (старые убрать, иначе kubeadm их не пересоздаст):
   ```bash
   mkdir -p ~/old-pki
   sudo mv /etc/kubernetes/pki/apiserver.{crt,key} ~/old-pki/
   sudo mv /etc/kubernetes/pki/etcd/server.{crt,key} ~/old-pki/
   sudo mv /etc/kubernetes/pki/etcd/peer.{crt,key} ~/old-pki/
   sudo kubeadm init phase certs apiserver   --config platform/kubeadm/config.yaml
   sudo kubeadm init phase certs etcd-server --config platform/kubeadm/config.yaml
   sudo kubeadm init phase certs etcd-peer   --config platform/kubeadm/config.yaml
   ```
5. В манифестах etcd и apiserver заменить IP: `sudo sed -i 's/<старый IP>/<новый IP>/g' /etc/kubernetes/manifests/{etcd,kube-apiserver}.yaml`, затем проверить, что образы остались прежними (`grep image: /etc/kubernetes/manifests/*.yaml`). Регенерация через `kubeadm init phase` допустима только при актуальном `kubernetesVersion` (см. раздел «Конфигурация kubeadm»).
6. `sudo systemctl restart kubelet`, затем **перезапустить scheduler и controller-manager**: static pod читает kubeconfig только при старте. Если этого не сделать, поды не создаются и не планируются (scheduler в `0/1 Running`, ReplicaSet не порождает поды):
   ```bash
   sudo mv /etc/kubernetes/manifests/kube-scheduler.yaml /etc/kubernetes/manifests/kube-controller-manager.yaml /tmp/
   sleep 20
   sudo mv /tmp/kube-scheduler.yaml /tmp/kube-controller-manager.yaml /etc/kubernetes/manifests/
   ```
7. После подъёма API обновить peer URL в etcd и загрузить конфигурацию обратно:
   ```bash
   kubectl -n kube-system exec etcd-kubernetes -- etcdctl --endpoints=https://127.0.0.1:2379 \
     --cacert=/etc/kubernetes/pki/etcd/ca.crt --cert=/etc/kubernetes/pki/etcd/server.crt \
     --key=/etc/kubernetes/pki/etcd/server.key member list -w table
   # затем member update <ID> --peer-urls=https://<новый IP>:2380 (те же флаги)
   sudo kubeadm init phase upload-config kubeadm --config platform/kubeadm/config.yaml
   ```
8. Распечатать Vault, проверить `cilium status`, `kubectl get pods -A | grep -v Running` и статусы Application в ArgoCD. Поды, зависшие в `Unknown` с момента потери ноды, удалить: Deployment создаст новые. Обновить `/etc/hosts` на клиентских машинах. Если Vault-injector не успел стартовать к моменту пересоздания пода, `vault-demo` поднимется без sidecar `vault-agent`: удалить под ещё раз после того, как `vault-agent-injector` станет `Ready`.

Чтобы упростить следующий переезд: DHCP-резервация или статический IP для VM.

## Известные моменты / TODO

- **Linkerd**: обновить issuer mTLS до 6 ноября 2027 года, сохранить ключи вне Git, зафиксировать установку Gateway API CRD декларативно. Следующая практика — отдельные ServiceAccount и авторизация в `mesh-demo`; Viz пока не установлен.
- **PostgreSQL**: настроить и проверить резервное копирование данных и ролей; текущий local PV не защищает от потери worker.
- **Vault**: после каждого перезапуска пода нужен ручный unseal (auto-unseal: transit или облачный KMS). Состояние OpenTofu лежит локально на VM: кандидат на удалённый backend. Для провайдера используется root token, лучше отдельный токен с узкой политикой.
- **Cilium под ArgoCD**: Application (`bootstrap/cilium.yaml`) применяется вручную, как и ApplicationSet. `prune: false`, чтобы Argo не удалял ресурсы CNI сам. Версия чарта обновляется правкой `targetRevision` в манифесте Application и повторным `kubectl apply -f bootstrap/cilium.yaml`.
- **Метрики control-plane** открыты на адресе ноды: controller-manager и scheduler требуют токен с правом на `/metrics` (у Prometheus он есть), а метрики etcd идут по HTTP без аутентификации. Для лабы это приемлемо, на проде такие порты закрывают сетевыми политиками или файрволом.
- **IP ноды** не закреплён за VM (меняется при переносе на другой хост): настроить DHCP-резервацию или статический адрес; порядок действий при смене IP — раздел «Смена IP ноды».
- **Локальные тома** привязаны к нодам: Vault и Prometheus — к control-plane, Grafana и PostgreSQL — к worker. Автоматического переноса данных между ними нет; нужны бэкапы томов или хранилище с подходящей отказоустойчивостью.
- **Файрвол worker**: в `allowed_v4` таблицы `ansible_nodeport` по-прежнему стоит `10.244.0.0/16` от прежнего кластера на Calico, для Cilium он не нужен. При пересоздании worker-VM нужно заново выставить правила `ufw` и подсеть в таблице, иначе будут падать `exec`/`logs` и NodePort.
- **Версия containerd** на нодах разная (control-plane 2.3.6, worker 2.4.2): выровнять и закрепить `apt-mark hold containerd.io`.
- **`--pod-network-cidr=10.244.0.0/16`** указан по инерции (дефолт для flannel); для Cilium не обязателен — используется его собственный IPAM (`cluster-pool`), если явно не переопределить при `cilium install`.
- **Установка ArgoCD**: манифест `install.yaml` при обычном `kubectl apply` не применяет CRD `applicationsets.argoproj.io` (см. Troubleshooting). Для обновлений использовать `kubectl apply --server-side --force-conflicts`.
- **ApplicationSet** лежит в `bootstrap/` и применяется вручную. Его можно отдать под GitOps отдельным Application, а в `spec` добавить `syncPolicy.preserveResourcesOnDeletion: true`, чтобы удаление ApplicationSet не сносило workloads.
- Частые ошибки `kubeadm join`/`init`, с которыми столкнулись в процессе, и способ их устранения — см. раздел «Troubleshooting» ниже.

## Troubleshooting (из опыта этой лабы)

**`FileAvailable--etc-kubernetes-kubelet.conf already exists` / `Port 10250 in use` при `kubeadm join`**
Обычно значит, что команда `join` по ошибке выполняется на ноде, где уже есть kubeadm-конфигурация (например, на самой control-plane ноде вместо отдельной worker-машины). Проверить `hostname -I` и сверить с тем IP, который должен быть control-plane.

Если нужно начать заново на ноде:

```bash
sudo kubeadm reset -f
sudo rm -rf /etc/cni/net.d /var/lib/etcd $HOME/.kube /etc/kubernetes/manifests/*
sudo iptables -F && sudo iptables -t nat -F && sudo iptables -t mangle -F && sudo iptables -X
sudo systemctl restart containerd kubelet
```

**`kubeadm join` на новой VM: `FileAvailable--etc-kubernetes-kubelet.conf already exists`, а `hostname -I` показывает IP worker, не control-plane**
На VM остался собственный кластер (в этой лабе: одноузловой кластер на Calico, поднятый при подготовке образа). Признак: в `/etc/kubernetes/manifests` лежат `etcd.yaml` и `kube-apiserver.yaml`, `ss -tlnp` показывает 6443 и 2379. Лечение: `kubeadm reset -f` и очистка из блока выше; предупреждения `calico ... 10.96.0.1:443 connection refused` при `reset` ожидаемы (API старого кластера уже мёртв). Затем `rm -rf /var/lib/cni /var/lib/calico /var/run/calico`, перезагрузка (убирает интерфейсы `cali*`/`tunl0` и зависшие sandbox'ы), проверка `/proc/swaps`, после этого новый `join` со свежим токеном. Перед `reset` обязательно убедиться, что команда выполняется на worker, а не на control-plane.

**`kubectl exec` / `logs` для пода на worker: `dial tcp <worker-ip>:10250: i/o timeout`**
Control-plane не достаёт до kubelet worker: порт закрыт файрволом (`ufw` с `default deny incoming`). Join при этом проходит, потому что идёт в обратную сторону (worker → API). Лечение на worker: `sudo ufw allow from <control-plane-ip>`. Проверка: `nc -zv -w3 <worker-ip> 10250` с control-plane.

**`sudo: unable to resolve host <имя>` на новой VM**
Hostname сменили, а в `/etc/hosts` остался `127.0.1.1 <старое имя>`. Исправить строку `127.0.1.1` на актуальный hostname (kubelet регистрирует ноду по hostname).

**`dial tcp <control-plane-ip>:6443: connect: connection refused` при `join`**
API-сервер не слушает порт — либо `init` не выполнялся на этой ноде, либо control-plane компоненты были случайно удалены (например, через `kubeadm reset`, выполненный по ошибке на control-plane ноде). Проверить `sudo ss -tlnp | grep 6443` и `sudo crictl ps -a` на предполагаемой control-plane ноде.

**`kubelet.service` в `CrashLoop` с ошибкой `open /var/lib/kubelet/config.yaml: no such file or directory`**
Нормально и ожидаемо для ноды, которая ещё не прошла успешный `kubeadm init`/`join` — файл создаётся самим kubeadm в процессе. Исправляется автоматически после успешного join/init.

**`cannot execute binary file: Exec format error` при запуске `cilium` CLI**
Несовпадение архитектуры бинарника и ноды. Проверить `uname -m`: `aarch64` → качать `cilium-linux-arm64.tar.gz`, `x86_64` → `cilium-linux-amd64.tar.gz`.

**`kubectl port-forward` недоступен в браузере на другом хосте**
По умолчанию `port-forward` слушает только `127.0.0.1` **внутри** той машины, где выполнена команда. Если браузер открыт на другом устройстве (например, Mac, а port-forward запущен внутри VM) — добавить `--address 0.0.0.0`:
```bash
kubectl port-forward --address 0.0.0.0 svc/<service> <local-port>:<remote-port>
```
и обращаться по IP той машины, где выполнен port-forward, а не по `localhost`.

**`no matches for kind "ApplicationSet"` и `argocd-applicationset-controller` в `CrashLoopBackOff`**
CRD `applicationsets.argoproj.io` не установился вместе с ArgoCD: манифест слишком большой для обычного `kubectl apply` (лимит на аннотацию `last-applied-configuration`), остальные ресурсы при этом применяются, поэтому ArgoCD в целом работает. Проверить: `kubectl get crd | grep argoproj`. Исправление:
```bash
kubectl apply --server-side --force-conflicts \
  -f https://raw.githubusercontent.com/argoproj/argo-cd/v3.6.2/manifests/crds/applicationset-crd.yaml
kubectl -n argocd rollout restart deployment argocd-applicationset-controller
```

**`exec /usr/local/bin/docker-php-entrypoint: exec format error` в поде**
Образ собран только под amd64, а нода на arm64. Нужны multi-arch образы (`nginx`, `traefik/whoami` и подобные). Проверить архитектуры образа можно через `docker buildx imagetools inspect <image>` или на странице образа в реестре.

**`Author identity unknown` / `src refspec main does not match any` при `git push`**
Коммит не создался из-за незаданного `user.name`/`user.email`, поэтому ветки `main` локально нет и пушить нечего. Задать identity (`git config user.name ...`, `git config user.email ...`), закоммитить, затем `git branch -M main` и push.

**После перезагрузки `kubectl` отвечает `connection refused`, `kubelet` падает с `running with swap on is not supported`**
Systemd сам включает swap-раздел GPT-диска (юнит вида `dev-disk-by\x2ddiskseq-1\x2dpart4.swap`), даже если строка в `/etc/fstab` закомментирована, поэтому kubelet не стартует, а вместе с ним и apiserver. Проверка: `cat /proc/swaps` (`swapon` лежит в `/usr/sbin` и может быть вне PATH). Лечение, оба шага:
```bash
sudo swapoff -a
sudo systemctl mask "$(systemctl list-units --type=swap --all --no-legend | awk '{print $1}')"
# имя юнита содержит номер диска, который ядро присваивает при загрузке, поэтому дополнительно меняем тип раздела:
sudo sfdisk --part-type /dev/vda 4 0FC63DAF-8483-4772-8E79-3D69D8477DE4
```
Ядро перечитает таблицу разделов только после перезагрузки (`Re-reading the partition table failed: Device or resource busy` здесь нормально). Откат типа раздела: GUID `0657FD6D-A4AB-43C4-84E5-0933C84B4F4F`.

**После перезагрузки все поды в `Unknown`, `cilium-operator` в `CrashLoopBackOff` с `dial tcp 10.96.0.1:443: i/o timeout`**
Cilium заменяет kube-proxy, а kube-proxy в кластере нет: агенту нужен API-сервер, но ClusterIP `10.96.0.1` маршрутизирует сам Cilium, который из-за этого не стартует. Замкнутый круг не виден, пока в памяти ядра живут старые BPF-программы, и проявляется на холодном старте. Лечение: дать Cilium прямой адрес API, то есть `k8sServiceHost` и `k8sServicePort` в `platform/cilium/values.yaml`. Сейчас `cilium upgrade` использовать нельзя: `selfHeal` откатит правку к Git. Если кластер сломан настолько, что Argo не может синхронизироваться, временный выход это `cilium upgrade --reuse-values --set k8sServiceHost=k8s-api.lab.local --set k8sServicePort=6443`, после которого значения обязательно переносятся в Git.
Признак в журнале kubelet: `deletion queue directory /var/run/cilium/deleteQueue has too many entries`. После запуска Cilium при необходимости: `sudo rm -f /var/run/cilium/deleteQueue/*` и `sudo systemctl restart kubelet`.

**Новая папка в `workloads/` не превращается в Application**
ApplicationSet читает Git через кэш repo-server (до нескольких минут). Принудительно обновить: `kubectl -n argocd annotate applicationset workloads argocd.argoproj.io/application-set-refresh=true --overwrite`.

**`kubectl exec` сразу после удаления пода: `container not found`**
Гонка: контейнер ещё не создан. Подожди несколько секунд и повтори.


## AWS EKS GitOps

EKS applications use a separate directory, [`eks/workloads/`](eks/README.md), discovered automatically by ApplicationSet. The home lab continues to use `workloads/*`.
