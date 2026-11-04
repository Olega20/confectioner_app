# ARCHITECTURE.md — архитектура Confectioner

## 1. Назначение

Приложение предназначено для самостоятельной работы кондитера и сотрудника производственного цеха. Главный экран LZakup и функции закупок в точку входа не включены.

## 2. Слои

- UI и навигация производственного процесса: lib/features/production_workplace/.
- Тема Material 3: lib/app_theme.dart.
- SQLite: lib/data/database_helper.dart.
- Интеграция с МойСклад: lib/features/moysklad/moysklad_api_client.dart.
- Общие элементы интерфейса: lib/widgets/lzakup_date_picker.dart и lib/features/purchases/quantity_keyboard.dart.
- Поиск по каталогу МойСклад: lib/utils/smart_search.dart.

## 3. Производственный модуль

Основные компоненты:
- production_workplace_page.dart — профиль сотрудника и входы в рабочие разделы.
- production_templates_page.dart, production_favorites_page.dart, production_processing_page.dart, production_writeoff_page.dart — подборки, производство, переработка и списания.
- production_entry_page.dart — ввод и подтверждение количеств.
- production_calendar_page.dart — история работ и отчётность.
- production_workplace_repository.dart — локальные данные.
- production_workplace_sync_service.dart — синхронизация записей с МойСклад.
- production_workplace_settings_page.dart — настройки сотрудника, организации, складов и канала отчёта.

## 4. SQLite

Имя файла БД: confectioner.db. Начальная версия схемы: 1.

Таблицы:
- app_settings — профиль, настройки приложения и рабочего места.
- production_templates.
- production_template_items.
- production_records.
- production_record_items.
- production_reports.
- moysklad_api_logs — диагностические записи API.

Индексы и внешние ключи создаются при первом запуске. Для новой установки используется отдельный Android applicationId, поэтому старый файл zakupki.db не переиспользуется автоматически.

## 5. МойСклад

- API: Remap 1.2.
- Токен: FlutterSecureStorage, ключ moysklad_access_token.
- Настройки организации и складов для рабочего места хранятся в app_settings.
- Диагностический журнал ограничен последними 500 записями.
- Производственная синхронизация создаёт/обновляет документы только после подтверждения пользователя в приложении.

## 6. Android

- namespace/applicationId: com.olega20.confectioner_app.
- Название в launcher: Confectioner.
- Минимальная и целевая версии SDK определяются Flutter Gradle Plugin.

## 7. Зависимости

Основные зависимости производственного приложения: sqflite, path, flutter_secure_storage, share_plus, url_launcher и flutter_localizations. В pubspec на переходном этапе сохранены некоторые пакеты исходного приложения, пока не удалены все неиспользуемые исходники LZakup; их окончательное сокращение требует отдельного анализа.

## 8. Проверки

GitHub Actions выполняет flutter pub get и flutter analyze. Тесты и сборка APK в CI не запускаются. Android APK собирается локально после успешного анализа.
