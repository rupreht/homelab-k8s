# Tasks: исправление forwarding на `eno1`

## Фаза 0 — Подготовка

- [x] 0.1 Изменение `fix-private-network-forwarding` создано; `openspec validate fix-private-network-forwarding --strict` → `valid` (US1)

## Фаза 1 — Исправление

- [x] 1.1 В `images/onprem/private-net-setup.sh` заменить `IPv4Forwarding=no`/`IPv6Forwarding=no` на `IPv4Forwarding=yes`, проверять `forwarding=1` (ошибка при ином значении), обновить комментарии; `bash -n images/onprem/private-net-setup.sh` → без ошибок (US1)
- [x] 1.2 На `nuc1`–`nuc3` установить обновлённый `nuc-private-net` и выполнить `sudo nuc-private-net`; проверить на всех нодах: `cat /proc/sys/net/ipv4/conf/eno1/forwarding` → `1`, `ip -br addr show eno1` → `10.10.200.11–13/24`, `ip route show default` → только Wi-Fi, `Cluster health` → `3/3`, BGP `established` (US1)
- [x] 1.3 Проверить восстановление metrics-server: `kubectl top nodes` → метрики `nuc1`/`nuc2`/`nuc3` без `<unknown>`; в логах metrics-server нет новых `Failed to scrape node` за последние 2 минуты; из пода на `nuc1` `nc -w 3 -z 10.10.200.12 10250` и `nc -w 3 -z 10.10.200.13 10250` → код `0`; `curl` LB-IP `.210/.211/.212` и VIP `.2:6443/livez` → ОК (US1)

## Фаза 2 — Доводка

- [x] 2.1 Обновить `k8s/private-network/README.md` (схема, prerequisites, конфиг networkd, проверка, диагностика), `docs/plan.md` (упоминания `IPv4Forwarding=no` убрать/заменить), `docs/versions.md` (запись 2026-12-20 о причине и исправлении), `images/onprem/README.md` и `images/onprem/late-command.sh` (комментарий) (US1)
- [x] 2.2 `openspec validate fix-private-network-forwarding --strict` и `openspec validate --all --strict` → чисто; `git diff --check` пуст; `openspec archive fix-private-network-forwarding --yes`; коммит в ветке `feat/private-cluster-network` (US1)
