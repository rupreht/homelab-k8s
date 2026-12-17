# Design: публикация Kubernetes API (VIP `192.168.88.2:6443`) на `kube.homelab.rupreht.ru`

## Целевая среда

- **MikroTik RouterOS 7.25.3** (фактическая прошивка, проверено
  `/system/resource/print` 17.12.2026; в `docs/versions.md` был пин 7.21.1 —
  обновляется в этом change до 7.25.3), WAN-интерфейс `ether1`, WAN-IP
  `92.54.127.201` (placeholder `<WAN-IP>`, в git не коммитим в скриптах —
  заполняется в локальной копии перед `/import`).
- **Кластер**: 3× Intel NUC (Debian 13.8), kubeadm/kubelet **v1.36.7** (пин
  репозитория v1.36.8 — апгрейд вне области), Cilium 1.20.5, kube-vip v1.3.2.
  VIP API `192.168.88.2:6443` держит лидер Lease `kube-system/plndr-cp-lock`
  (на 17.12.2026 — `nuc2`).
- **API-сервер**: structured authentication (`--authentication-config`),
  аудит `Metadata` (`k8s/access/audit-policy.yaml`, `/healthz|/livez|/readyz` —
  `None`), `--anonymous-auth` не задан (по умолчанию включён; аноним имеет
  только `system:public-info-viewer`, `/api` → `403`).
- **DNS**: зона `rupreht.ru` в Cloudflare; A-запись `sso.homelab.rupreht.ru` →
  `92.54.127.201` уже есть (DNS only), `kube.homelab.rupreht.ru` отсутствует.

## Пины и поставка

| Компонент | Пин / значение | Источник |
| --- | --- | --- |
| MikroTik RouterOS | 7.25.3 | `/system/resource/print` на роутере, 17.12.2026 (в `docs/versions.md` обновляется с 7.21.1) |
| kubeadm / kube-apiserver | v1.36.7 (факт на нодах) | `kubeadm version -o short` на нодах |
| kube-vip | v1.3.2 | `k8s/kube-vip/kube-vip.yaml` |
| kubectl (клиент) | v1.36.x (совместим с 1.36 apiserver) | `docs/versions.md` |

Новых образов, Helm-чартов, пакетов и подов нет — на ноды ничего не ставится,
путь поставки закрытого контура не затрагивается. Изменения: один `.rsc` на
MikroTik, одна DNS-запись, `apiServer.certSANs` в `kube-system/kubeadm-config`
и перевыпуск существующих сертификатов apiserver (`kubeadm certs renew
apiserver`, локальный CA в `/etc/kubernetes/pki`).

## Сетевые требования

| Параметр | Значение |
| --- | --- |
| Публичный hostname | `kube.homelab.rupreht.ru` (A → `<WAN-IP>` = `92.54.127.201`, Cloudflare **DNS only**) |
| Публичный порт | TCP **6443** (не 443) |
| dst-nat на MikroTik | `<WAN-IP>:6443 → 192.168.88.2:6443` |
| forward | `chain=forward in-interface=ether1 protocol=tcp dst-address=192.168.88.2 dst-port=6443 action=accept` |
| TLS | терминирует kube-apiserver (SAN `kube.homelab.rupreht.ru`), CA кластера (`certificate-authority-data` из `admin.conf`) |
| Аутентификация | без изменений: клиентские сертификаты CA, OIDC-токены Keycloak (для внешнего клиента — клиентский сертификат) |

Поток:

```
внешний клиент ──▶ https://kube.homelab.rupreht.ru:6443
                       │ DNS A → 92.54.127.201 (Cloudflare, DNS only)
                       ▼
                 MikroTik WAN:6443
                       │ dst-nat → 192.168.88.2:6443 + forward accept (mikrotik/kube-api-public-ingress.rsc)
                       ▼
                 VIP 192.168.88.2:6443 (kube-vip, лидер Lease plndr-cp-lock)
                       │ ARP: VIP висит на лидере (nuc1/nuc2/nuc3)
                       ▼
                 kube-apiserver (TLS: SAN kube.homelab.rupreht.ru; аутентификация + аудит Metadata)
```

## Решения

- **D1. Порт 6443, а не 443.** Порт 443 на WAN уже занят dst-nat'ом в публичный
  Cilium Gateway (`mikrotik/public-ingress.rsc`, `.220:443`), а RouterOS не умеет
  маршрутизацию по SNI. Публикация API отдельным портом 6443 не конфликтует с
  Gateway и не требует TLS-passthrough/TLSRoute (поддержка в Cilium 1.20.5 не
  проверялась). Клиент указывает порт в kubeconfig: `server:
  https://kube.homelab.rupreht.ru:6443`.
- **D2. NAT на VIP, а не на адрес ноды.** Правило указывает на `192.168.88.2`,
  поэтому failover kube-vip (ARP + Lease) продолжает работать без правки NAT;
  MikroTik выучивает MAC лидера по ARP (как и для LAN).
- **D3. SAN через `apiServer.certSANs` + перегенерация сертификата по одной ноде.**
  Сертификат kube-apiserver до change: `DNS:kubernetes, DNS:kubernetes.default,
  DNS:kubernetes.default.svc, DNS:kubernetes.default.svc.cluster.local,
  DNS:<нода>, IP:10.96.0.1, IP:192.168.88.<нода>, IP:192.168.88.2` — публичного
  имени нет. В `kubeadm-config` (`ClusterConfiguration.apiServer.certSANs`)
  добавляется `kube.homelab.rupreht.ru` (чтобы SAN был зафиксирован в источнике
  истины для новых нод); затем на каждой ноде сертификат перегенерируется
  `kubeadm init phase certs apiserver --config <файл>` с `certSANs` =
  `[kube.homelab.rupreht.ru, <имя ноды>, <IP ноды>]` (прежние SAN каждой ноды
  сохраняются) + рестарт kube-apiserver (static pod поднимает kubelet). Порядок:
  standby-ноды, лидер VIP — последним; после каждой ноды
  `curl -k https://<нода>:6443/readyz` → `ok` и `kubectl get nodes` → 3 `Ready`.
  **Факт:** `kubeadm certs renew apiserver` (даже с `--config`) НЕ добавляет SAN
  из конфига — берёт атрибуты из существующего сертификата («SANs will be based
  on the existing file/certificates»), а `init phase certs` с существующим
  файлом ничего не делает («Using existing apiserver certificate and key on
  disk») — поэтому файл `apiserver.{crt,key}` удаляется перед перегенерацией,
  бэкап — в `/tmp`. **Факт:** живой `kubeadm-config` хранил `apiServer.extraArgs`
  в map-формате, который kubeadm v1.36.7 отклоняет (`cannot unmarshal object into
  Go struct field ... extraArgs of type []v1beta4.Arg`) — при правке ConfigMap
  `extraArgs` приведены к списку `- name: ... value: ...` (иначе ни `--config`,
  ни будущий `kubeadm upgrade` не работают). Альтернатива `tls-server-name:
  192.168.88.2` в kubeconfig отклонена: внешние клиенты (helm, client-go) не
  должны знать про IP VIP.
- **D4. Анонимный доступ не меняем.** `/api` анониму → `403`; public-info-viewer
  отдаёт `/version`, `/healthz` — приемлемо для публичного API и не даёт данных
  кластера. `--anonymous-auth=false` потребовал бы рестарта apiserver и проверки
  liveness-проб; вне области.
- **D5. Источники из WAN — весь интернет (allowlist не задан).** Оператор
  подтвердил рекомендацию без allowlist; сужение — добавление `src-address`/
  `src-address-list` в правила NAT/filter (порядок описан в README).
- **D6. DNS-запись создаёт агент** через scoped Cloudflare API token из Secret
  `cert-manager/cloudflare-api-token` (тот же, что использует cert-manager
  DNS-01; право `Zone → DNS → Edit`, зона `rupreht.ru`); токен в git и в
  README не попадает, в README — команда с placeholder.

## Порядок применения

1. **DNS**: A `kube.homelab.rupreht.ru` → `92.54.127.201`, `proxied=false`
   (DNS only). Проверка: `dig +short kube.homelab.rupreht.ru` →
   `92.54.127.201`.
2. **certSAN в `kubeadm-config`**: в `data.ClusterConfiguration` →
   `apiServer.certSANs: [kube.homelab.rupreht.ru]` (и `apiServer.extraArgs` —
   в формате списка `name`/`value`, см. D3). Проверка: `kubectl -n kube-system
   get cm kubeadm-config -o jsonpath='{.data.ClusterConfiguration}' | grep -c
   kube.homelab.rupreht.ru` → `1`.
3. **Перегенерация сертификата apiserver по одной ноде**:
   - определить лидера VIP (`kubectl -n kube-system get lease plndr-cp-lock
     -o jsonpath='{.spec.holderIdentity}'`), порядок: две standby-ноды (`nuc1` →
     `nuc3`), лидер (`nuc2`) последним;
   - на ноде: бэкап `/etc/kubernetes/pki/apiserver.{crt,key}` в `/tmp`, файл
     `ClusterConfiguration` с `certSANs: [kube.homelab.rupreht.ru, <нода>,
     <IP ноды>]` → `/tmp/kubeadm-certsans-<нода>.yaml`; удалить `apiserver.{crt,key}`,
     `sudo kubeadm init phase certs apiserver --config /tmp/kubeadm-certsans-<нода>.yaml`,
     проверка SAN нового `apiserver.crt` через `openssl x509 -noout -ext
     subjectAltName` (должен быть `DNS:kube.homelab.rupreht.ru` и прежние SAN);
   - рестарт kube-apiserver на этой ноде (остановить контейнер через `crictl
     stop`, kubelet перезапустит static pod);
   - проверка: `curl -k https://<нода>:6443/readyz` → `ok`, `kubectl get nodes`
     → 3 `Ready`, `curl -k https://192.168.88.2:6443/livez` → `ok`; только потом
     следующая нода.
4. **MikroTik**: заполнить `wanIp` в локальной копии
   `mikrotik/kube-api-public-ingress.rsc`, `scp` + `/import file=...`.
   Проверка: `/ip/firewall/nat/print detail where comment~"kube api"`,
   `/ip/firewall/filter/print where comment~"kube api"`, повторный импорт →
   `already present`.
5. **Проверки** (см. README `k8s/kube-api-public-ingress/README.md`): внешний
   `curl https://kube.homelab.rupreht.ru:6443/livez` → `200 ok` с валидным TLS;
   `kubectl` по внешнему kubeconfig → 3 ноды `Ready`; анонимный `/api` → `403`
   (учитывая, что `403` отдаётся и с LAN — проверяется hostname/TLS-путь);
   аудит; LAN-доступ `192.168.88.2:6443` и `sso.homelab.lan` не изменились;
   `6443` не открыт на адресах нод/других портах WAN.

Порядок безопасен: DNS и сертификат готовятся до открытия порта, поэтому
внешний клиент ни в какой момент не попадает на сертификат без SAN; рестарт
apiserver — по одной ноде (etcd не трогаем, кворум 2/3 сохраняется).

## Откат

1. **MikroTik (закрывает доступ сразу)**:
   ```
   /ip firewall nat remove [find comment="kube api 6443 -> vip .2"]
   /ip firewall filter remove [find comment="kube api forward 6443"]
   ```
   Проверка: `curl -m 5 -o /dev/null https://kube.homelab.rupreht.ru:6443/` →
   timeout.
2. **DNS**: удалить A-запись `kube.homelab.rupreht.ru`.
3. **Сертификат/kubeadm-config**: `certSANs` можно оставить (безвредно: SAN
   только расширяет сертификат) либо убрать из `kubeadm-config` и перевыпустить
   сертификаты тем же порядком. Бэкапы `apiserver.crt/key` — в `/tmp` на нодах
   (до перезагрузки).
4. **Что остаётся после отката**: `certSANs` и SAN в сертификатах (если не
   откатывали шаг 3), история change/спеки в git, запись в `docs/plan.md`
   (обновляется отдельно). Новых объектов в кластере (PV, Secret, поды,
   маршруты) нет; LAN-доступ к API и `sso.homelab.lan` не затрагивались.

Откат проверяется в задачах (снять правила → убедиться, что доступ пропал →
повторный `/import` возвращает доступ).

## Риски

1. **Публичная поверхность API-сервера.** Анонимный доступ ограничен
   `system:public-info-viewer` (`/version`, `/healthz`), прикладные запросы без
   токена/сертификата → `403`; аудит `Metadata` включён на всех нодах. Остаточный
   риск: сканирование и DoS/брутфорс по 6443 — митигация: allowlist источников
   (`src-address-list` в MikroTik, порядок в README) и rate-limit на роутере по
   решению оператора.
2. **Рестарт apiserver при перевыпуске сертификата.** Выполняется по одной ноде;
   etcd не перезапускается; при потере ноды в этот момент кворум 2/3 сохраняется
   (вторая нода не выводится). Риск потери доступа к VIP на время — секунды
   (VIP на лидере, лидер перевыпускается последним).
3. **Механизм перегенерации сертификата.** `kubeadm certs renew` не применяет
   `certSANs` из конфига, а `init phase certs` не перезаписывает существующий
   файл — поэтому файл удаляется перед генерацией, SAN проверяются
   `openssl x509` до рестарта, бэкапы — в `/tmp` (на `nuc3` перегенерация
   выполнена без бэкапа — SAN проверены до рестарта, сертификат подписан тем
   же CA). При расхождении SAN — старая нода остаётся с прежним сертификатом,
   если не удалять файл без проверки.
4. **Wi-Fi и etcd (существующий риск).** Перевыпуск сертификатов не меняет
   etcd/сеть; topology-риск не усиливается.
5. **Дефект kube-vip на `nuc3` (`vip_interface=wlp0s20f3` вместо `wlo1`).** Не
   исправляется в этом change; публикация NAT'ом на VIP от него не зависит, но
   failover VIP на `nuc3` по-прежнему не сработает — отдельная задача из
   `k8s/kube-vip/README.md` (шаг 6).
6. **TopoLVM и ёмкость `nuc3`** — не затрагиваются: поды/тома не создаются.
7. **OIDC из интернета.** Issuer в `authentication-config.yaml` — LAN-hostname
   `https://sso.homelab.lan/realms/homelab`; внешний пользователь с
   `kubelogin` не сможет пройти discovery. В этом change внешний доступ
   проверяется клиентским сертификатом CA (break-glass), публичный OIDC-issuer —
   отдельный change.
8. **DNS-запись через Cloudflare.** Используется существующий scoped-токен из
   Secret `cert-manager/cloudflare-api-token`; ошибка/удаление записи не влияет
   на сертификат `sso.homelab.rupreht.ru` (другой hostname).
9. **RouterOS `.rsc` и комментарии.** Комментарий `#` только отдельной строкой,
   иначе `/import` падает (`expected end of command`) — проверено в
   `mikrotik/README.md`.

## Проверка принципов проекта

| Гейт / принцип | Состояние |
| --- | --- |
| Spec-First | change создан до кода; дельта-спеки `network/kube-api-public-ingress` и `network/public-ingress`, `openspec validate --strict` |
| Воспроизводимость и пины | новых версий/образов нет; RouterOS 7.25.3 зафиксирован в `docs/versions.md` (обновление с 7.21.1), kubeadm v1.36.7 — факт на нодах |
| Идемпотентность и обратимость | `.rsc` create-if-missing; повторный импорт → `already present`; правка `kubeadm-config` идемпотентна; откат описан и проверяется в tasks |
| Проверяемость | каждый Scenario спеки — команда + ожидаемый вывод; факты фиксируются в README |
| Документация на русском, без секретов | README `k8s/kube-api-public-ingress/README.md`; WAN-IP/токены/ключи — placeholders, kubeconfig-секреты не в git |
| IP-план | новых подсетей/адресов нет: используется существующий VIP `192.168.88.2` и WAN-IP MikroTik; `docs/plan.md` дополняется описанием публикации |
| Закрытый контур | на ноды ничего не устанавливается — нарушений нет |
| Топология (etcd 2/3) | apiserver перезапускается по одной ноде, etcd не трогаем |
| TopoLVM / ёмкость `nuc3` | поды, тома и ресурсы не создаются |

Нарушений нет.

## Открытые вопросы

Нет: оператор 17.12.2026 подтвердил рекомендации — порт 6443, перевыпуск SAN
сертификата по одной ноде, DNS-запись создаёт агент, allowlist источников не
задаётся (порт открыт всему интернету).
