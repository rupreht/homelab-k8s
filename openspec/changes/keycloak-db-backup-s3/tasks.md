# Tasks

## 1. Пины образов (закрытый контур)

- [ ] 1.1 Пин MinIO (design D2): официальные образы недоступны (quay.io/minio/minio → 401,
      docker.io/minio/minio → not found), выбран community fork
      `docker.io/pgsty/minio:RELEASE.2026-08-04T00-00-00Z`
      (manifest list `@sha256:b6bfe7239bfc83fb90d31612d9704d86039dd714f7904b3f1ad68f211e602372`).
      Добавить пин в `images/common/images.list` и `docs/versions.md`; скопировать
      образ в приватный registry:
      `crane copy --insecure docker.io/pgsty/minio:RELEASE.2026-08-04T00-00-00Z 192.168.88.210:5000/minio/minio:RELEASE.2026-08-04T00-00-00Z`
      (без `--platform`, чтобы сохранить manifest list). Проверка:
      `grep minio images/common/images.list docs/versions.md` — тег и дайджест
      присутствуют, `latest` отсутствует;
      `crane digest --insecure 192.168.88.210:5000/minio/minio:RELEASE.2026-08-04T00-00-00Z`
      → `sha256:b6bfe7239bfc83fb90d31612d9704d86039dd714f7904b3f1ad68f211e602372`.
- [ ] 1.2 Добавить образ MinIO в `/opt/offline` (путь поставки для нод, как
      другие компоненты): `crane pull --platform linux/amd64
      docker.io/pgsty/minio:RELEASE.2026-08-04T00-00-00Z /tmp/minio.tar`; на все
      три ноды (`192.168.88.11`/`12`/`13`) положить
      `/opt/offline/images/minio-RELEASE.2026-08-04T00-00-00Z.tar` и
      импортировать `sudo ctr -n k8s.io images import ...`. Проверка:
      `ls -l /opt/offline/images/minio-RELEASE.2026-08-04T00-00-00Z.tar` и
      `sudo ctr -n k8s.io images ls -q | grep minio` на каждой ноде — tar на
      месте, образ в containerd; команда импорта описана в `k8s/backup/README.md`.

## 2. MinIO (k8s/backup/)

- [ ] 2.1 Создать `k8s/backup/minio.yaml`: Namespace `backup`; PVC `minio-data`
      (10Gi, `topolvm-thin`, RWO); Deployment `minio` (1 реплика, `strategy:
      Recreate`, `nodeSelector: kubernetes.io/hostname: nuc2`, образ
      `192.168.88.210:5000/minio/minio:RELEASE.2026-08-04T00-00-00Z@sha256:b6bfe7239bfc83fb90d31612d9704d86039dd714f7904b3f1ad68f211e602372`,
      `imagePullPolicy: IfNotPresent`, env `MINIO_ROOT_USER`/`MINIO_ROOT_PASSWORD`
      из Secret `minio-root`, том `/data`, проба `/minio/health/live`, ресурсы
      requests `50m`/`128Mi` limits `250m`/`512Mi` — под `nuc3`); Service
      `minio` (ClusterIP + LB-аннотация `lbipam.cilium.io/ips: "192.168.88.215"`,
      метка `bgp: advertise`, порты 9000/9001). Проверка:
      `kubectl apply --dry-run=client -f k8s/backup/minio.yaml` без ошибок;
      манифест идемпотентен (повторный apply не меняет состояние).
- [ ] 2.2 Применить `k8s/backup/minio.yaml` в кластер. Проверка:
      `kubectl -n backup get pods` — `1/1 Running`; `kubectl -n backup get svc
      minio -o jsonpath='{.status.loadBalancer.ingress[0].ip}'` → `192.168.88.215`;
      `curl -s -o /dev/null -w '%{http_code}' http://192.168.88.215:9000/minio/health/live`
      с рабочей машины → `200`.
- [ ] 2.3 Настроить учётные данные MinIO (root-креды) и создать секреты
      `minio-root` (ns `backup`: `MINIO_ROOT_USER`/`MINIO_ROOT_PASSWORD`) и
      `keycloak-db-backup` (ns `keycloak`: `ACCESS_KEY`/`SECRET_KEY` = root-креды
      MinIO) командами из README; создать бакет `keycloak-db` (`mc` с
      `http://192.168.88.215:9000`). В git — только placeholder. Проверка:
      `kubectl -n backup get secret minio-root` и `kubectl -n keycloak get secret
      keycloak-db-backup` существуют; `git grep -i secret.key` не находит
      реальных значений в репозитории; `mc ls local/keycloak-db` — бакет есть.

## 3. Бэкапы кластера keycloak-db

- [ ] 3.1 Добавить `spec.backup` (barmanObjectStore → MinIO endpoint
      `http://minio.backup.svc.cluster.local:9000`, `destinationPath:
      s3://keycloak-db/`, `serverName: keycloak-db`, `s3Credentials` из секрета
      `keycloak-db-backup`, `retentionPolicy: "30d"`, `schedule: "0 0 * * *"`)
      в `k8s/keycloak/db-cluster.yaml`; обновить предусловия в комментариях
      файла (секрет, бакет, зависимость от `k8s/backup`). Проверка:
      `kubectl apply --dry-run=server -f k8s/keycloak/db-cluster.yaml` без ошибок.
- [ ] 3.2 Применить и убедиться, что кластер не рестартует и бэкап запускается:
      `kubectl apply -f k8s/keycloak/db-cluster.yaml`; создать тестовый
      `Backup` (`kubectl -n keycloak create -f` с `method: barmanObjectStore`) или
      дождаться планового бэкапа. Проверка: `kubectl -n keycloak get backups` —
      объект в `phase: completed`; условие `Backup` кластера без ошибок; поды
      `keycloak-db-*` не пересоздавались (`restartCount`/`startTime` те же),
      `currentPrimary` не менялся.
- [ ] 3.3 Проверить архивирование WAL: на primary выполнить
      `SELECT pg_switch_wal();` (`kubectl exec`/`kubectl cnpg psql`), убедиться,
      что сегмент появился в бакете. Проверка: `mc ls --recursive
      local/keycloak-db` (или эквивалент) показывает WAL-объекты в
      destinationPath, в т.ч. новый сегмент.
- [ ] 3.4 Проверить наблюдаемость ошибки: временно испортить секрет
      `keycloak-db-backup` (неверный `SECRET_KEY`), создать тестовый `Backup`,
      убедиться, что статус отражает неуспех (`phase: failed`/условие с
      ошибкой), затем восстановить секрет и создать новый `Backup`. Проверка:
      `kubectl -n keycloak get backups` показывает ошибку, после восстановления
      конфигурации бэкап снова `completed`; БД продолжает работать.

## 4. Документация (Definition of Done)

- [ ] 4.1 Создать `k8s/backup/README.md` по шаблону .clinerules/IaC.md (Файлы,
      Предварительные требования, Установка, Проверка с «Ожидаемо: …», Удаление),
      включая раздел «Восстановление» (процедура восстановления keycloak-db из
      бэкапа, в т.ч. потеря кворума нод), команду импорта tar из
      `/opt/offline/images/`, создание секретов/бакета и фиксацию рисков (один
      том, один кластер, без шифрования, community fork образа). Обновить
      `k8s/keycloak/README.md` (предусловие `keycloak-db-backup`/бакет, секция
      бэкапа, проверка). Проверка: структура заголовков соответствует шаблону;
      команды проверки копируемы и идемпотентны.
- [ ] 4.2 Обновить `docs/plan.md` (компонент backup/MinIO, LB-адрес
      `192.168.88.215`, IP-план, «Что развёрнуто») и `docs/versions.md` (пин
      MinIO: версия/тег/дайджест, раздел «Пины» + запись журнала с фактическим
      выводом проверки). Проверка: компоненты и пины отражены в обоих файлах;
      `openspec validate --all --strict` → passed, 0 failed.

## Workflow follow-up

- Обновить `openspec/specs/` (синк database-backup) и заархивировать change
  после проверки DoD — по workflow проекта.