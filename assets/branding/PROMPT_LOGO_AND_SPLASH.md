# LZakup — промпты для графики приложения

Здесь будут храниться исходные изображения для оформления приложения LZakup. Сами сгенерированные изображения можно добавить в эту папку после проверки.

## Что сгенерировать

Лучше создать **два отдельных изображения**: иконку приложения и иллюстрацию загрузочного экрана. Не проси генератор объединять их в один коллаж.

### 1. Иконка приложения

Рекомендуемое имя файла после генерации: `lzakup_icon.png`

**Prompt (лучше отправлять генератору на английском):**

> Design a premium, minimalist Android app icon for **LZakup**, a practical purchasing, shopping-list, and supplies-management app.
>
> Create a bold, instantly recognizable symbol combining an open cardboard package or sturdy shopping basket with a clear checkmark. The symbol should communicate organized purchasing, items received, and reliability.
>
> Visual identity: deep navy blue, clean white, and one restrained fresh green accent for the checkmark. Modern geometric vector artwork, balanced proportions, crisp edges, strong contrast, simple silhouette, professional productivity-app aesthetic. It must remain legible at very small launcher-icon sizes.
>
> Composition: centered symbol, generous safe margins, square 1:1 canvas. Keep important elements inside the central safe area so Android launcher masks (circle, squircle, rounded square) will not crop them.
>
> No text, no letters, no numbers, no watermark, no mockup, no phone frame, no tiny details, no external shadow. Deliver one finished icon image, not a sheet of variations.
>
> If transparency is supported, provide a clean transparent-background foreground version as an additional output; otherwise use the solid navy background.

**Ожидаемый формат:** PNG, квадрат 1024×1024 или больше. Если генератор поддерживает прозрачность, полезно дополнительно сохранить вариант с прозрачным фоном. Для Android adaptive icon итоговые foreground/background assets при необходимости подготовим отдельно.

### 2. Иллюстрация загрузочного экрана (splash screen)

Рекомендуемое имя файла после генерации: `lzakup_splash.png`

**Prompt (лучше отправлять генератору на английском):**

> Create a calm, polished vertical splash-screen illustration for **LZakup**, an Android purchasing and supplies-management app. It must visually match a minimalist icon built around an open package or shopping basket and a green checkmark.
>
> Canvas: portrait 9:16 composition, designed for a 1080×1920 mobile screen. Use a deep navy-blue background with a very subtle tonal gradient. In the central area, place a large, elegant white line-art or simple geometric illustration of an open cardboard package / organized shopping basket, with a restrained fresh-green checkmark. Add only a few subtle, orderly geometric accents suggesting inventory and organization; keep the screen spacious and uncluttered.
>
> Professional, modern, trustworthy productivity-app style. Crisp vector-like forms, high contrast, restrained colors, no photorealism, no busy textures. Keep the main illustration within the central 60% of the canvas and leave generous empty space near the top and bottom for the operating system's status/navigation areas and app layout.
>
> **Do not render any text, letters, numbers, logos made from typography, buttons, UI mockups, phone frames, or watermarks.** The app name and any loading indicator will be added by the application itself, so preserve clear negative space for them.
>
> Deliver one finished portrait background illustration, not a collage or a presentation mockup.

**Ожидаемый формат:** PNG, вертикальный 9:16, желательно 1080×1920 или больше. Это иллюстрация/фон, а не готовый экран приложения: название и системные отступы добавим средствами Flutter, чтобы текст не получился искажённым и корректно отображался на разных устройствах.

## Как добавить готовые изображения

1. Сгенерируй и скачай изображения в PNG.
2. Проверь, что на них нет случайных букв, водяных знаков и артефактов.
3. Положи файлы в эту папку с именами:
   - `assets/branding/lzakup_icon.png`
   - `assets/branding/lzakup_splash.png`
4. Загрузи их в GitHub в папку `assets/branding/` или сообщи, когда файлы будут готовы.

**Важно:** пока изображения не добавлены и не проверены, приложение не меняется. После получения файлов отдельно подключим иконку Android и splash screen, обновим конфигурацию Flutter и проверим результат на телефоне.
