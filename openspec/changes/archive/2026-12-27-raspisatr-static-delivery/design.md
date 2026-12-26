# Design: сжатие и кэширование статики raspisatr

## Целевая среда

- Кластер homelab: 3× Intel NUC (`nuc1`/`nuc2` — рабочие для raspisatr),
  kubeadm v1.36.8, Cilium 1.20.5 (Gateway API, LB IPAM, BGP), PSA
  `restricted`, namespace `dev-raspisatr`, Argo CD Application `raspisatr`
  (синк ручной, без prune).
- Факты на 26.12.2026 (живой кластер + `curl`):
  - `deploy/webui` — одна реплика, два контейнера: `webui` (петля
    `127.0.0.1:8091`) и sidecar `proxy`
    (`192.168.88.210:5000/library/nginx-unprivileged:1.29-alpine`, порт
    `18091` → `127.0.0.1:8091`, выставляет `X-Real-IP` из `X-Forwarded-For`
    Gateway); Service `webui:8091` → `targetPort: 18091`;
  - конфиг sidecar — ConfigMap `raspisatr-proxy`, ключ `webui.conf`
    (`k8s/raspisatr/configmaps.yaml`), смонтирован subPath'ом
    `/etc/nginx/conf.d/default.conf`; gzip в нём не настроен;
  - `/static/bulma.min.css` — 677 931 B без `Content-Encoding`
    (`Accept-Encoding: gzip, br`), `gzip -5` → 67 865 B, `gzip -9` →
    64 852 B; `/static/app.css` — 9 386 B → 3 093 B (`gzip -5`);
    `/app/login` — 1 508 B → 649 B;
  - заголовков `Cache-Control`/`ETag`/`Last-Modified` нет ни на одном
    ответе;
  - TLS-листенер Cilium не анонсирует ALPN `h2` (`openssl s_client -alpn
    h2,http/1.1` → `No ALPN negotiated`) — известное ограничение,
    зафиксировано в `k8s/cilium/README.md` («TLS-листенер Cilium не
    анонсирует ALPN `h2`») и `k8s/gateway-api/README.md`.

## Пины и поставка (закрытый контур)

- Новых образов и тегов нет: `nginx-unprivileged:1.29-alpine` (пин по
  дайджесту в `k8s/raspisatr/kustomization.yaml`) уже развёрнут, модуль
  `ngx_http_gzip_module` в стандартной сборке nginx включён — ничего не
  доустанавливается.
- Изменение конфигурации — ConfigMap в git (Argo CD), закрытый контур не
  нарушается.

## Решения

### D-1. gzip на sidecar-nginx `webui`

В `webui.conf` (server-блок, уровень `server`):

```
gzip on;
gzip_vary on;
gzip_comp_level 5;
gzip_min_length 1024;
gzip_proxied any;
gzip_types text/css text/plain text/xml application/javascript application/json image/svg+xml;
```

- `gzip_types` без `text/html`: nginx сжимает `text/html` всегда и на
  дубль в списке ругается warning'ом.
- `gzip_comp_level 5`: по замерам на живом `bulma.min.css` level 1 даёт
  87 285 B, level 5 — 67 865 B, level 9 — 64 852 B; разница 5→9 — 4 %
  ценой в разы большего CPU на 300m-лимите контейнера, поэтому 5.
- `gzip_proxied any`: ответы приходят через `proxy_pass`; без этого
  nginx не сжимает ответы на запросы с `Via` (прокси-клиенты, корпоративные
  прокси).
- `gzip_min_length 1024`: документ 1 508 B и `app.css` 9 386 B сжимаются,
  мелочь вроде `/healthz` — нет.
- `gzip_vary on`: добавляет `Vary: Accept-Encoding`, чтобы промежуточные
  кэши не отдавали gzip-версию клиенту без поддержки.

*Почему не brotli:* в образе `nginx-unprivileged:1.29-alpine` нет модуля
`ngx_brotli`; brotli дал бы 36 338 B против 67 865 B, но требует другого
образа (пин + закрытый контур + пересборка) — отдельным решением, если
понадобится. 10× выигрыша уже даёт gzip.

*Почему не сжатие на Gateway:* в Gateway API (Cilium) нет фильтра сжатия;
пришлось бы писать `CiliumEnvoyConfig` с `compression` на весь
`public-gateway` (затрагивает `sso` и `grafana`) — шире и рискованнее, чем
правка конфига sidecar, который и так стоит на пути `/app*`, `/static*`,
`/calendar/*`.

*Почему не в приложении:* код `webui` — в репозитории `raspisatr`; sidecar
всё равно остаётся до app-change (D-4 варианта A change
`remove-raspisatr-sidecar-proxy`). При снятии sidecar сжатие переезжает в
`webui` (или в pre-compressed ассеты) — это отдельный change в `raspisatr`,
здесь он вне области.

### D-2. Кэш-заголовок для `/static/`

Отдельный `location /static/` с тем же `proxy_pass`/заголовками, что и
`location /` (включая `X-Real-IP`, `X-Forwarded-Proto`,
`proxy_http_version 1.1`), плюс

```
add_header Cache-Control "public, max-age=3600";
```

- 3600 с, а не сутки/год: имена файлов (`bulma.min.css`, `app.css`) не
  содержат хеша содержимого, и долгий TTL после обновления `raspisatr`
  отдавал бы старый CSS. Час покрывает повторные заходы в течение сессии
  и не мешает обновлению. `immutable`/`max-age=31536000` — после
  появления хешей в именах ассетов в `raspisatr` (вне области).
- ETag не добавляем: nginx не генерирует его для проксируемых ответов, а
  `webui` его не отдаёт; для этого change достаточно `Cache-Control`.
- `location /static/` не пересекается с `/healthz` (проба sidecar'а идёт
  на `/healthz` → `location /`) и с `/app*`/`/calendar/*`.
- Динамические ответы (`/app*`, `/calendar/*`) остаются без кэш-заголовков
  — как сейчас.

### D-3. Применение: ConfigMap + перезапуск `webui`

nginx читает конфиг один раз при старте и ConfigMap не перечитывает;
изменение ConfigMap не меняет pod template, поэтому одного
`kubectl apply` недостаточно. Порядок:

1. `kustomize build k8s/raspisatr | kubectl apply -f -` (или
   `argocd app sync raspisatr`, без prune) — обновляет ConfigMap
   `raspisatr-proxy`;
2. `kubectl -n dev-raspisatr rollout restart deploy/webui` и
   `kubectl -n dev-raspisatr rollout status deploy/webui`;
3. проверки из спеки (gzip, `Vary`, `Cache-Control`, `/healthz`,
   `200` на `/app/login`, периметр).

Перерыв входа в панель — время переката одной реплики (~5–10 с); сессии
и данные не затрагиваются. Автоматический рестарт пода при изменении
ConfigMap (checksum-аннотация) в этом change не вводится — в репозитории
такого механизма нет, остальные ConfigMap'ы обновляются так же.

## Порядок применения и откат

Порядок (после PR в `main`): см. D-3.

Откат:

1. `git revert` коммита change → `kustomize build k8s/raspisatr |
   kubectl apply -f -` (возвращает `webui.conf` без gzip и без
   `location /static/`);
2. `kubectl -n dev-raspisatr rollout restart deploy/webui` (nginx
   перечитает старый конфиг);
3. Остаётся: ничего — ConfigMap, Service, Deployment, PVC, Secret не
   меняются по составу; поведение возвращается к состоянию до change
   (678 КБ несжатого CSS).

## Риски

- **Кэш 1 час на нефingerprint-ассеты**: после обновления `raspisatr`
  клиент до часа может видеть старый `app.css`. Приемлемо: TTL выбран
  коротким, обновления dev-стенда редки; при появлении хешей в именах —
  поднять до `immutable`.
- **gzip и CPU**: level 5 на 300m-лимите sidecar'а; статика маленькая и
  кэшируется браузером, профиль нагрузки — единичные запросы. Нагрузка
  пренебрежимо мала.
- **Двойное сжатие**: если `webui` когда-нибудь начнёт отдавать
  `Content-Encoding: gzip`, nginx не сжимает повторно (пропускает уже
  сжатые ответы) — конфликта не будет.
- **Пробы и периметр**: `location /static/` не меняет источники и порты;
  `CiliumNetworkPolicy raspisatr-webui` (только `ingress` + `host`) не
  затрагивается.
- **Перекат одной реплики `webui`**: кратковременный перерыв входа в
  панель (~5–10 с), данные/сессии не затрагиваются; `api`,
  `dialog-service`, CNPG, Valkey не перекатываются.
- **Кворум etcd/топология, TopoLVM, ёмкость `nuc3`**: не затрагиваются.

## Проверка принципов проекта

| Гейт `.clinerules/SDD.md` | Статус |
| --- | --- |
| Spec-First: change с proposal/design/specs/tasks до кода | да, артефакты этого change |
| Воспроизводимость и пины: новых образов/версий нет, nginx уже с пином по дайджесту | да |
| Идемпотентность и обратимость: `kubectl apply` + `rollout restart`, откат в разделе выше | да |
| Проверяемость: каждый сценарий спеки — команда с ожидаемым выводом | да |
| Документация на русском, без секретов | да |
| IP-план: новых подсетей/адресов/портов нет | да |
| Топология: одновременного простоя двух нод нет (перекат одного пода `webui`) | да |
| Хранилище: TopoLVM не затрагивается | да |
| Закрытый контур: новых внешних образов нет | да |
| Учёт сложности: правка одного ConfigMap + перезапуск одного Deployment | да |
