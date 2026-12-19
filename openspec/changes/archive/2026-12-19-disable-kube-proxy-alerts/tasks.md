# Tasks

Трассировка к спеке `specs/observability/centralized-telemetry/spec.md`:
**[US1]** правило `KubeProxyDown` не загружено в Prometheus и не доставляется в
Telegram, **[US2]** ресурсы мониторинга kube-proxy удалены из кластера.

## 1. Основа

- [x] 1.1 Добавить в `k8s/monitoring/kube-prometheus-stack-values.yaml` секцию
      `kubeProxy: enabled: false` с комментарием (Cilium kubeProxyReplacement=true,
      kube-proxy отсутствует). Проверка: `helm template monitoring
      /tmp/kube-prometheus-stack-96.8.1.tgz -n monitoring -f
      k8s/monitoring/kube-prometheus-stack-values.yaml | rg -c
      'KubeProxyDown|monitoring-kube-prometheus-kube-proxy'` → совпадений нет
      (пустой вывод).
- [x] 1.2 Применить values: `helm upgrade --install monitoring
      prometheus-community/kube-prometheus-stack --version 96.8.1 --namespace
      monitoring -f k8s/monitoring/kube-prometheus-stack-values.yaml --wait`.
      Проверка: `kubectl -n monitoring get prometheusrule
      monitoring-kube-prometheus-kubernetes-system-kube-proxy` → `NotFound`;
      `kubectl -n monitoring get servicemonitor
      monitoring-kube-prometheus-kube-proxy` → `NotFound`;
      `kubectl -n monitoring get cm monitoring-kube-prometheus-proxy` → `NotFound`.
- [x] 1.3 [US1] Проверить правила в Prometheus и алерты в Alertmanager.
      Проверка: `kubectl -n monitoring port-forward
      svc/monitoring-kube-prometheus-prometheus 9090:9090 &`, `curl -s
      'localhost:9090/api/v1/rules?type=alert' | jq -r
      '.data.groups[].rules[].name' | rg -x
      'KubeProxyDown|KubeProxyInstanceUnreachable'` → пустой вывод (код 1),
      при этом группы `kubernetes-system`, `node-exporter`, `alertmanager.rules`
      на месте; `curl -s
      'localhost:9093/api/v2/alerts' | jq -r '.[].labels.alertname' | rg -x
      KubeProxyDown` (port-forward Alertmanager) → пусто; новых сообщений с
      `KubeProxyDown` в Telegram нет.

## 2. Доводка

- [x] 2.1 Обновить `k8s/monitoring/README.md` (полезные параметры/диагностика:
      в кластере Cilium с `kubeProxyReplacement=true`, `kubeProxy.enabled: false`,
      правило `KubeProxyDown` отключено) и `docs/versions.md` (журнал 19.12.2026:
      отключение мониторинга kube-proxy, фактические проверки). Проверка:
      `rg -n 'kubeProxy|KubeProxyDown' k8s/monitoring/README.md docs/versions.md`
      находит записи; `openspec validate --all --strict` без ошибок.
- [x] 2.2 Проверить идемпотентность повторным `helm upgrade --install
      monitoring ... -f k8s/monitoring/kube-prometheus-stack-values.yaml` (код
      `0`, объекты kube-proxy не возвращаются). Откат (вернуть
      `kubeProxy.enabled: true` + `helm upgrade`) на живом контуре не выполнялся,
      чтобы не возвращать ложный алерт в Telegram; команда и причина
      зафиксированы в README/`design.md`. Проверка: после повторного upgrade
      `kubectl -n monitoring get prometheusrule
      monitoring-kube-prometheus-kubernetes-system-kube-proxy` → `NotFound`.

## Workflow follow-up

- Заархивировать change (`openspec archive disable-kube-proxy-alerts`) после
  закрытия Definition of Done; спека
  `openspec/specs/observability/centralized-telemetry/spec.md` обновится.
