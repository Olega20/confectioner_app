# Локальная разработка (Windows PowerShell)

Проект: D:\src\confectioner_app.

## Получить чистовую ветку

Если ветка ещё не создана локально:

~~~powershell
cd D:\src\confectioner_app
git fetch origin
git switch --track origin/workplace/clean-rebuild
~~~

Если локальная ветка уже существует:

~~~powershell
git switch workplace/clean-rebuild
git pull --ff-only origin workplace/clean-rebuild
~~~

## Проверка

Выполнять по одной команде и проверять полный вывод каждой:

~~~powershell
flutter pub get
flutter test --reporter expanded --timeout 30s
flutter analyze
~~~

После успешных тестов и анализа можно собирать APK:

~~~powershell
flutter build apk --release
~~~

## Важные ограничения

- Не менять com.olega20.confectioner_app.
- Не переключаться на main для работы над этой веткой.
- Не использовать рабочий токен МойСклад в тестах; тесты используют подменный транспорт.
- Release пока использует локальную debug-подпись. Перед широким распространением нужно настроить постоянный keystore и не добавлять его в Git.
- Не считать APK собранным или установленным без фактического результата команды.
