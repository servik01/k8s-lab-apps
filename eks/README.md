# GitOps для EKS в Стокгольме

Путь `eks/` — корневой Helm-чарт для Argo CD в `cluster_for_testing`. Bootstrap из
`tf-aws-infrastructure` создаёт Application `stockholm-eks` и передаёт фактические ID
подсетей и security group, имя instance profile и очереди Karpenter. После этого Argo CD
следит за веткой `main`.

Список приложений и путей к исходникам задан в `values.yaml`. `nginx-demo` и
`whoami` используют общие манифесты из `workloads/`. `rbac-demo` использует EKS-вариант
с отдельным cluster-wide RBAC. Для общего Helm-чарта можно указать путь к чарту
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
