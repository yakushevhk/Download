# SwiftLoad

Нативный macOS-аналог Free Download Manager, написанный на Swift/SwiftUI.

## Что уже есть

- многопоточные HTTP/HTTPS-загрузки через Range-сегменты;
- автоматическая докачка после паузы, ошибки или перезапуска приложения;
- очередь, приоритеты, лимит одновременных загрузок;
- категории, автоматическое определение категории по типу файла и раскладывание по папкам;
- глобальный лимит скорости, общий для всех сегментов;
- HTTP/HTTPS/SOCKS5-прокси для HTTP-загрузок и внешних движков;
- планировщик по времени суток;
- мониторинг буфера обмена и drag-and-drop ссылок/`.torrent`-файлов;
- пакетное добавление списка URL;
- определение размера, MIME-типа и имени файла из `Content-Disposition`;
- проверка SHA-256 после загрузки;
- пользовательские HTTP-заголовки, User-Agent и Referer;
- автоматические повторы сетевых ошибок и fallback в один поток, если сервер врёт о Range;
- импорт/экспорт списка загрузок;
- скачивание целых сайтов с рекурсивным обходом страниц и ассетов;
- FTP/FTP-resume через системный `curl`;
- magnet-ссылки и локальные `.torrent`-файлы через `aria2c` с докачкой control-файлов aria2 и публичными fallback-трекерами;
- выбор времени раздачи torrent после завершения;
- загрузка видео с YouTube/Vimeo/TikTok/Archive.org и других сайтов через `yt-dlp`;
- выбор формата/качества видео: лучшее, MP4, до 1080p/720p или только аудио;
- локальный HTTP API для удалённого управления;
- браузерное расширение для передачи ссылок в приложение;
- автономное сохранение состояния в Application Support;
- запрет сна Mac во время активных загрузок;
- светлая/тёмная/системная тема, компактный список и скорость в меню-баре;
- уведомления macOS о завершении или ошибке загрузки.

## Сборка и запуск

Требуется macOS с Xcode 26+ и `xcodegen`:

```sh
brew install xcodegen
./scripts/build.sh
open "$HOME/Library/Developer/Xcode/DerivedData/SwiftLoad-"*/Build/Products/Debug/SwiftLoad.app
```

Пакет Release-сборки:

```sh
./scripts/package.sh
# результат: dist/SwiftLoad-macOS.zip
```

## Тесты

```sh
./scripts/test.sh
```

Интеграционные тесты поднимают локальный HTTP-сервер с Range-запросами и проверяют:

- многопоточное скачивание и SHA-256 результата;
- паузу/возобновление без повреждения файла;
- очередь с лимитом одновременных загрузок;
- восстановление состояния после перезапуска;
- Content-Disposition и пользовательское имя файла;
- локальный API добавления/списка/управления;
- импорт/экспорт;
- скачивание сайта;
- видео через yt-dlp, если он установлен;
- FTP через curl с контрольным SHA-256;
- flaky/no-range/unknown-length/redirect/duplicate/proxy/custom-header edge cases;
- автоматический retry/resume после обрыва соединения;
- fallback в один поток при сервере, который объявляет, но не выполняет Range;
- persistence новых настроек вида/прокси/уведомлений.

## Torrent и видео

Для полного режима установите внешние движки:

```sh
brew install aria2 yt-dlp ffmpeg
```

Их можно установить и из настроек приложения, если Homebrew уже есть. HTTP/HTTPS-загрузки полностью нативные и не требуют внешних утилит.

## Браузерное расширение

Исходники лежат в `BrowserExtension/`.

Chrome/Edge:

1. открыть `chrome://extensions`;
2. включить Developer mode;
3. выбрать Load unpacked;
4. указать папку `BrowserExtension`.

Расширение добавляет пункт контекстного меню «Скачать через SwiftLoad» и умеет перехватывать обычные загрузки браузера после включения переключателя в popup. Для Safari папку можно конвертировать через `xcrun safari-web-extension-converter`.

## Локальный API

Слушает только `127.0.0.1`, порт по умолчанию `46123`.

```sh
curl http://127.0.0.1:46123/ping

curl -X POST http://127.0.0.1:46123/downloads \
  -H 'Content-Type: application/json' \
  -d '{"url":"https://example.com/file.zip","fileName":"file.zip","category":"Прочее","parts":4,"checksumSHA256":"…"}'

curl http://127.0.0.1:46123/downloads
curl -X POST http://127.0.0.1:46123/downloads/<uuid>/pause
curl -X POST http://127.0.0.1:46123/downloads/<uuid>/resume
curl -X POST http://127.0.0.1:46123/downloads/<uuid>/cancel
curl -X POST http://127.0.0.1:46123/downloads/<uuid>/restart
```

## Структура

- `Sources/SwiftLoadCore` — модель, очередь, сегментированный HTTP-движок, планировщик, API, сайт-копировщик, внешние движки;
- `Sources/SwiftLoad` — SwiftUI-приложение;
- `BrowserExtension` — браузерная интеграция;
- `Tests/SwiftLoadCoreTests` — unit/integration-тесты;
- `TestServer/range_server.py` — локальный Range/веб тест-сервер;
- `scripts` — сборка, тесты, упаковка.
