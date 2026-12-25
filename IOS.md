# Arivelna для iPhone

[К проекту](README.md) · [Руководство](GUIDE.md) · [Версия для Mac](MAC.md)

Понадобятся Mac с Xcode 27 и поддержкой версии iOS на телефоне, iPhone с iOS 27 или новее и включённым кодом-паролем, кабель с передачей данных и Apple Account.

## Подготовка

В корне проекта выполните следующие команды. Вторая соберёт TDLib и OpenSSL для iPhone и симулятора на Apple Silicon. Если обе библиотеки уже есть в `Vendor/lib`, этот шаг можно пропустить.

```bash
brew install cmake gperf
./Scripts/build-tdlib.sh
```

## Установка через Xcode

1. Откройте [Arivelna.xcodeproj](./Arivelna.xcodeproj) и войдите в **Xcode → Settings → Apple Accounts**.
2. Выберите цель **Arivelna** в списке **TARGETS**. В **Signing & Capabilities** включите **Automatically manage signing** и выберите свою команду **Team**. Подойдёт бесплатная **Personal Team**. Если `local.quietgram.client` занят, задайте уникальный **Bundle Identifier**.
3. Подключите разблокированный iPhone к Mac и подтвердите доверие. Выберите свой iPhone рядом со схемой **Arivelna**. Если устройство ещё не сопряжено, откройте **Manage Devices** и завершите сопряжение в **Device Hub**.
4. На iPhone откройте **Настройки → Конфиденциальность и безопасность → Режим разработчика**. Включите режим, перезагрузите телефон и подтвердите включение после перезапуска. В Xcode нажмите **⌘R**. [Установка через Xcode](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices) · [Режим разработчика](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device)
5. Получите **API ID** и **API hash** в разделе **API development tools** на [my.telegram.org](https://my.telegram.org/apps). Введите их на первом экране Arivelna. Одной пары достаточно для всех аккаунтов. [Как получить ключи Telegram](https://core.telegram.org/api/obtaining_api_id)
6. Нажмите **Добавить аккаунт**, проверьте профиль устройства и войдите по номеру телефона. Повторите для остальных аккаунтов.

Срок действия бесплатного профиля Personal Team — семь дней. Чтобы обновить подпись, подключите iPhone и повторно нажмите **⌘R** с той же командой и тем же Bundle Identifier. Ранее установленная версия Xgram обновляется поверх с идентификатором `local.quietgram.client`. [Срок действия профиля Apple](https://developer.apple.com/help/account/basics/about-your-developer-account)

Для сборки из публичного репозитория введите собственные данные Telegram в приложении. Настройки подписи можно задать локально в файле `LocalSigning.xcconfig`, который исключён из Git.

## Тесты

Выберите симулятор iPhone и нажмите **⌘U**. Для проверки входа и обмена сообщениями нужен отдельный тест с аккаунтом Telegram.
