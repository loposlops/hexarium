<p align="center"><img src="assets/banner.png" alt="Hexarium"></p>

<p align="center"><a href="README.md">English</a> · <b>Русский</b></p>

<p align="center">
  <img alt="GPL-2.0" src="https://img.shields.io/badge/license-GPL--2.0-ff9a3d">
  <img alt="iPhone arm64" src="https://img.shields.io/badge/host-iPhone%20arm64-3a54be">
  <a href="../../actions/workflows/hexarium.yml"><img alt="Engine build" src="../../actions/workflows/hexarium.yml/badge.svg"></a>
</p>

**Hexarium** – попытка запустить настоящую iOS 6 внутри обычного приложения на современном айфоне: без джейлбрейка, прошивки, даунгрейда и компьютера рядом.

Это не тема и не копия интерфейса. Внутри приложения работает эмулятор iPhone 4, а на нём загружается iOS 6 из прошивки, которую вы готовите сами.

> [!NOTE]
> **Бета.** iOS 6.1.3 загружается до рабочего стола, работают Настройки, Cydia и Wi-Fi. Игры (OpenGL ES 2.0), установка приложений и общая папка ещё проверяются, звука пока нет.

## Что готово

| Этап | Состояние |
| --- | --- |
| Сборка движка под iPhone (arm64) | ✅ готово |
| JIT через StikDebug (проверен на iOS 27, есть поддержка iOS 17.4–18) | ✅ проверен |
| Приложение: экран, касания, плавающая кнопка-меню, выбор прошивки, настройки | ✅ готово |
| iOS 6.1.3 загружается до рабочего стола, работают Настройки и Cydia | ✅ проверено |
| Wi-Fi (сеть внутри iOS 6) | ✅ работает |
| Буфер обмена между iPhone и iOS 6, общая папка (iFile) | 🧪 проверяется |
| Мультитач (щипок, два пальца) | 🧪 проверяется |
| OpenGL ES 2.0 для игр | 🧪 проверяется |
| Установка IPA и DEB из приложения | 🧪 проверяется |
| Звук | ⏳ позже |

## Как установить

**Что нужно:** iPhone с iOS 17.4 или новее (проверено на iOS 27), бесплатный Apple ID, [SideStore](https://sidestore.io) или [LiveContainer](https://github.com/LiveContainer/LiveContainer), [StikDebug](https://github.com/StephenDev0/StikDebug) с настроенным файлом сопряжения. Прошивку iPhone 4 с iOS 6 готовит [Chestnut](https://github.com/blake-lucas/Chestnut) на компьютере, из вашей собственной прошивки.

1. **Скачайте** `Hexarium-0.N.ipa` со страницы [Releases](https://github.com/loposlops/hexarium/releases).
2. **Установите** его через SideStore или добавьте в LiveContainer.
3. **Подготовьте прошивку.** Создайте в Chestnut устройство iPhone 4 с iOS 6. Найдите папку этого устройства: в ней лежат `kboot.bin` и папка `nand`. Скопируйте всю папку на iPhone: в «Файлы» → «На iPhone» → Hexarium (или в любое место в «Файлах»).
4. **Включите JIT.** Откройте StikDebug и включите JIT для Hexarium. Если Hexarium стоит в LiveContainer, запустите его там с JIT. Без JIT эмулятор не запустится.
5. **Запустите.** В Hexarium нажмите «Выбрать папку с прошивкой», укажите папку из шага 3 и нажмите «Запустить iPhone 4». Первая загрузка идёт дольше обычного.

**Управление.** Плавающая шестиугольная кнопка открывает меню: «Домой», питание, громкость, вставка текста с вашего iPhone, общая папка, журнал и настройки. Кнопку можно перетаскивать.

**Установка приложений.** Плавающая кнопка → «Установить IPA или DEB» (или в настройках). IPA ставится в /Applications, DEB через dpkg (нужна Cydia). Приложения из App Store должны быть расшифрованы.

**Общая папка.** Файлы из «Файлы» → Hexarium → Shared появляются внутри iOS 6 в `/var/mobile/Media/Hexarium` (видно в iFile), и наоборот. Через неё тоже можно ставить `.ipa` с помощью iFile.

**Cydia пишет «certificate is invalid».** В iOS 6 устаревшие корневые сертификаты. Откройте в Safari внутри iOS 6 `http://tlsroot.litten.ca` (Hanabi's Updated Root CA's) и установите «Signed iOS Bundle».

**Если что-то не так.** Выключите режим энергосбережения: с ним эмулятор заметно тормозит. Если зависло или вылетело, откройте «Настройки» → «Журнал» и приложите его к [Issue](https://github.com/loposlops/hexarium/issues).

## Как это устроено

```mermaid
flowchart LR
    A["Современный iPhone"] --> B["Приложение Hexarium"] --> C["Движок qemu-ios"] --> D["Эмулятор iPhone 4"] --> E["iOS 6"]
```

- **Процессор.** iOS 6 32-битная, а новые айфоны такой код не выполняют, поэтому движок переводит его на лету.
- **JIT.** Для перевода нужно право запускать созданный на ходу код. iOS даёт его только при подключённом отладчике, для этого и нужен StikDebug.
- **Графика.** Движок передаёт команды OpenGL ES библиотеке ANGLE, а она рисует их на графическом чипе через Metal.

## Сборка

Мак не нужен: каждое изменение собирает GitHub Actions. Журналы и результат лежат во вкладке **Actions**, в архиве `Hexarium`.

Если Мак с Xcode есть:

```sh
brew install pkgconf
python3 -m venv venv && source venv/bin/activate
pip install meson ninja packaging distlib setuptools
bash build-engine.sh
```

## Прошивка

Прошивки Apple здесь **нет и не будет**: она принадлежит Apple. Не выкладывайте её сюда, в Issues и в Pull Requests.

## На чём основано

| Проект | Авторы | Что берём | Лицензия |
| --- | --- | --- | --- |
| [qemu-ios](https://github.com/samhenrigold/qemu-ios), [форк Chestnut](https://github.com/blake-lucas/qemu-ios) | samhenrigold, blake-lucas и участники | сам движок: эмуляция старых айфонов и заготовка под iOS | GPL-2.0 |
| [QEMU](https://www.qemu.org) | Fabrice Bellard и команда QEMU | основа движка | GPL-2.0 |
| [UTM](https://github.com/utmapp/UTM) | участники UTM | пример сборки QEMU под iOS | Apache-2.0 |
| [libslirp](https://gitlab.freedesktop.org/slirp/libslirp) | участники libslirp | сеть | BSD-3-Clause |
| [ANGLE](https://github.com/google/angle) | авторы ANGLE | OpenGL ES поверх Metal | BSD-3-Clause |
| [Nettle](https://www.lysator.liu.se/~nisse/nettle/) | Niels Möller и участники | шифрование памяти iPhone 4 | LGPL-3.0-or-later / GPL-2.0-or-later |
| [GLib](https://gitlab.gnome.org/GNOME/glib) | проект GNOME | системная библиотека | LGPL-2.1-or-later |
| [Pixman](https://www.pixman.org) | участники Pixman | работа с картинкой | MIT |

## Лицензия

[GNU GPL версии 2](LICENSE), как и у движка. Коротко: можно пользоваться, изучать, менять и делиться, но вместе с приложением нужно давать его исходный код на тех же условиях.

Проект не связан с Apple. iPhone и iOS – товарные знаки своих владельцев. QEMU – товарный знак Fabrice Bellard.
