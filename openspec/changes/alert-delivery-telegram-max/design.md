# Design

## Context

См. `proposal.md` («Why»). Текущее состояние и ограничения, определяющие решение
(проверено 19.12.2026):

- Alertmanager `v0.35.1-distroless` (kube-prometheus-stack 96.8.1), 1 реплика на
  `nuc1`, PVC 1Gi; сгенерированный конфиг — единственный receiver `null`
  (`route.receiver: null`, маршрут `Watchdog` → `null`). Чарт берёт конфиг из
  `alertmanager.config` целиком (заменяет дефолтный, а не мержит), секреты
  монтирует через `alertmanagerSpec.secrets` в `/etc/alertmanager/secrets/<имя>`.
- Из кластера и LAN DNS работает, но подсети Telegram (`149.154.0.0/16` и IPv6
  `2001:67c:4e8::/48`) блокируются провайдером: TCP 80/443 — timeout с пода и
  с LAN-хоста; `api.cloudflare.com`, `www.google.com`, `example.com` (Cloudflare)
  и `platform-api2.max.ru:443` — доступны.
- MAX Bot API (`https://platform-api2.max.ru`, docs dev.max.ru, проверено
  2026-09-21): авторизация заголовком `Authorization: <token>` (без `Bearer`),
  отправка — `POST /messages?chat_id=<id>` с JSON `{text, format}`, лимит текста
  4000 символов. TLS-цепочка `*.max.ru` → Russian Trusted Sub CA → **Russian
  Trusted Root CA** (Минцифры), которого нет в стандартных trust store; под CA
  живёт до 2027-03-06, корень — до 2032-02-27. Из кластера `POST /me` без
  токена возвращает `401` (сеть есть, TLS без CA не проверяется).
- Закрытый контур: образы — из приватного registry `192.168.88.210:5000`
  (insecure HTTP) с пином по дайджесту; секреты в git не хранятся.

## Goals / Non-Goals

**Goals:**

- Доставка всех алертов (кроме `Watchdog`) в Telegram и MAX без прямого egress
  на `api.telegram.org` и без изменений MikroTik/сети.
- Нативный для Alertmanager формат и ретраи Telegram; независимость каналов
  друг от друга.
- Секреты вне git, воспроизводимая сборка образа MAX-релея и деплой Worker.

**Non-Goals:**

- Кастомные шаблоны сообщений, интерактивные кнопки/команды ботов, ротация
  токенов.
- HA/метрики/алерты самого релея MAX (достаточно 1 реплики, ретраев Alertmanager).
- Изменение маршрутизации по severity, дежурств и silences.

## Decisions

### D1. Alertmanager: один receiver с двумя интеграциями

Receiver `alerts` содержит две интеграции:
- `telegram_configs` — native-интеграция Alertmanager, `api_url:
  https://tg-relay.rupreht.ru`, `bot_token_file` (relay-токен) и `chat_id_file`
  из Secret `alertmanager-telegram` (Alertmanager v0.35.1 поддерживает
  `chat_id_file`, см. docs/configuration.md v0.35.1);
- `webhook_configs` — `url: http://alert-max-relay.monitoring.svc.cluster.local:8080/alerts`,
  `http_config.authorization` (Bearer, `credentials_file` из Secret
  `alertmanager-max`).

Маршрут по умолчанию → `alerts`, `Watchdog` → `null`; `group_by: [namespace]`,
`group_wait: 30s`, `group_interval: 5m`, `repeat_interval: 12h` и
`inhibit_rules` — как в дефолтном конфиге чарта. Обе интеграции получают все
алерты receiver'а; `send_resolved: true`.

Почему так: Alertmanager сам форматирует и ретраит Telegram (HTML-шаблон по
умолчанию, обрезка >4096 символов), а для MAX такого интегратора нет — нужен
транслятор. Альтернативы: (а) один релей на оба канала — отвергнут, теряется
нативная Telegram-интеграция и её шаблоны; (б) MAX через Cloudflare Worker —
отвергнут: `fetch` в Workers не позволяет задать свой CA, а Russian Trusted
Root CA нет в стандартных trust store, плюс токен MAX жил бы в Cloudflare;
(в) почта/другой мессенджер — вне выбранного оператором решения.

### D2. Telegram: Cloudflare Worker `tg-relay`

Worker в зоне Cloudflare `rupreht.ru` на кастомном домене
`tg-relay.rupreht.ru` (`custom_domain: true`, TLS Cloudflare). Принимает
`POST /bot<RELAY_SECRET>/<method>`, constant-time сравнивает токен из пути со
своим `RELAY_SECRET` (иначе `403`), проксирует в
`https://api.telegram.org/bot<TG_BOT_TOKEN>/<method>`, для `sendMessage`
подменяет `chat_id` на `TG_CHAT_ID`; тело и ответ проксируются как есть.
Секреты Worker (`TG_BOT_TOKEN`, `TG_CHAT_ID`, `RELAY_SECRET`) задаются
`wrangler secret put`; `RELAY_SECRET` совпадает с `relay-token` в Secret
`alertmanager-telegram`. В Alertmanager `bot_token` — это relay-токен, реальный
токен бота в кластер не попадает; `chat_id_file` — placeholder `1` (Worker
всё равно подменяет получателя).

Почему кастомный домен, а не `*.workers.dev`: зона `rupreht.ru` уже
используется (DNS-01 cert-manager), домен на том же проксированном Cloudflare
тракте, который из кластера доступен; `workers.dev` в РФ нестабилен. Версии:
`wrangler@4.176.0` (npm, `npm view wrangler version` на 19.12.2026),
`compatibility_date = "2026-12-18"` в `wrangler.toml`.

### D3. MAX: внутрикластерный релей `alert-max-relay`

Go-сервис (только стандартная библиотека, `go 1.27`, `CGO_ENABLED=0
GOOS=linux GOARCH=amd64`), один статический бинарник. Образ — слой из бинарника
и PEM корневого CA поверх пустой базы (`crane append --oci-empty-base
--platform linux/amd64`), поэтому системных CA в образе нет: релей доверяет
только Russian Trusted Root CA через `SSL_CERT_FILE`, а обращается лишь к
`platform-api2.max.ru` (никакого отключения проверки TLS).

HTTP-контракт релея:
- `POST /alerts` — webhook Alertmanager v4 JSON; проверка
  `Authorization: Bearer <relay-token>` (constant-time), иначе `401`;
- `GET /healthz` — `200` для проб.

Формирование сообщения: статус (`FIRING`/`RESOLVED`), `alertname`, `severity`,
`namespace`, `summary`, `description`, `startsAt`/`endsAt`, `generatorURL` —
plain text (без `format`, чтобы не зависеть от markdown-подмножества MAX);
сообщение длиннее 4000 символов разбивается на несколько сообщений (каждое
≤4000) без потери статуса и `alertname` в первом. Отправка:
`POST https://platform-api2.max.ru/messages?chat_id=<MAX_CHAT_ID>` с
`Authorization: <MAX_BOT_TOKEN>`; не-2xx ответ MAX → `502` Alertmanager (он
повторяет доставку по notification log). Креды — Secret `alert-max-relay-env`
(ключи `max-bot-token`, `max-chat-id`, `relay-token`), read-only корневая ФС,
`runAsNonRoot`, `runAsUser: 65532`, `drop: ALL`.

Почему Go+stdlib: нет внешних модулей — сборка полностью офлайн, маленький
образ, Go уважает `SSL_CERT_FILE`. Альтернативы: nginx/openresty с Lua —
сложнее и тяжелее; busybox httpd — не проверяет TLS; Cloudflare Worker — см.
D1.

### D4. Файлы и размещение

- `k8s/monitoring/alert-delivery/` — новый компонент:
  `tg-relay/worker.js`, `tg-relay/wrangler.toml`, `max-relay/main.go`,
  `max-relay/go.mod`, `max-relay/build.sh`, `manifests.yaml` (ConfigMap с
  публичным PEM, Deployment/Service для `alert-max-relay`, SA),
  `russian_trusted_root_ca.pem`, `README.md` по шаблону `.clinerules/IaC.md`.
- `k8s/monitoring/kube-prometheus-stack-values.yaml` — `alertmanager.config`
  (полный конфиг с receiver `alerts`), `alertmanagerSpec.secrets:
  [alertmanager-telegram, alertmanager-max]`.
- `k8s/monitoring/README.md` — ссылка на компонент и обновлённая диагностика.
- `docs/versions.md` — пины Worker/образа; `docs/plan.md` — текущее состояние.

### D5. Сборка и поставка образа `alert-max-relay`

`max-relay/build.sh`: сборка бинарника локальным Go (`GOOS=linux GOARCH=amd64
CGO_ENABLED=0 go build -trimpath -ldflags='-s -w'`), упаковка слоя (бинарник +
PEM), `crane append --oci-empty-base --platform linux/amd64 --insecure -f
layer.tar -t 192.168.88.210:5000/monitoring/alert-max-relay:v1.0.0`, затем
`crane digest --insecure` → дайджест. В `manifests.yaml` образ указывается как
`192.168.88.210:5000/monitoring/alert-max-relay:v1.0.0@sha256:<digest>`, тот же
дайджест — в `docs/versions.md`. Команда запуска задаётся `command:
["/alert-max-relay"]` (у пустой базы нет ENTRYPOINT).

## Целевая среда

Кластер v1.36.x, 3 ноды control-plane+worker; namespace `monitoring`;
Alertmanager — на `nuc1` (без изменений PVC/ресурсов); `alert-max-relay` —
Deployment 1 реплика, `nodeSelector` `nuc2`, без PVC, requests 10m/16Mi,
limits 100m/64Mi. Сборка образа и деплой Worker — на машине оператора с
интернетом (Go 1.27.5, crane 0.22.1, node/npx); сам кластер после установки
интернета не требует (образ из приватного registry). Cloudflare Worker —
единственный внешний компонент вне контура кластера (осознанное следствие
варианта 1, см. «Учёт сложности»).

## Пины и поставка (закрытый контур)

| Компонент | Пин | Источник |
| --- | --- | --- |
| Alertmanager / kube-prometheus-stack | `v0.35.1-distroless` / чарт 96.8.1 | уже установлено, `docs/versions.md`; поддержка `telegram_configs.api_url`/`chat_id_file` — docs/configuration.md тега v0.35.1 |
| Cloudflare Worker `tg-relay` | `wrangler@4.176.0`, `compatibility_date = "2026-12-18"` | `npm view wrangler version` (19.12.2026); дата фиксируется в `wrangler.toml` |
| Релей MAX (исходник) | `go 1.27` в `go.mod`, только stdlib | `go version` на сборщике — `go1.27.5 darwin/arm64` (19.12.2026) |
| Образ `alert-max-relay` | `192.168.88.210:5000/monitoring/alert-max-relay:v1.0.0@sha256:<digest>` | дайджест после `crane append`, фиксируется в `manifests.yaml` и `docs/versions.md` |
| Инструмент сборки образа | `crane 0.22.1` | `crane version` (19.12.2026), уже упомянут в `images/README.md` |
| Russian Trusted Root CA | PEM с `gu-st.ru/content/lending/russian_trusted_root_ca_pem.crt`, SHA-256 `D2:6D:2D:02:31:B7:C3:9F:92:CC:73:85:12:BA:54:10:35:19:E4:40:5D:68:B5:BD:70:3E:97:88:CA:8E:CF:31` | skill max-messenger `references/tls-trust.md` (live openssl 2026-09-21); отпечаток сверяется `openssl x509 -fingerprint -sha256` при добавлении |
| MAX Bot API | `https://platform-api2.max.ru` | docs dev.max.ru (verified 2026-09-21); доступность из кластера проверена 19.12.2026 |

Закрытый контур: `max-relay` собирается из исходников репозитория без сети
(stdlib, без `go.sum`) и публикуется в приватный registry `192.168.88.210:5000`
(доступен из LAN, используется кластером). Worker разворачивается в Cloudflare
из исходников репозитория (`wrangler deploy`); его артефакт — внешний, но код,
конфиг и версия `wrangler`/`compatibility_date` зафиксированы в git.

## Сетевые требования

| Источник | Назначение | Протокол/порт | Назначение |
| --- | --- | --- | --- |
| Alertmanager (pod, `nuc1`) | `tg-relay.rupreht.ru` (Cloudflare) | TCP/443 HTTPS | релей Telegram Bot API |
| `alert-max-relay` (pod, `nuc2`) | `platform-api2.max.ru` (`155.212.204.0/24`) | TCP/443 HTTPS | MAX Bot API |
| Alertmanager | `alert-max-relay.monitoring.svc.cluster.local` | TCP/8080 HTTP | webhook Alertmanager |
| Машина оператора | Cloudflare API (`wrangler deploy`) | TCP/443 HTTPS | развёртывание Worker (однократно) |

Новых LB-IP, публикаций в LAN/WAN, портов MikroTik и подсетей нет; Service
`alert-max-relay` — `ClusterIP` в `10.96.0.0/12`; `tg-relay.rupreht.ru`
резолвится публичным DNS Cloudflare (как `api.cloudflare.com`, доступный из
кластера). Сетевые политики Cilium в кластере не ведутся (их нет и сейчас) —
изменений нет.

## Порядок применения и откат

Порядок (идемпотентно при повторе):

1. Создать бота MAX (business.max.ru → Чат-боты), добавить в чат, получить
   токен и `chat_id` (команды — в README компонента).
2. Создать бота Telegram (BotFather), добавить в чат дежурного, получить токен
   и `chat_id`.
3. Собрать и запушить образ `alert-max-relay` (`max-relay/build.sh`), записать
   дайджест в `manifests.yaml` и `docs/versions.md`.
4. Создать Secret'ы в `monitoring`: `alertmanager-telegram` (`relay-token`,
   `chat-id`), `alertmanager-max` (`relay-token`), `alert-max-relay-env`
   (`max-bot-token`, `max-chat-id`, `relay-token` = тот же relay-токен).
5. Применить `kubectl apply -f k8s/monitoring/alert-delivery/manifests.yaml`.
6. Задеплоить Worker: `wrangler secret put` для `TG_BOT_TOKEN`, `TG_CHAT_ID`,
   `RELAY_SECRET`; `npx wrangler@4.176.0 deploy` (создаст custom domain
   `tg-relay.rupreht.ru`).
7. Обновить `kube-prometheus-stack-values.yaml` и выполнить `helm upgrade
   --install monitoring prometheus-community/kube-prometheus-stack --version
   96.8.1 -n monitoring -f k8s/monitoring/kube-prometheus-stack-values.yaml`.
8. Проверить сценарии спеки тестовым `PrometheusRule` (firing → сообщения в
   Telegram и MAX, запись `Notify success`/метрик), удалить тестовое правило.

Откат:

1. Вернуть `alertmanager.config` и `alertmanagerSpec.secrets` к прежним values
   (receiver `null`) и выполнить `helm upgrade --install monitoring ...` —
   доставка выключается, Watchdog остаётся в `null`.
2. `kubectl -n monitoring delete -f k8s/monitoring/alert-delivery/manifests.yaml
   --ignore-not-found` и удалить Secret'ы `alertmanager-telegram`,
   `alertmanager-max`, `alert-max-relay-env` вручную.
3. У Worker: `npx wrangler@4.176.0 delete` (снимает Worker и custom domain
   `tg-relay.rupreht.ru`).
4. Остаётся после отката: образ `alert-max-relay` в приватном registry (можно
   удалить через `crane delete`), записи в `docs/versions.md` (история).

## Риски / Trade-offs

- [Telegram-канал зависит от внешнего Cloudflare Worker] → Worker минимален
  (проверка токена + прокси), код в git; MAX-канал независим; при сбое CF
  Alertmanager ретраит по notification log.
- [Russian Trusted Sub CA истекает 2027-03-06] → пиним/доверяем только
  корневой CA (до 2032-02-27), Sub CA не пиним; при смене корня — обновить PEM
  и отпечаток в README.
- [Утечка токенов] → токены только в Kubernetes Secret и CF secrets; relay-токен
  проверяется constant-time; токены не логируются; реальные значения не
  попадают в git.
- [MAX API недоступен/ошибка] → релей возвращает `502`, Alertmanager повторяет
  доставку; сообщение >4000 символов разбивается на части.
- [Кворум etcd] → ноды и control-plane не перезапускаются; меняется только под
  Alertmanager (1 реплика) и добавляется Deployment — кворум не затрагивается.
- [TopoLVM] → новых PVC нет, тонкий пул не затрагивается.
- [Ёмкость `nuc3`] → релей MAX размещён на `nuc2`, requests 10m/16Mi.
- [Ограничение закрытого контура] → образ MAX-релея в приватном registry; Worker
  разворачивается в Cloudflare — внешняя зависимость, зафиксированная
  решением D2 (см. «Учёт сложности»).

## Учёт сложности

Отступление от принципа «закрытый контур»: Cloudflare Worker `tg-relay`
разворачивается вне кластера, потому что прямой egress на Telegram заблокирован
провайдером, а вариант с релеем на Cloudflare выбран оператором. Компенсация:
код и конфиг Worker в git, версия `wrangler` и `compatibility_date`
зафиксированы, деплой идемпотентен, Worker не хранит состояние и не содержит
логики маршрутизации. Второе отступление — собственный образ `alert-max-relay`
(нет апстрим-образа для трансляции webhook Alertmanager → MAX Bot API);
компенсируется сборкой только из stdlib-исходников репозитория и пином
дайджеста в манифесте и `docs/versions.md`.

## Проверка принципов проекта

| Гейт (`.clinerules/SDD.md`) | Статус | Пояснение |
| --- | --- | --- |
| Spec-first | да | план (proposal → specs → design → tasks) до кода |
| Воспроизводимость и пины | да | таблица «Пины и поставка»: чарт, wrangler, Go, дайджест образа, CA с отпечатком; `latest` нет |
| Идемпотентность и обратимость | да | `kubectl apply`, `helm upgrade --install`, `wrangler deploy`; порядок применения и откат описаны |
| Проверяемость | да | каждый Scenario спеки — команда + ожидаемый вывод |
| Документация на русском, без секретов | да | README по шаблону, только placeholders и команды создания секретов |
| IP-план | да | новых подсетей нет: ClusterIP `10.96.0.0/12`, внешние FQDN |
| Топология / кворум etcd | да | ноды и control-plane не перезапускаются |
| Хранилище TopoLVM | да | новых PVC нет |
| Закрытый контур | с учётом сложности | образ в приватном registry; Worker — внешний (см. «Учёт сложности») |
