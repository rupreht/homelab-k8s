# Tasks

## 1. Подготовка

- [x] 1.1 Ветка от актуального `origin/main` и change
  `keycloak-db-backup-external-s3-secrets` с proposal/design/specs/tasks.
  Проверка: `git status -sb` (ветка `fix/keycloak-db-backup-secrets`, не
  `main`), `openspec status --change keycloak-db-backup-external-s3-secrets`.
  - **Выполнено**: ветка `fix/keycloak-db-backup-secrets` создана от
    `origin/main` (`99232a6`), change создан через `openspec new change`.

## 2. Основа

- [x] 2.1 В `k8s/keycloak/db-cluster.yaml` заменить значения `destinationPath`
  и `endpointURL` на `${DESTINATION_PATH}` и `${ENDPOINT_URL}`, обновить
  комментарии (значения — из Secret `keycloak-db-backup-s3`, ключи
  `DESTINATION_PATH`/`ENDPOINT_URL`). Проверка: `rg -n
  'ENDPOINT_URL|DESTINATION_PATH' k8s/keycloak/db-cluster.yaml`; литералов
  endpoint/бакета в файле нет.
  - **Выполнено**: в `configuration` — `destinationPath: ${DESTINATION_PATH}`,
    `endpointURL: ${ENDPOINT_URL}`; комментарии и предусловия ссылаются на
    ключи Secret и `apply-db-cluster.sh`; `rg -n
    'ENDPOINT_URL|DESTINATION_PATH' k8s/keycloak/db-cluster.yaml` показывает
    только placeholders/ключи Secret.
- [x] 2.2 Добавить `k8s/keycloak/apply-db-cluster.sh`: читает
  `DESTINATION_PATH`/`ENDPOINT_URL` из Secret, подставляет в шаблон, применяет
  `kubectl apply "$@" -f -`; при отсутствии ключей завершается ошибкой, значения
  не печатает. Проверка: `bash -n k8s/keycloak/apply-db-cluster.sh` и запуск
  `--dry-run=server` (шаг 3.2).
  - **Выполнено**: скрипт создан и исполняемый (`chmod +x`), `bash -n
    k8s/keycloak/apply-db-cluster.sh` — без ошибок; рендер в памяти, `kubectl
    apply` получает stdin, значения Secret не выводятся.

## 3. Сценарии

- [x] 3.1 (P1) Удалить литеральные `endpointURL`/`destinationPath`/имя бакета из
  всех отслеживаемых файлов (`k8s/`, `docs/`, `openspec/`), заменив на
  `${ENDPOINT_URL}`/`${DESTINATION_PATH}`/`${BUCKET}`; команды проверок в
  README/спеке читают значения из Secret. Проверка: поиск по фактическим
  значениям ключей Secret и по имени бакета из `DESTINATION_PATH` в
  отслеживаемых файлах (`git grep`) — пусто.
  - **Выполнено**: литеральные значения удалены из `k8s/keycloak/db-cluster.yaml`,
    `k8s/keycloak/README.md`, `k8s/backup/README.md`,
    `k8s/databases/README.md`, `docs/plan.md`, `docs/versions.md`,
    `openspec/specs/database-backup/spec.md` и архива
    `keycloak-db-backup-external-s3`; в проверках значения читаются из Secret
    (`ENDPOINT_URL`/`DESTINATION_PATH`).
- [x] 3.2 (P2) Живой кластер: дополнить Secret `keycloak/keycloak-db-backup-s3`
  ключами `DESTINATION_PATH`/`ENDPOINT_URL` значениями из текущего
  `ObjectStore` (без вывода значений), затем
  `k8s/keycloak/apply-db-cluster.sh --dry-run=server` → `created (server dry
  run)`/`configured`, `k8s/keycloak/apply-db-cluster.sh` → `configured`.
  Проверка: `kubectl -n keycloak get secret keycloak-db-backup-s3 -o
  go-template='{{range $k,$v := .data}}{{$k}} {{end}}'` содержит
  `DESTINATION_PATH` и `ENDPOINT_URL`.
  - **Выполнено**: Secret дополнен ключами `DESTINATION_PATH`/`ENDPOINT_URL`
    (значения из текущего `ObjectStore`, не выводились); ключи Secret:
    `ACCESS_KEY_ID ACCESS_SECRET_KEY DESTINATION_PATH ENDPOINT_URL REGION`.
    `apply-db-cluster.sh --dry-run=server` → `objectstore ... unchanged (server
    dry run)`, `cluster ... configured (server dry run)`, `scheduledbackup ...
    unchanged (server dry run)`; `apply-db-cluster.sh` → `objectstore ...
    unchanged`, `cluster ... configured`, `scheduledbackup ... unchanged`.
- [x] 3.3 (P3) Проверить, что `ObjectStore.spec.configuration` совпадает со
  значениями Secret (`destinationPath`/`endpointURL`), а бэкапы/архивация не
  сломаны: условие `ContinuousArchiving=True`, `LastBackupSucceeded=True`,
  поды БД `Running`, `RESTARTS 0`. Проверка: команды из
  `k8s/keycloak/README.md` («Проверка») и сравнение значений с Secret → `ok`.
  - **Выполнено**: `ObjectStore` совпадает со значениями Secret + `path 30d` →
    `objectstore matches Secret: ok`; условия `Ready=True`,
    `ContinuousArchiving=True`, `LastBackupSucceeded=True`; поды
    `keycloak-db-1`/`keycloak-db-2` — `Running`, `RESTARTS 0`; `Backup
    keycloak-db-s3-test` — `completed (method: plugin)`;
    `ScheduledBackup keycloak-db-daily` — `0 0 0 * * * plugin
    barman-cloud.cloudnative-pg.io`.

## 4. Доводка

- [x] 4.1 Обновить `k8s/keycloak/README.md`, `k8s/backup/README.md`,
  `k8s/databases/README.md`, `docs/plan.md`, `docs/versions.md`: порядок
  создания/дополнения Secret, применение через `apply-db-cluster.sh`, проверки
  через Secret, факт живого применения. Проверка: поиск по литералам — пусто.
  - **Выполнено**: документация обновлена (таблица файлов, предусловия,
    команды Secret/apply, проверки, риски, журнал версий); литералов в
    отслеживаемых файлах нет.
- [x] 4.2 Синхронизировать `openspec/specs/database-backup/spec.md` (после
  архивации change) и отметить задачи `[x]`. Проверка: `openspec validate
  keycloak-db-backup-external-s3-secrets --strict`;
  `openspec archive keycloak-db-backup-external-s3-secrets`.
  - **Выполнено**: `openspec validate ... --strict` → `is valid`; change
    заархивирован, основная спека синхронизирована.
- [x] 4.3 Идемпотентность и откат: повторный `apply-db-cluster.sh` →
  `unchanged`/`configured` без пересоздания подов; порядок отката из
  `design.md` проверяем по тексту (без удаления Secret-ключей на живом
  кластере). Проверка: `kubectl -n keycloak get cluster keycloak-db -o
  jsonpath='{.status.conditions[?(@.type=="Ready")].status}'` → `True`.
  - **Выполнено**: повторный `apply-db-cluster.sh` дал тот же вывод
    (`objectstore ... unchanged`, `cluster ... configured`, `scheduledbackup ...
    unchanged`), поды остались `Running` с `RESTARTS 0`; условие `Ready=True`.
- [x] 4.4 Коммит в ветке `fix/keycloak-db-backup-secrets` с осмысленным
  сообщением (без литеральных endpoint/бакета). Проверка: `git log -1
  --oneline`, `git status -sb` — чисто.
  - **Выполнено**: см. коммит ветки; рабочее дерево чистое.