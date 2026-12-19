<p align="center"><img src="assets/banner.png" alt="Hexarium"></p>

<p align="center"><a href="README.md">English</a> · <b>Русский</b></p>

<p align="center">
  <img alt="GPL-2.0" src="https://img.shields.io/badge/license-GPL--2.0-ff9a3d">
  <img alt="iPhone arm64" src="https://img.shields.io/badge/host-iPhone%20arm64-3a54be">
  <a href="../../actions/workflows/hexarium.yml"><img alt="Engine build" src="../../actions/workflows/hexarium.yml/badge.svg"></a>
</p>

**Hexarium** – попытка запустить настоящую iOS 6 внутри обычного приложения на современном айфоне: без джейлбрейка, прошивки, даунгрейда и компьютера рядом.

Это не тема и не копия интерфейса. Внутри приложения работает эмулятор iPhone 4, а на нём загружается iOS 6 из прошивки, которую вы готовите сами.

> [!WARNING]
> Проект в самом начале. **Запустить iOS 6 с его помощью пока нельзя.** Движок уже собирается под айфон, JIT работает, дальше само приложение.

## Что готово

| Этап | Состояние |
| --- | --- |
| Сборка движка под iPhone (arm64) | ✅ готово |
| JIT через StikDebug (проверен на iOS 27, есть поддержка iOS 17.4–18) | ✅ проверен |
| Приложение: экран, касания, плавающая кнопка-меню, выбор прошивки, настройки | ✅ готово |
| iOS 6.1.3 загружается до рабочего стола, работают Настройки и Cydia | ✅ проверено |
| Wi-Fi (сеть внутри iOS 6) | ✅ работает |
| Буфер обмена между iPhone и iOS 6, общая папка (iFile) | 🧪 проверяется |
| OpenGL ES 2.0 для игр | 🧪 проверяется (0.8) |
| Установка IPA из приложения | ⏳ позже |
| Звук | ⏳ позже |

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
