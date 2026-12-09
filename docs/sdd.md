# Spec-Driven Development — регламент изменений через спецификации

Процесс на базе GitHub Spec Kit (`specify` CLI, версия пиннится): изменение
инфраструктуры сначала описывается спецификацией в `specs/<NNN>-<slug>/`, затем
планом, задачами и только потом кодом. Шаблоны переопределены под IaC и русский
язык; правила для агента — `.clinerules/SDD.md`, принципы —
`.specify/memory/constitution.md`.

## Файлы

| Файл / каталог | Назначение |
| --- | --- |
| `.specify/integration.json` | установленная интеграция агента (`cline`), версия процесса |
| `.specify/init-options.json` | параметры инициализации (`feature_numbering: sequential`, `script: sh`) |
| `.specify/memory/constitution.md` | конституция проекта: принципы, ограничения, гейты (версия + даты) |
| `.specify/templates/overrides/*.md` | русские IaC-шаблоны spec/plan/tasks/checklist/constitution (приоритет 1) |
| `.specify/templates/*.md` | шаблоны ядра Spec Kit — не редактируются |
| `.specify/scripts/bash/resolve-template.sh` | резолвер шаблонов (overrides → presets → extensions → core) |
| `.specify/scripts/bash/{create-new-feature,setup-plan,setup-tasks,check-prerequisites}.sh` | помощники воркфлоу |
| `.clinerules/workflows/speckit-*.md` | воркфлоу Cline `/speckit-*` (генерируются CLI, восстанавливаются `specify integration install cline`) |
| `.clinerules/SDD.md` | правила: когда спека обязательна, гейты, Definition of Done |
| `specs/<NNN>-<slug>/` | артефакты фичи: `spec.md`, `plan.md`, `tasks.md`, `research.md`, `quickstart.md` |
| `docs/plan.md`, `docs/versions.md` | источник истины по топологии/адресам и по версиям |

## Схема

```
 запрос пользователя
        │
        ▼
/speckit-specify ──► specs/NNN-slug/spec.md        (что и зачем, проверяемые критерии)
        │              └── checklists/requirements.md
        ▼
/speckit-clarify ──► уточнения (снимает [NEEDS CLARIFICATION], максимум 3 маркера)
        │
        ▼
/speckit-plan ─────► plan.md + research.md + quickstart.md   (версии, порядок, откат)
        │
        ▼
/speckit-tasks ────► tasks.md                        (задачи с командами проверки)
        │
        ▼
/speckit-analyze ──► отчёт о согласованности (рекомендуется)
        │
        ▼
/speckit-implement ► k8s/…, mikrotik/…, images/…, README, docs/plan.md
        │
        ▼
/speckit-converge ─► дописать задачи, если остались расхождения со спекой
```

Гейты между шагами и состав Definition of Done — в `.clinerules/SDD.md`
(разделы 3 и 5). Принципы, на которые опираются гейты, — в
`.specify/memory/constitution.md`.

## Предварительные требования

1. `git` — репозиторий с инициализированным процессом (`.specify/` в git).
2. `uv` (или `uvx`) — запуск `specify` без установки в систему:
   `brew install uv`, либо `curl -LsSf https://astral.sh/uv/install.sh | sh`.
   В этом окружении `uv` доступен только внутри pyenv-env `ai`:
   `/Users/user/.pyenv/versions/ai/bin/uvx` (глобальный шим `uvx` не находит `uv`).
3. Cline (расширение IDE) — воркфлоу вызываются из чата: `/speckit-specify …`.
4. Интернет — только на первой установке/обновлении CLI (ассеты шаблонов
   встроены в пакет, `specify init` работает без сети).
5. Версия CLI зафиксирована: **v1.4.9** (тег git). Не используйте `main`/`latest`.

## Установка

Процесс уже развёрнут в репозитории; ниже — воспроизведение с нуля и
восстановление после клонирования. Порядок важен: сначала CLI, затем
интеграция, затем проверка шаблонов.

```bash
# 0. Рабочая команда (пин версии + запуск без установки)
uvx --from git+https://github.com/github/spec-kit.git@v1.4.9 specify --version
# ожидаемо: specify 1.4.9

# 1. Первичная инициализация в текущем каталоге (если .specify/ отсутствует)
uvx --from git+https://github.com/github/spec-kit.git@v1.4.9 specify init . \
  --here --integration cline --force --non-interactive

# 2. Восстановить воркфлоу Cline (каталог .clinerules/ может отсутствовать
#    в клоне, если он попадает под глобальный gitignore)
uvx --from git+https://github.com/github/spec-kit.git@v1.4.9 specify integration install cline

# 3. Убедиться, что интеграция одна и активна
uvx --from git+https://github.com/github/spec-kit.git@v1.4.9 specify integration status
```

После шага 1 (особенно с `--force`) проверьте, что переопределения на месте:
`git status --short .specify/templates/overrides`. Если файлы затёрты —
`git checkout -- .specify/templates/overrides`.

## Проверка

```bash
# 1. Версия и интеграция
uvx --from git+https://github.com/github/spec-kit.git@v1.4.9 specify integration status

# 2. Шаблоны резолвятся в русские переопределения, а не в ядро
bash .specify/scripts/bash/resolve-template.sh spec-template | head -1
bash .specify/scripts/bash/resolve-template.sh plan-template | head -1
bash .specify/scripts/bash/resolve-template.sh tasks-template | grep -m1 '^# '

# 3. Маркеры, по которым работают скрипты, не переведены
grep -c 'NEEDS CLARIFICATION' .specify/templates/overrides/spec-template.md

# 4. Воркфлоу Cline на месте
ls .clinerules/workflows/ | grep -c 'speckit-'

# 5. Попадут ли правила агента в git (зависит от глобального gitignore)
git check-ignore -v .clinerules/SDD.md || echo '.clinerules не игнорируется'
```

Ожидаемо: `specify integration status` показывает установленной только `cline`
(версия 1.4.9 и активной по умолчанию); резолвер возвращает
`# Спецификация фичи: [FEATURE NAME]`, `# План реализации: [FEATURE]` и
(в `tasks-template`, после YAML-frontmatter) `# Задачи: [FEATURE NAME]` — то есть
русские переопределения, а не `# Feature Specification: …`; `grep -c` даёт ≥ 1;
в каталоге воркфлоу 9 файлов `speckit-*.md` (`analyze`, `checklist`, `clarify`,
`constitution`, `converge`, `implement`, `plan`, `specify`, `tasks`); шаг 5 либо
печатает путь к глобальному `.gitignore` с совпадением (тогда правила в коммит не
попадут — это допустимо, воркфлоу восстанавливаются командой), либо
`.clinerules не игнорируется`.

## Как начать новую фичу

Минимальный рабочий пример — приёмка приложения с LB-IP (Фаза 8 плана):

1. В чате Cline:

   ```
   /speckit-specify Приложение в apps/ с Service LoadBalancer и меткой bgp: advertise,
   доступное из LAN по LB-IP из пула 192.168.88.200–240; проверка — curl с ноутбука
   из той же подсети и отзыв маршрута при выключении ноды
   ```

2. Команда создаёт `specs/001-<slug>/spec.md` и `checklists/requirements.md` по
   русскому шаблону. Заполните сценарии приёмки командами проверки; если
   остались `[NEEDS CLARIFICATION]` — `/speckit-clarify`.
3. `/speckit-plan` → `plan.md` (пины, порядок применения, откат), `research.md`,
   `quickstart.md`.
4. `/speckit-tasks` → `tasks.md`; `/speckit-analyze` — проверить согласованность.
5. `/speckit-implement` → файлы в `apps/`, `k8s/…`, README, обновление
   `docs/plan.md`.

Проверка результата — по `quickstart.md` и по разделу «Проверка» в README
компонента; фактические выводы фиксируются в артефакте фичи, а не только в чате.

## Полезные параметры

| Параметр | Где задаётся | Значение в репозитории |
| --- | --- | --- |
| Версия CLI | команда запуска | тег `v1.4.9` (`git+https://github.com/github/spec-kit.git@v1.4.9`) |
| Интеграция агента | `.specify/integration.json` | `cline` (воркфлоу в `.clinerules/workflows/`) |
| Нумерация фич | `.specify/init-options.json` | `feature_numbering: sequential` (`NNN-slug`) |
| Скрипты | `.specify/init-options.json` | `script: sh` (bash) |
| Приоритет шаблонов | `resolve-template.sh` | `templates/overrides/` → presets → extensions → core |
| Конституция | `.specify/memory/constitution.md` | версия 1.0.0, 5 принципов + ограничения |
| Маркеры скриптов | шаблоны | `[NEEDS CLARIFICATION]`, `[DATE]`, `[P]`, `[US1]`, `T001`, `FR-###`, `SC-###`, `CHK###` |

## Диагностика

| Симптом | Причина | Что делать |
| --- | --- | --- |
| `/speckit-specify` не находится в чате | `.clinerules/` отсутствует или не попал в клон (глобальный gitignore) | `specify integration install cline`, затем перезапустить окно Cline |
| `ERROR: Could not resolve required spec-template` | файл в `templates/overrides/` переименован или удалён | `git checkout -- .specify/templates/overrides` |
| После `specify init --force` шаблоны англоязычные | `--force` перезаписал `overrides/` | `git status` → `git checkout -- .specify/templates/overrides` |
| `Python 3 and PyYAML are required…` | композиция preset'ов требует PyYAML (для `overrides/` не нужен) | не используете presets — игнорируйте; иначе `python3 -m pip install --user pyyaml` |
| `/speckit-plan` пишет «Plan already exists» | `specs/NNN-slug/plan.md` уже создан | либо продолжайте с существующим планом, либо удалите файл и повторите |
| Спека попала не в тот каталог | `.specify/feature.json` — локальный указатель текущей фичи (в git не идёт) | перезапустите `/speckit-specify` или вручную поправьте `feature.json` |
| `check-prerequisites.sh` ругается на отсутствующие файлы | фича не дошла до нужного шага | выполните шаги по порядку из раздела «Схема» |

## Удаление

```bash
# воркфлоу Cline (вне git)
uvx --from git+https://github.com/github/spec-kit.git@v1.4.9 specify integration uninstall cline
rm -rf .clinerules/workflows

# процесс и шаблоны (в git — удаляются коммитом)
rm -rf .specify

# артефакты фич (история решений — удаляйте осознанно)
rm -rf specs
```

После удаления уберите ссылки на этот документ из `README.md` и
`docs/plan.md` и упоминания в `.clinerules/IaC.md`. История процесса остаётся
в коммитах — при необходимости верните каталог через `git checkout`.
