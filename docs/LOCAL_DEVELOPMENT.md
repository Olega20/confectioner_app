# Локальная разработка (Windows PowerShell)

Пакетная ветка: `ai/batch-development`. Основную рабочую копию не переключать и не перезаписывать.

## Получить отдельную копию пакета

Из родительской папки:

~~~powershell
git clone --branch ai/batch-development --single-branch https://github.com/Olega20/confectioner_app.git confectioner_app_ai
cd confectioner_app_ai
~~~

Если отдельная копия уже существует:

~~~powershell
git fetch origin
git switch ai/batch-development
git pull --ff-only origin ai/batch-development
~~~

## Проверки

Выполнять из `confectioner_app_ai`, по одной команде и проверять полный вывод:

~~~powershell
flutter pub get --enforce-lockfile
flutter analyze --no-fatal-infos
flutter test --reporter expanded --timeout=30s
~~~

Для проверки Android-сборки:

~~~powershell
flutter build apk --debug
~~~

Перед установкой поверх существующего приложения проверь подпись APK и не меняй `com.olega20.confectioner_app`.

## Ручная приёмка

1. Открыть настройки и создать файл резервной копии `.db`.
2. Создать тестовую запись, затем восстановить копию и убедиться, что запись исчезла, а данные из снимка доступны.
3. Проверить, что импорт блокируется при активной синхронизации.
4. Проверить импорт/экспорт конфигурации на втором устройстве; профиль и токен МойСклад не должны переноситься.
5. Проверить календарь: выбранная дата, переход на другой день и история.
7. Проверить настройки: смена темы/акцентного цвета, сохранение уведомлений, загрузка организаций и складов, экспорт/импорт конфигурации и резервной копии.
8. Открыть настройки → локальный журнал операций; проверить counts, item-level sync errors, malformed marker visibility и ручной retry.
9. Проверить офлайн-сохранение, синхронизацию и отсутствие дублей документов.
10. Проверить crash recovery: начать удаление нескольких документов/позиции группового списания, оборвать приложение после одного удалённого шага, перезапустить и проверить продолжение без дублей.
11. Оставить приложение с незавершённой операцией без сети, вернуть сеть и вывести приложение на передний план; убедиться, что маркер очищается только после успешной локальной очистки.
12. Выполнить остальные шаги из docs/ANDROID_ACCEPTANCE_AND_MOYSKLAD_INTEGRATION.md на физическом устройстве и тестовом MoySklad tenant.

При старте приложения durable recovery запускается автоматически, затем повторяется при возвращении в foreground и каждые две минуты, пока приложение активно. Ошибки/отсутствие сети не должны очищать SQLite-маркеры.

Не считать анализ, тесты, сборку или приёмку завершёнными без фактического результата соответствующей команды/проверки.


Пакетные сервисы: ProductionEntryRecordPayloadBuilder, ProductionEntrySaveCoordinator, ProductionCalendarSyncCoordinator и ProductionWorkplaceSettingsService. Для UI диагностики используется ProductionRemoteJournalDiagnosticsPage. Не считать Android/MoySklad checklist выполненным по одному лишь CI.

FilePicker orchestration находится в ProductionSettingsFileTransferService; отдельно проверь сохранение/выбор файлов через Android document providers (SAF), особенно большие DB backups.

## Рабочая копия и GitHub Actions

Текущая рабочая копия пользователя: `D:\src\RMK-local-build`. Для этой разработки всегда использовать ветку `ai/batch-development`; не переключать другие рабочие копии и не вносить изменения в защищённые от этой задачи ветки.

Пример обновления:

```powershell
Set-Location "D:\src\RMK-local-build"
git status --short --branch
git pull --ff-only origin ai/batch-development
```

GitHub Actions — единственное место для обязательных анализа и тестов: `flutter pub get --enforce-lockfile`, OSV-Scanner, `flutter analyze --no-fatal-infos` и `flutter test --reporter expanded --timeout=30s`. Job ограничен 20 минутами. В CI APK не собирается. Проверяй завершённый workflow и SHA коммита, а не только отдельный зелёный шаг.

Release APK собирается через подключённый компьютер только после успешного CI. После сборки APK загружается в GitHub и публикуется ссылка на скачивание.

Перед установкой APK поверх приложения сравни applicationId и сертификат подписи. Не удаляй приложение и не очищай данные ради установки несовместимой сборки.
