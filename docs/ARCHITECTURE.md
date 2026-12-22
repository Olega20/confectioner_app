# Архитектура приложения

## Назначение

Самостоятельное рабочее место кондитера. Основная внешняя система — МойСклад Remap API 1.2. Внутренний сервер для текущих задач не нужен.

## Основные слои

- lib/main.dart — запуск приложения и инициализация фоновых сервисов.
- lib/app_theme.dart — Material 3, светлая/тёмная тема и акцентный цвет.
- lib/features/production_workplace/ — рабочие экраны, локальный репозиторий и синхронизация. Настройки, шаблоны, SQLite lease-блокировки, отчёты и диагностика вынесены в `ProductionWorkplaceSettingsRepository`, `ProductionTemplateRepository`, `ProductionSyncLockRepository`, `ProductionReportRepository` и `ProductionWorkplaceDiagnosticsRepository`; `ProductionWorkplaceRepository` сохраняет совместимый фасад.
- lib/features/moysklad/moysklad_api_client.dart — HTTP-транспорт и доменные методы API МойСклад. Ограниченное SQLite-кэширование справочников вынесено в `MoySkladCatalogCache`; доменные методы API разнесены по `MoySkladProductionDocumentsMixin`, `MoySkladWarehouseDocumentsMixin` и `MoySkladInventoryMixin`.
- lib/data/database_helper.dart — SQLite и миграции.
- lib/widgets/ — общие UI-компоненты.

Старые экраны закупок, поставщиков, складов и старый Excel-каталог удалены из рабочей ветки. Общая цифровая клавиатура количеств перемещена в lib/widgets/quantity_keyboard.dart и используется производственным экраном.

## Локальное хранение

SQLite-файл: confectioner.db.

Текущая версия схемы: 13.

Основные таблицы:
- app_settings — настройки, профиль, кэшированные ответы каталогов и рабочая конфигурация.
- production_templates, production_template_items — сохранённые шаблоны.
- production_records, production_record_items — история и позиции.
- production_sync_locks — независимые lease-блокировки по паре (record_id, sync_scope); scope: production, writeoff или all.
- production_reports — подготовленные отчёты.
- moysklad_api_logs — ограниченный диагностический журнал.

Индексы по статусам синхронизации и отчётов добавлены в миграции версии 5. В версии 6 таблица блокировок переведена на составной первичный ключ (record_id, sync_scope); старые блокировки мигрируют в scope=all и временно блокируют новые обработчики до освобождения/истечения lease. Версия 7 добавляет индекс (sync_status, item_type, record_id), ускоряющий выборку ожидающих позиций по отдельным очередям производства и списаний. Версия 8 добавляет индексы для сортировки календарной истории (work_date, created_at, id) и поиска истории по MoySklad item ID (moysklad_plan_id, item_type, record_id).

## Интеграция с МойСклад

- Токен хранится в Flutter Secure Storage.
- API-запросы сериализуются и ограничиваются по частоте.
- Ошибки авторизации, ограничения частоты, ошибки сервера и сетевые ошибки классифицируются отдельно.
- Для операций создания используются стабильные externalCode и проверка существующего документа перед повторной отправкой.
- Транспорт API можно заменить тестовым, поэтому тесты не обращаются к рабочему аккаунту.

## Очереди производства и списаний

Данные остаются в общих нормализованных таблицах production_records / production_record_items, но очереди синхронизации логически независимы и выбираются по item_type:

- production scope обрабатывает производство и переработку (все позиции, кроме writeoff);
- writeoff scope обрабатывает только позиции списания;
- каждая позиция хранит собственный sync_status и sync_error; сбой одной очереди не меняет статусы позиций другой;
- Состояния позиций представлены `ProductionItemSyncStatus`; `fromStorage` сохраняет совместимость с существующими строками SQLite, а группировка in-flight, pending и terminal failure вынесена в свойства enum. Неизвестные значения отображаются как `unknown`, не приводя к падению чтения.
- getPendingRecords(scope) выбирает записи только по ожидающим позициям соответствующего типа;
- production и writeoff используют разные syncScope lease-блокировки. Одновременная обработка двух очередей одной записи разрешена; повторный запуск того же scope блокируется;
- legacy/all обработчик получает общую блокировку, которая не позволяет ему пересечься с активной scoped-блокировкой;
- Автоматическая отправка отключена. ProductionWorkplaceSyncService запускается только явным действием пользователя; календарь не повторяет автоматически незавершённые отправки.
- WorkManager используется только для отложенных напоминаний. Старые задачи отправки отменяются; dispatcher больше не создаёт документы и игнорирует устаревшие sync task names.
- родительский статус записи пересчитывается транзакционно из всех статусов дочерних позиций; старт scoped-синхронизации не выставляет общий `sending` и не очищает ошибку соседней очереди.

ProductionWorkplaceSyncService сохраняет совместимый фасад syncRecord для ручной общей синхронизации и предоставляет отдельные syncProductionRecord / syncWriteoffRecord для scoped вызовов. Payload production/processing и writeoff вынесены в отдельные _buildProductionPayload / _buildWriteoffPayload; общими остаются только базовые helpers документа, количество и API-транспорт. Транспорт, авторизация, rate limit, журнал и общая защита от дублей остаются общими. Общая недоступность самого API МойСклад, разумеется, блокирует обе очереди, но endpoint/валидационная ошибка одной операции не прерывает другую.

## Офлайн и фоновые задачи

- Локальная запись сохраняется до сетевой синхронизации.
- Каталоги используют JSON-кэш в app_settings; кэш доступен при недоступном API, если соответствующие данные уже были загружены ранее. Фоновые обновления одного endpoint/pageSize объединяются в один запрос на экземпляр клиента.
- При активном приложении индикатор проверяет доступность интернета и API МойСклад, но не запускает и не повторяет отправку документов.
- WorkManager регистрирует только отложенные напоминания о незавершённых работах. Фоновых worker отправки документов нет.
- Уведомления показывают ожидающие позиции и открывают календарь. Они не запускают отправку и не сообщают о завершении фоновой синхронизации.
- Промежуточные progress notifications не используются: пользователь получает итоговое уведомление или агрегированное напоминание об ожидающих позициях.

## Оставшиеся архитектурные ограничения

- SQLite хранит записи и позиции в общих таблицах; физическое разнесение в разные таблицы не выполнялось и не требуется для независимого запуска обработчиков.
- ProductionWorkplaceSyncService остаётся общей точкой входа и использует общие транспортные/защитные helpers; отдельные scopes изолируют выборку, блокировки, запуск и результаты. При дальнейшем развитии сложные бизнес-правила можно вынести в самостоятельные классы обработчиков.
- Общая проверка здоровья MoySklad API выполняется перед запуском очередей; при глобальной недоступности API обе очереди ожидают восстановления.

## Android

- applicationId и namespace: com.olega20.confectioner_app.
- Идентификатор пакета нельзя менять без потери возможности обновлять уже установленные APK.
- Release сейчас подписывается локальным debug keystore. Перед широким распространением нужен постоянный release keystore с резервной копией вне Git. Нельзя просто заменить debug-сертификат на новый release-сертификат и ожидать обновления уже установленного APK: Android отклонит обновление из-за несовпадения подписи.

## Актуальное уточнение интерфейса и сборки — 2026-11-13

- Видимость опциональных пунктов меню управляется пользовательскими настройками в `app_settings`; календарь и отправка работ остаются постоянными пунктами. Это презентационная настройка навигации и не изменяет производственные записи, таблицы SQLite или разрешения API.
- Дополнительная кнопка отправки дневного отчёта под календарём переиспользует существующий обработчик календаря.
- Локальный журнал операций предоставляет диагностику durable markers и ручной запуск recovery; он не является отдельным хранилищем и не удаляет исходные маркеры при просмотре.
- `ApiConnectionIndicatorOverlay` — визуальный монитор: проверяет доступность интернета и MoySklad API при запуске и периодически. Это не общий менеджер/очередь API-вызовов. Проверка связи может устареть до следующего запроса, поэтому фактический API transport продолжает обрабатывать timeout, сетевые ошибки и неоднозначные ответы независимо.
- GitHub Actions для `ai/batch-development` выполняет `flutter pub get --enforce-lockfile`, OSV-Scanner по `pubspec.lock`, `flutter analyze --no-fatal-infos` и `flutter test --reporter expanded --timeout=30s`. Job ограничен 20 минутами. Сборка APK в этом workflow не выполняется.


## Durable reconciliation of production document mutations

Before a production or grouped write-off POST/PUT, the sync service stores a per-item
operation journal in `app_settings` with the operation type, exact `externalCode`,
document ID when known, and the payload snapshot. A journal is retained while the
remote result is uncertain and cleared only after the document is verified and the
local item reaches `synced`. A returned create ID is persisted before the follow-up
visibility read. Recovery never issues a second POST while an earlier create is
unresolved; it searches the exact correlation key and checks all result pages.

Record editing acquires the all-scope SQLite lease. Repository guards also reject
date/quantity edits when a create is still in flight and has no confirmed document ID.
The current `work_date` is authoritative for the MoySklad document moment;
`original_work_date` remains the immutable creation date.

MoySklad Remap does not provide a client-supplied idempotency key for these entity
POSTs. Therefore the client cannot guarantee mathematical exactly-once delivery if
the request outcome is lost. The safe policy is at-most-one automatic POST while
the result is ambiguous: continue durable background reconciliation and keep the
item pending for manual review if no unique exact match can be proven. Multiple
exact matches are treated as a conflict, not silently attached or deleted.


## Additional reconciliation guard

Editing is blocked for every in-flight remote mutation, including updates where the
document ID is already known. If the server returned an ID but its local persistence
fails, the operation remains `pending_check`; recovery searches the exact
`externalCode` and does not repeat the POST.


## Globally unique correlation keys across devices

New production records and each record item receive independent RFC 4122 v4 UUIDs
in SQLite. Production documents use the item UUID in `externalCode`; grouped
write-offs use the record UUID plus the selected store/organization. This prevents
two phones with coincidentally equal local SQLite row IDs from generating the same
correlation key and racing two POSTs. Partial unique indexes protect UUID uniqueness
inside each local database.

Database migration v10 adds empty-default UUID columns. Existing rows keep an empty
UUID and continue using their legacy `recordId/itemId` correlation keys so already
created MoySklad documents remain verifiable and deletable. Newly created records
use UUID keys. Cross-device protection therefore applies to new records; old legacy
records retain their historical correlation keys for compatibility.


## Safe upgrade of legacy unsent rows

Before the first sync, a legacy record with no linked document and only
`local/not_required` item statuses is upgraded to UUID correlation keys in one
SQLite transaction. Any linked document, in-flight status, or previous error keeps
the legacy key unchanged so recovery cannot lose an older remote document.
## Актуализация — 2026-12-17

- Отправка рабочих документов выполняется только вручную. После сохранения «Отправить» вызывает sync service напрямую; «Позже» оставляет запись локально в календаре. Автоматическая отправка при восстановлении связи не обещается.
- Глобальная блокировка ручной отправки и SQLite lease сохраняются. Второй параллельный запуск отклоняется, а не ставится в очередь.
- Durable remote-operation journal и ProductionRemoteRecoveryLifecycle сохраняются для безопасной сверки неоднозначных удалённых операций и незавершённых удалений. Это восстановление маркеров, а не очередь отправки документов.
- WorkManager оставлен только для напоминаний. Старый worker отправки и календарный retry-loop удалены.
- `file_picker` обновлён до 11.0.3 (исправление path traversal); вызовы переведены на статический API v11.
- `flutter_secure_storage` обновлён до ветки 10.x. `migrateOnAlgorithmChange: true` включает переход со старого алгоритма v9; deprecated `encryptedSharedPreferences` удалён, поскольку в v10 он игнорируется и будет удалён в v11. Не обновлять сразу до v11: сначала выпустить и запустить приложение на v10, чтобы завершилась миграция существующего токена.
- Lockfile пересобран из актуального pubspec и проверяется в CI с `--enforce-lockfile`.


## Text-only diagnostic mode

A globally available diagnostic-mode affordance lets the user draw a rectangle over a problematic screen region. The app builds a compact `confectioner_diagnostic_v2` JSON report and copies its plain text directly to the system clipboard; no JSON/PNG files, screenshot capture, or share sheet are involved. The report includes a unique diagnostic ID, UTC timestamp, selection coordinates, up to 80 intersecting Flutter widget runtime types and bounds, app/build metadata, and aggregate local sync counters. It deliberately excludes raw database contents, credentials, widget state values, raw logs, and image data. `APP_VERSION` and `APP_GIT_COMMIT` are optional compile-time defines; the current defaults are the package version and `not_embedded`. Source file/line mapping, recent structured logs, active task/process details, and richer state adapters are later iterations, not claimed capabilities of this prototype. After copying, a confirmation message instructs the user to paste the report into the support chat.
