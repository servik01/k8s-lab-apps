# GitOps для EKS в Стокгольме

Путь `eks/` — корневой Helm-чарт для Argo CD в `cluster_for_testing`. Bootstrap из
`tf-aws-infrastructure` создаёт Application `stockholm-eks` и передаёт фактические ID
подсетей и security group, имя instance profile и очереди Karpenter. После этого Argo CD
следит за веткой `main`.

Список приложений и путей к исходникам задан в `values.yaml`. `nginx-demo` и
`whoami` ссылаются напрямую на общие манифесты из `workloads/`. `rbac-demo`
использует Kustomize overlay поверх общего `workloads/rbac-demo`, чтобы сохранить
имена ClusterRole и ClusterRoleBinding для EKS. Argo CD создаёт приложения
по явному списку `workloads` в `eks/values.yaml`. Для общего Helm-чарта можно указать путь к чарту
и передать настройки EKS в `helm.valuesObject` или `helm.valueFiles` в Application.
Vault и monitoring требуют настройки хранилища и размещения перед подключением.

Чарт создаёт приложения в порядке CRD Karpenter → контроллер → EC2NodeClass и NodePool →
прикладные workloads. Контроллер стартует на системной группе. NodePool ограничен
8 vCPU и 32 GiB, создаёт ноды `t3.medium` с on-demand и AL2023. Для добавления EKS-приложения внесите
его имя и путь в `workloads`. Удаление записи приводит к очистке ресурсов приложения
через Argo CD. Определения kubeadm bootstrap находятся в `bootstrap/`.

Проверка структуры до развёртывания:

```sh
helm template stockholm-eks ./eks --namespace argocd \
  --set interruptionQueue=test --set instanceProfile=test \
  --set securityGroup=sg-example --set 'subnets={subnet-example}'
helm template karpenter-nodepool ./eks/karpenter \
  --set instanceProfile=test --set securityGroup=sg-example \
  --set 'subnets={subnet-example}'
```

## Перенос приложений домашней лабы

Argo CD в EKS разворачивает выбранные приложения из общего каталога `workloads/`.
`netpol-demo` — общий набор манифестов. Перед его синхронизацией примените настройку
`enableNetworkPolicy` у дополнения VPC CNI через инфраструктурный репозиторий.
`eks-gp3` использует EBS CSI, шифрование и отложенное выделение тома. Удаление PVC
удаляет связанный том. Для переноса нужны новые PVC и отдельное восстановление данных,
если они нужны в EKS.

| Приложения домашней лабы | Что требуется в EKS |
| --- | --- |
| `nginx-demo`, `whoami`, `rbac-demo`, `netpol-demo` | В списке EKS |
| `local-path-storage` | Эквивалент в EKS — `eks-gp3`; его указывают в профилях приложений |
| `redis-lab`, `postgres` | EKS overlay использует чистые тома `eks-gp3`. Bootstrap создаёт отдельный пароль PostgreSQL. Экспортёр PostgreSQL подключается вместе с мониторингом. |
| `monitoring`, `elk` | В списке EKS. Argo CD устанавливает ECK перед ELK. Хранилище — `eks-gp3`; отдельный секрет Grafana создаёт bootstrap. |
| `mesh-demo` | Linkerd, сертификаты и размещение для EKS |
| `vault`, `vault-demo` | EBS, инициализация и unseal Vault, настройка Kubernetes auth для демо |
| `lab-gateway` | GatewayClass для EKS, адреса и сертификаты Стокгольма |
| `netbird` | Отдельные ресурсы доступа EKS; действующий EC2 peer обслуживает приватный API |

Подключайте stateful приложения с чистым хранилищем и отдельными секретами окружения.

Redis и PostgreSQL стартуют с новым хранилищем. EKS overlay размещает StatefulSet
на прикладных нодах Karpenter. Bootstrap EKS создаёт `postgres/postgres-auth` при его
отсутствии и сохраняет существующий пароль при повторном запуске. Для первого
запуска Redis и PostgreSQL сначала примените инфраструктурные изменения EKS,
включая NetworkPolicy, затем опубликуйте изменения GitOps. Данные и секреты
домашнего кластера для этого не используются.

### ELK и monitoring

ELK переиспользует общие манифесты через EKS overlay. Elasticsearch и Logstash
получают новые EBS-тома, Kibana хранит состояние в Elasticsearch, Fluent Bit
собирает логи текущих EKS-нод. ECK устанавливается раньше ELK и удаляется
после управляемых им ресурсов.

Monitoring использует общий чарт kube-prometheus-stack. В EKS Prometheus,
Alertmanager и Grafana выделяют новые тома `eks-gp3`. Метрики etcd, планировщика и
controller manager из домашнего профиля отключены, поскольку control plane
управляется EKS. Bootstrap создаёт отдельный `monitoring/grafana-admin`
с пользователем `admin` и случайным паролем. Grafana и Kibana доступны как
внутрикластерные сервисы.
