# Spec-Driven Development (OpenSpec) — регламент изменений через спецификации

Процесс на базе **OpenSpec 2.4.1** (`openspec` CLI, версия пиннится): изменение
инфраструктуры сначала описывается как change в `openspec/changes/<name>/`
(предложение → дельта требований → решения → задачи), затем реализуется, а после
приёмки архивируется — требования переезжают в `openspec/specs/<capability>/`.
Правила для агента — `.clinerules/SDD.md`, ограничения для артефактов —
`openspec/config.yaml`.

## Файлы

| Файл / каталог | Назначение |
| --- | --- |
| `openspec/config.yaml` | схема процесса (`spec-driven`), `context` и `rules` — ограничения, которые агент читает на каждом артефакте |
| `openspec/specs/<capability>/spec.md` | как система ведёт себя сегодня: требования (`### Requirement:`) и сценарии (`#### Scenario:`) |
| `openspec/changes/<name>/` | активный change: `proposal.md`, `specs/<capability>/spec.md` (дельта), `design.md`, `tasks.md`, `.openspec.yaml` |
| `openspec/changes/archive/` | завершённые change (история решений) |
| `.clinerules/SDD.md` | правила агента: когда change обязателен, гейты, принципы, Definition of Done |
| `.clinerules/IaC.md` | как писать код и документацию (шаблон README, Helm, манифесты, `.rsc`) |
| `docs/plan.md`, `docs/versions.md` | источник истины по топологии/адресам и по версиям |
| `~/.agents/skills/openspec-*` | скиллы агента (глобально на машине, в git не входят; восстанавливаются командой) |
| `~/.config/openspec/config.json` | глобальный профиль workflow (какие скиллы установлены) |

## Схема

```text
 запрос пользователя
        │
        ▼
 openspec-explore?   ──► заметки исследования (файлов нет)
        │
        ▼
 openspec-propose   ──► openspec/changes/<name>/
        │                ├── proposal.md                  (зачем, границы, «Вне области»)
        │                ├── specs/<capability>/spec.md   (дельта: ADDED/MODIFIED/REMOVED + Scenario)
        │                ├── design.md                    (пины, порядок применения, откат, риски)
        │                └── tasks.md                     (задачи с командами проверки)
        ▼
 openspec-apply-change  ──► k8s/…, mikrotik/…, images/…, README, docs/plan.md, docs/versions.md
        │                   отметки - [x] в tasks.md
        ▼
 openspec-verify-change ──► openspec validate --all --strict (отчёт о расхождениях)
        │
        ▼
 openspec-archive-change ─► openspec/specs/<capability>/spec.md обновлён, change → archive/
```

Гейты между шагами, принципы и Definition of Done — в `.clinerules/SDD.md`
(разделы 3, 5, 6).

## Предварительные требования

1. `git` — репозиторий с `openspec/` (каталог в git).
2. `openspec` CLI **2.4.1** (глобально: `npm install -g @fission-ai/openspec@2.4.1`).
   Проверка: `openspec --version` → `2.4.1`.
3. Агент с поддержкой скиллов (Cline): скиллы `openspec-*` лежат глобально в
   `~/.agents/skills` — Cline видит их без копирования в проект.
4. Интернет — только на установку/обновление CLI и доставку образов/чартов на
   этапе подготовки фичи; сама работа с OpenSpec офлайн.
5. Глобальный профиль workflow (какие скиллы включены) — см. «Установка», шаг 2.

## Установка

Процесс уже развёрнут в репозитории; ниже — воспроизведение с нуля и
восстановление на новой машине. Порядок важен: CLI → профиль → init в проекте →
скиллы.

```bash
# 1. CLI с пином версии
npm install -g @fission-ai/openspec@2.4.1
openspec --version
# ожидаемо: 2.4.1

# 2. Глобальный профиль workflow (какие скиллы агента установлены)
openspec config profile core          # базовый набор: propose, explore, apply, update, sync, archive
# или полный набор:
openspec config set workflows '["propose","explore","apply","update","verify","sync","archive","new","continue","ff","bulk-archive","onboard"]'

# 3. Инициализация в каталоге проекта (если openspec/ ещё нет)
openspec init --tools cline --language ru
# скиллы уходят глобально в ~/.agents/skills, проект получает openspec/{config.yaml,specs,changes}

# 4. После смены профиля или обновления CLI — обновить скиллы
openspec update
# ожидаемо: «Updated the N skills for this machine in ~/.agents/skills (v2.4.1)»
```

После `openspec init` в `openspec/config.yaml` вместо комментариев-примеров должны
остаться `context` и `rules` проекта (см. текущий файл — он и есть эталон).

## Проверка

```bash
# 1. CLI и профиль
openspec --version                              # 2.4.1
openspec config list                            # profile + список workflows

# 2. Корень OpenSpec найден, ссылки целы
openspec doctor                                 # «OpenSpec root: ok»
openspec list --json                            # root.path = каталог репозитория
openspec list --specs                           # capability в openspec/specs/

# 3. Текущие change и их готовность
openspec list
openspec status --change oidc-dev-namespaces    # Progress: 4/4 artifacts complete

# 4. Валидация (строгий режим — как в гейтах)
openspec validate --all --strict
# ожидаемо: «Totals: N passed, 0 failed»

# 5. Контекст и правила доехали до артефактов
openspec instructions proposal --change oidc-dev-namespaces --json | grep -c 'Язык артефактов'
# ожидаемо: >= 1

# 6. Скиллы агента на месте
ls ~/.agents/skills | grep -c '^openspec'
# ожидаемо: 13 (openspec + 12 workflow)
```

Ожидаемо: `openspec doctor` не ругается; `openspec list` показывает активные
change (после архивации — пусто); `openspec validate --all --strict` — только
`passed`; `openspec instructions <artifact>` содержит `context` и `rules` из
`openspec/config.yaml` (без предупреждения `could not parse`); в `~/.agents/skills`
— 13 каталогов `openspec*`.

## Как начать новую фичу

Минимальный рабочий пример — приёмка приложения с LB-IP (Фаза 8 плана):

1. В чате Cline попросите агента выполнить шаг планирования, назвав скилл:

   ```text
   openspec-propose: приложение в apps/ с Service LoadBalancer и меткой bgp: advertise,
   доступное из LAN по LB-IP из пула 192.168.88.200–240; проверка — curl с ноутбука
   из той же подсети и отзыв маршрута при выключении ноды
   ```

   Агент сам выполнит `openspec instructions create`, `openspec new change <name>`,
   затем соберёт `proposal.md` → `specs/<capability>/spec.md` → `design.md` →
   `tasks.md` по инструкциям `openspec instructions <artifact> --change <name>`.
   Код на этом шаге не пишется.

2. Проверьте план: `openspec validate <name> --strict`, `openspec status --change
   <name>` → 4/4 артефактов. Замечания — `openspec-update-change` (правки плана) или
   `openspec-continue-change` (дописать один артефакт).

3. Реализация — отдельным запросом: `openspec-apply-change` для `<name>`. Агент
   идёт по `tasks.md`, отмечая `- [x]`, и обновляет README компонента,
   `docs/plan.md`, `docs/versions.md`.

4. Перед закрытием: `openspec-verify-change` (`openspec validate --all --strict`),
   затем `openspec-archive-change` — `openspec archive <name>` переносит дельту в
   `openspec/specs/<capability>/spec.md` и уводит change в `archive/`.

Фактические результаты проверок фиксируются в README компонента (раздел
«Проверка») и в `tasks.md`, а не только в чате.

## Полезные параметры

| Параметр | Где задаётся | Значение в репозитории |
| --- | --- | --- |
| Версия CLI | `npm install -g` | `@fission-ai/openspec@2.4.1` |
| Профиль workflow | `~/.config/openspec/config.json` | `custom`: все 12 workflow (propose, explore, apply, update, verify, sync, archive, new, continue, ff, bulk-archive, onboard) |
| Схема процесса | `openspec/config.yaml` → `schema` | `spec-driven` (proposal → specs → design → tasks) |
| Ограничения для агента | `openspec/config.yaml` → `context`, `rules`, `operations` | IaC-адаптация: язык, пины, контур, DoD |
| Скиллы агента | `~/.agents/skills/openspec-*` | глобально, в git не входят; обновляются `openspec update` |
| Канонические спеки | `openspec/specs/<capability>/spec.md` | например `access/developer-access` (после архивации первого change) |
| Критерий «строго» | `openspec validate --strict` | требования ≤ 500 символов, SHALL/MUST, Scenario с WHEN/THEN |

## Диагностика

| Симптом | Причина | Что делать |
| --- | --- | --- |
| Скилл `openspec-*` не находится в чате | профиль не включает workflow или скиллы не обновлены | `openspec config set workflows '[…]'`, затем `openspec update`; перезапустить окно IDE |
| `Warning: could not parse openspec/config.yaml` | YAML-ошибка в `context`/`rules` (например, скаляр с `: ` без кавычек) | взять строки правил в двойные кавычки; проверить `openspec instructions proposal --change <name> --json` |
| `Change '…' already exists` | change с таким именем уже создан | продолжить его (`openspec status --change <name>`) или выбрать другое имя |
| `openspec validate --all` ругается на spec | нет `## Purpose`, нет Requirement/Scenario, нет `SHALL`/`MUST` | исправить дельту в `openspec/changes/<name>/specs/…/spec.md`; `#### Scenario:` — ровно 4 решётки |
| `openspec list --specs` показывает мусор | в `openspec/specs/` лежит неспека (например, каталог с произвольным `spec.md`) | в `openspec/specs/` живут только `<capability>/spec.md`; чужие файлы убрать |
| `root: null` в `openspec list --json` | каталог вне репозитория с `openspec/` | перейти в корень репозитория; при отсутствии — `openspec init` |
| `openspec update` пишет `A newer OpenSpec CLI is available` | вышла новая версия CLI | обновление осознанно: сменить пин в `docs/versions.md` и `npm install -g @fission-ai/openspec@<версия>`, затем `openspec update` и `openspec validate --all --strict` |

## Удаление

```bash
# скиллы агента (глобально, вне git)
rm -rf ~/.agents/skills/openspec ~/.agents/skills/openspec-*
# при необходимости — глобальный конфиг OpenSpec
rm -rf ~/.config/openspec

# процесс и артефакты (в git — удаляются коммитом)
rm -rf openspec
```

После удаления уберите ссылки на этот документ из `README.md` и `docs/plan.md`,
раздел 7 из `.clinerules/IaC.md` и `.clinerules/SDD.md`. История процесса остаётся
в коммитах — при необходимости верните каталог через `git checkout`.
