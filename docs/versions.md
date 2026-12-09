# Версии и совместимость — реестр пинов лаборатории

Единый источник истины по версиям: что закреплено, где именно, с чем это
совместимо и когда проверялось. Апгрейд без правки этого файла — ошибка
(правило в разделе 3, согласовано с `.clinerules`, раздел IaC: «версии
внешних зависимостей пинятся»).

Дата последней проверки: **10.12.2026**.

## 1. Пины

| Компонент | Версия в репозитории | Где закреплено | Источник |
| --- | --- | --- | --- |
| Kubernetes (control-plane) | **v1.36.8** (`1.36.8-1.1`) | [`bootstrap-nodes.md`](bootstrap-nodes.md), `images/onprem/build.sh` (`K8S_VERSION`, `K8S_DEBS`), `images/cloud/scripts/03-kubernetes.sh`, `images/common/images.list` | `pkgs.k8s.io/core:/stable:/v1.36/deb` |
| cri-tools (`crictl`) | `1.36.0-1.1` | те же файлы | тот же репозиторий |
| kubernetes-cni | `1.9.1-1.1` | `images/onprem/build.sh` | тот же репозиторий |
| containerd.io | `2.4.2-4~debian.13~trixie` | [`bootstrap-nodes.md`](bootstrap-nodes.md), `images/cloud/scripts/02-containerd.sh`, `images/onprem/build.sh` | `download.docker.com/linux/debian` (trixie) |
| Cilium | **1.20.5** (образы + чарт `cilium-1.20.5.tgz`) | [`../k8s/cilium/values.yaml`](../k8s/cilium/values.yaml), `images/onprem/build.sh`, `images/cloud/build.sh`, `images/common/images.list` | `helm.cilium.io`, `quay.io/cilium` |
| cilium-envoy | `v1.39.6-1794557904-dee711f…` (пин по digest) | `images/common/images.list` | чарт Cilium 1.20.5 |
| Gateway API (CRD) | **v1.6.3** | `images/onprem/build.sh` (`GATEWAY_API_VERSION`), [`../k8s/gateway-api/README.md`](../k8s/gateway-api/README.md) | `github.com/kubernetes-sigs/gateway-api` |
| TopoLVM | чарт **17.4.0** / app **0.43.0** | [`../k8s/storage/topolvm/values.yaml`](../k8s/storage/topolvm/values.yaml), `images/onprem/build.sh`, `images/cloud/build.sh` | `github.com/topolvm/topolvm` |
| metrics-server | чарт **3.14.0** / app **0.9.0** | [`../k8s/metrics-server/values.yaml`](../k8s/metrics-server/values.yaml) | `metrics-server/metrics-server` |
| kube-vip | **v1.3.2** | [`../k8s/kube-vip/kube-vip.yaml`](../k8s/kube-vip/kube-vip.yaml) | `ghcr.io/kube-vip` |
| registry (приватный) | `registry:2.8.3` | [`../k8s/registry/registry.yaml`](../k8s/registry/registry.yaml), `images/common/images.list` | `docker.io/library` |
| helm | `v3.22.1` (linux-amd64) | `images/onprem/build.sh` (`HELM_TGZ`), `images/cloud/build.sh` | `get.helm.sh` |
| Debian | **13.8** (trixie), amd64 | [`usb-install-debian.md`](usb-install-debian.md), `images/onprem/preseed.cfg`, `images/*/build.sh` | debian.org |
| MikroTik RouterOS | **7.21.1** | [`../mikrotik/README.md`](../mikrotik/README.md) | MikroTik |
| Spec Kit (`specify` CLI) — dev-инструмент, на ноды не ставится | **v1.4.9** (тег git) | [`sdd.md`](sdd.md) (команда запуска), `.specify/integration.json` | `github.com/github/spec-kit` |

> **Пины ≠ фактическое состояние.** Ноды пока работают на **v1.36.7**
> (см. «Текущее состояние» в [`plan.md`](plan.md)); пины описывают, что
> поставит `bootstrap-nodes.md` / `build.sh` новой ноде. Апгрейд существующего
> кластера — по [`upgrade-k8s-patch.md`](upgrade-k8s-patch.md).

Офлайн-наборы (`cache/`, `images/*/assets/offline`, ISO и Packer-образ) —
производные от пинов: `.deb` и `.tar`-образы kube-* обновлены на 1.36.8,
сами ISO/образ пересобираются `images/onprem/build.sh` и `images/cloud/build.sh`
перед следующим добавлением ноды (в git они не попадают, `.gitignore`).

## 2. Матрица совместимости

Проверено 10.12.2026.

| Компонент в репозитории | Поддерживаемые Kubernetes (upstream) | Что это значит | Источник |
| --- | --- | --- | --- |
| Cilium **1.20.5** | **1.33–1.36** (e2e-тесты) | 1.36 — верхняя граница; **1.37 не поддерживается** | [compatibility](https://docs.cilium.io/en/stable/network/kubernetes/compatibility/) |
| Cilium 1.21.0-pre.5 | 1.34–1.37 (e2e, ветка dev) | pre-release: на живом кластере не используем | [compatibility (dev)](https://docs.cilium.io/en/latest/network/kubernetes/compatibility/) |
| TopoLVM 0.43.0 (чарт 17.4.0) | 1.34–1.36 | второй ограничитель для 1.37 | release notes `v0.43.0` |
| metrics-server 0.9.0 (чарт 3.14.0) | ограничения `kubeVersion` в чарте нет; собран с зависимостями v1.36.x | 1.36.x — ок | `helm show chart` |
| Gateway API **v1.6.3** | Cilium 1.20.x поддерживает ровно v1.6.3 | v1.7.0 (29.10.2026) не ставим | [Gateway API support](https://docs.cilium.io/en/stable/network/servicemesh/gateway-api/gateway-api/) |
| kube-vip v1.3.2 | не привязан к минору k8s (client-go) | ок | [releases](https://github.com/kube-vip/kube-vip/releases) |

Ветки Kubernetes (на 10.12.2026):

| Ветка | Последний патч | End of Life |
| --- | --- | --- |
| 1.37 | 1.37.4 (08.12.2026) | 2027-10-28 |
| 1.36 | **1.36.8** (09.12.2026) | 2027-06-28 |
| 1.35 | 1.35.12 (08.12.2026) | 2027-02-28 |
| 1.34 | 1.34.13 | EOL 2026-10-27 |

## 3. Правило обновления

1. **Патч внутри ветки** (1.36.7 → 1.36.8) — в любой момент, матрицы
   совместимости не меняются: процедура в [`upgrade-k8s-patch.md`](upgrade-k8s-patch.md).
2. **Minor** (1.36 → 1.37) — только когда выполнено всё сразу:
   - вышел **GA**-релиз Cilium с e2e-поддержкой целевого минора
     (pre-release/rc не считается);
   - CSI (TopoLVM) заявляет поддержку целевого минора;
   - `kubeadm upgrade plan` не показывает ошибок совместимости.
3. **Порядок при minor**: сначала CNI/CSI (Cilium должен уметь новый минор),
   затем `kubeadm upgrade`; откат Cilium между minor-версиями не поддерживается,
   поэтому «попробовать и вернуть» — не вариант на единственном кластере.
4. **`apt-mark hold`** на `kubeadm`/`kubelet`/`kubectl`/`cri-tools` сохраняется:
   обновление только осознанно, по runbook, а не через `apt upgrade`.
5. **Патчи рантайма и вспомогательных компонентов** (containerd, kube-vip)
   — отдельным окном, не в одном заходе с k8s.
6. **Любое изменение пина** — в одном коммите с обновлением этого файла и
   соответствующего README (иначе документация расходится с манифестами).

## 4. Журнал проверок

### 2026-12-10 — «новые версии k8s и Cilium»

| Что проверяли | Результат | Решение |
| --- | --- | --- |
| Kubernetes | stable 1.37.4; ветка 1.36 → **1.36.8** (вышла 09.12.2026); 1.35.12; 1.34 — EOL 27.10.2026 | обновили пин 1.36.7 → **1.36.8** |
| Cilium | 1.20.5 — последний стабильный (1.19.11, 1.18.17 в поддержке); 1.21.0-pre.5 от 03.12.2026 — pre-release | **обновлять нечего**, 1.20.5 остаётся |
| Kubernetes 1.37 | нет GA-релиза Cilium с e2e-поддержкой 1.37 (1.21 pre-release), TopoLVM 0.43.0 заявляет потолок 1.36 | **заблокирован** (см. раздел 3) |
| Gateway API | v1.7.0 от 29.10.2026 | **не берём**: Cilium 1.20.5 поддерживает только v1.6.3 |
| containerd | 2.4.3 от 03.12.2026 (CRI/distribution/AppArmor-фиксы, без «срочных» CVE) | **отложено**: смена рантайма на живом кластере — отдельное окно |
| kube-vip | v1.3.2 от 20.11.2026 | уже последняя |
| TopoLVM | чарт 17.4.0 / app 0.43.0 от 02.12.2026 | уже последняя |
| metrics-server | чарт 3.14.0 — последний; образ 0.9.1 выпущен, чарта с ним нет | **не обновляем** (пин задаёт чарт) |

Вердикт: пины приведены к **1.36.8**, живой кластер не трогали (апгрейд —
по [`upgrade-k8s-patch.md`](upgrade-k8s-patch.md)), 1.37 — после GA Cilium 1.21.

## 5. Как проверить самому

Upstream — версии и их существование:

```bash
curl -s https://dl.k8s.io/release/stable.txt          # последний минор k8s
curl -s https://dl.k8s.io/release/stable-1.36.txt     # последний патч ветки 1.36
# 302 (редирект на CDN) = пакет есть; 404 = пина не существует
curl -fsI "https://pkgs.k8s.io/core:/stable:/v1.36/deb/amd64/kubelet_1.36.8-1.1_amd64.deb"
crane digest registry.k8s.io/kube-apiserver:v1.36.8   # тег образа существует
crane digest quay.io/cilium/cilium:v1.20.5            # сверка digest с images.list
helm repo add cilium https://helm.cilium.io/ && helm repo update
helm search repo cilium/cilium --versions | head -3   # верхняя строка — последний чарт
```

Матрицы совместимости (читать перед любым minor-апгрейдом):
[compatibility Cilium](https://docs.cilium.io/en/stable/network/kubernetes/compatibility/),
[releases TopoLVM](https://github.com/topolvm/topolvm/releases),
[releases Gateway API](https://github.com/kubernetes-sigs/gateway-api/releases),
[история релизов Kubernetes](https://kubernetes.io/releases/).

Консистентность репозитория (DoD после правок версий):

```bash
# Ожидаемо: только «было -> стало» и факты — раздел «Текущее состояние» в
# docs/plan.md, этот файл и runbook апгрейда. Пинов (build.sh, images.list,
# bootstrap-nodes.md, README компонентов) со старой версией быть не должно.
git grep -n '1\.36\.7' -- ':!cache'

# Ожидаемо: одинаковый набор тегов в трёх местах
git grep -n 'v1\.36' -- images/common/images.list images/onprem/build.sh \
  images/cloud/scripts/03-kubernetes.sh
```

Ожидаемо: список `.deb` в `images/onprem/build.sh` (`K8S_DEBS`) совпадает по
версии с `kubelet`/`kubeadm`/`kubectl` в [`bootstrap-nodes.md`](bootstrap-nodes.md),
а теги образов в `images/common/images.list` — с этими же пакетами.

