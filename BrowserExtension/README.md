# SwiftLoad Connector

Браузерное расширение для передачи загрузок в SwiftLoad через локальный API `127.0.0.1:46123`.

## Chrome / Edge / Chromium

1. Откройте `chrome://extensions`.
2. Включите Developer mode.
3. Нажмите Load unpacked и выберите эту папку.
4. Держите SwiftLoad запущенным.

Возможности:

- пункт контекстного меню «Скачать через SwiftLoad» для ссылок, видео, аудио, картинок и страниц;
- кнопка отправки текущей страницы;
- опциональный перехват обычных загрузок браузера.

## Safari

Выполните из родительской папки проекта:

```sh
xcrun safari-web-extension-converter BrowserExtension --project-location SafariExtension
```

Затем откройте созданный Xcode-проект, соберите и включите расширение в настройках Safari.
