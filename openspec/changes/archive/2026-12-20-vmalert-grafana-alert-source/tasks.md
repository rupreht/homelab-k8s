# Tasks

## 1. Подготовка и фиксация исходного состояния

- [x] 1.1 Зафиксировать текущее значение `generatorURL` активных алертов:
  `curl -sk https://alertmanager.homelab.lan/api/v2/alerts | jq -r '.[].generatorURL' | sort -u`
  → все URL вида `http://vmalert-ruler-<hash>:8080/vmalert/alert?...`
  (трассировка: D1). **Выполнено**: все `generatorURL` — `http://vmalert-ruler-7cf569cd4b-{6wltw,vz668}:8080/vmalert/alert?...`.
- [x] 1.2 Подтвердить `uid` датасорса Grafana для метрик:
  `kubectl -n monitoring get cm monitoring-kube-prometheus-grafana-datasource -o jsonpath='{.data.datasource\.yaml}' | rg 'uid:|url:'`
  → `uid: prometheus`, `url: http://vmselect-metrics.monitoring.svc:8481/select/0/prometheus`
  (трассировка: D1). **Выполнено**: `uid: prometheus` → `vmselect-metrics:8481/select/0/prometheus`.
- [x] 1.3 Подтвердить аргументы и статус подов vmalert до изменения:
  `kubectl -n monitoring get pod -l app.kubernetes.io/name=vmalert -o wide` →
  2 пода `Running 2/2` на `nuc1`/`nuc2`; в аргументах нет `-external.url` и
  `-external.alert.source` (трассировка: D3). **Выполнено**: 2 пода `Running 2/2` (`nuc1`, `nuc2`), флагов `external.*` в args нет.

## 2. Реализация в репозитории

- [x] 2.1 Добавить в `VMAlert ruler` (`k8s/monitoring/victoriametrics.yaml`)
  `spec.extraArgs`: `external.url: https://grafana.homelab.lan` и
  `external.alert.source` с шаблоном Grafana Explore из design.md (D1), с
  комментарием-пояснением, почему ссылка ведёт в Grafana Explore, а не на
  локальный vmalert; проверить `kubectl apply --dry-run=client -f
  k8s/monitoring/victoriametrics.yaml` без ошибок.
  **Выполнено**: `spec.extraArgs` добавлены; `--dry-run=client` — `vmalert... configured (dry run)`, без ошибок.
- [x] 2.2 Обновить `k8s/monitoring/README.md`: в описании
  `victoriametrics.yaml` и в схеме/разделе проверки отразить, что ссылка
  «Source» алертов (`generatorURL`) ведёт в Grafana Explore
  (`https://grafana.homelab.lan/explore?...`) через `VMAlert.spec.extraArgs`,
  и добавить команды проверки с ожидаемым выводом (спека «Ссылка Source алертов
  ведёт в Grafana»).
  **Выполнено**: обновлены таблица файлов, схема, блок «Проверка» (команды и ожидаемый вывод) и «Полезные параметры» (строка «Ссылка Source алертов»).
- [x] 2.3 Обновить `docs/versions.md`: в шапке («Дата последней проверки») и в
  разделе 4 «Журнал проверок» добавить запись о change
  `vmalert-grafana-alert-source` (новых пинов нет; используются vmalert
  v1.158.0, Grafana 13.4.0, datasource `prometheus`; команды и результаты
  проверки; откат).
  **Выполнено**: шапка и запись «2026-12-20 — Ссылка Source алертов в Grafana Explore» в журнале.

## 3. Применение на кластере и проверка

- [x] 3.1 Применить манифест: `kubectl apply -f k8s/monitoring/victoriametrics.yaml`
  → `vmalert.ruler ... configured`; дождаться перевыката:
  `kubectl -n monitoring rollout status deploy/vmalert-ruler --timeout=180s` →
  2/2 пода `Running` с новым ReplicaSet (трассировка: D3).
  **Выполнено**: `vmalert ... configured`, rollout успешен; поды `vmalert-ruler-758f459bf8-lkhkf` (nuc1) и `-wdwqd` (nuc2) — `Running 2/2`.
- [x] 3.2 Проверить `VMAlert` и аргументы подов:
  `kubectl -n monitoring get vmalert ruler -o jsonpath='{.spec.extraArgs}'` →
  содержит `external.url` и `external.alert.source`; в аргументах подов
  `-external.url=https://grafana.homelab.lan` и `-external.alert.source=explore?left=...`
  (спека «VMAlert настроен на внешний URL Grafana»).
  **Выполнено**: `extraArgs` и args обоих подов содержат `-external.url=https://grafana.homelab.lan` и шаблон `-external.alert.source=explore?left=...`.
- [x] 3.3 Проверить `generatorURL` активных алертов:
  `curl -sk https://alertmanager.homelab.lan/api/v2/alerts | jq -r '.[].generatorURL' | sort -u`
  → все значения начинаются с `https://grafana.homelab.lan/explore?`, содержат
  `prometheus` и не содержат `vmalert-ruler`/`:8080/vmalert/alert`
  (спека «generatorURL алертов указывает на Grafana Explore»).
  **Выполнено**: все 12 активных алертов — `https://grafana.homelab.lan/explore?left={"datasource":"prometheus",...}`; совпадений `vmalert-ruler|:8080/vmalert/alert` — `0`.
- [x] 3.4 Проверить доступность Grafana Explore из LAN:
  `curl -sk -o /dev/null -w '%{http_code}\n' --resolve grafana.homelab.lan:443:192.168.88.212 'https://grafana.homelab.lan/explore?orgId=1'`
  → `302` (на `/login`) или `200`, не `404`; при необходимости открыть ссылку
  «Source» из UI `https://alertmanager.homelab.lan` в браузере и убедиться, что
  открывается Explore с выражением алерта и корректным диапазоном времени
  (риск `left=` в Grafana 13.4 — см. design.md; при несовместимости заменить
  шаблон на `panes`/`schemaVersion=1`).
  **Выполнено**: `302 https://grafana.homelab.lan/login?redirectTo=%2Fexplore%3ForgId%3D1` (не `404`).
- [x] 3.5 Проверить, что доставка алертов не изменилась:
  `kubectl -n monitoring logs -l app.kubernetes.io/name=alertmanager --since=10m | rg -c 'Notify success'`
  → ошибок отправки нет; `curl -sk https://alertmanager.homelab.lan/api/v2/alerts | jq 'length'`
  → алерты на месте; `kubectl -n monitoring get pod -l app.kubernetes.io/name=alertmanager`
  → 2 пода `Running` без перезапуска (трассировка: Impact proposal).
  **Выполнено**: в логах Alertmanager ошибок `error|failed` за 15m нет; `/api/v2/alerts` — 12 алертов; оба пода Alertmanager `Running 2/2`, `RESTARTS 0`, не перезапускались.
- [x] 3.6 Проверить идемпотентность: повторный
  `kubectl apply -f k8s/monitoring/victoriametrics.yaml` → `unchanged`; новые
  поды vmalert не создаются (`kubectl -n monitoring get pod -l app.kubernetes.io/name=vmalert`
  — тот же ReplicaSet). Зафиксировать откат: удалить `external.url` и
  `external.alert.source` из `VMAlert.spec.extraArgs` и применить манифест.
  **Выполнено**: повторный apply — `vmalert ... unchanged`; поды те же (`758f459bf8-*`).

## 4. Завершение

- [x] 4.1 Проверить `openspec validate vmalert-grafana-alert-source --strict`
  → без ошибок и предупреждений.
  **Выполнено**: `Change 'vmalert-grafana-alert-source' is valid`.
- [x] 4.2 Закоммитить изменения в ветке `feat/vmalert-grafana-alert-source`
  (манифест, README, docs/versions.md, артефакты change) и оставить change
  активным до ревью/архивации.
  **Выполнено**: коммит в ветке `feat/vmalert-grafana-alert-source` (change не архивирован).
