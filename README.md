<p align="center"><img src="assets/banner.png" alt="Hexarium"></p>

<p align="center"><b>English</b> · <a href="README.ru.md">Русский</a></p>

<p align="center">
  <img alt="GPL-2.0" src="https://img.shields.io/badge/license-GPL--2.0-ff9a3d">
  <img alt="iPhone arm64" src="https://img.shields.io/badge/host-iPhone%20arm64-3a54be">
  <a href="../../actions/workflows/hexarium.yml"><img alt="Engine build" src="../../actions/workflows/hexarium.yml/badge.svg"></a>
</p>

**Hexarium** is an attempt to run the real iOS 6 inside an ordinary app on a modern iPhone: no jailbreak, no flashing, no downgrade, no computer nearby.

It is not a theme or a recreated interface. The app contains an emulated iPhone 4, and iOS 6 boots on that, from firmware you prepare yourself.

> [!NOTE]
> **Beta.** iOS 6.1.3 boots to the Home Screen; Settings, Cydia and Wi-Fi work. Games (OpenGL ES 2.0), app installing and the shared folder are still being tested, and there is no sound yet.

## Progress

| Stage | State |
| --- | --- |
| Engine builds for iPhone (arm64) | ✅ done |
| JIT through StikDebug (iOS 27 tested, iOS 17.4–18 supported) | ✅ tested |
| App: screen, touch, floating button menu, firmware picker, settings | ✅ done |
| iOS 6.1.3 boots to the Home Screen, Settings and Cydia work | ✅ tested |
| Wi-Fi (network inside iOS 6) | ✅ works |
| Clipboard between iPhone and iOS 6, shared folder (iFile) | 🧪 testing |
| Multi-touch (pinch, two fingers) | 🧪 testing |
| OpenGL ES 2.0 for games | 🧪 testing |
| Installing IPA and DEB from the app | 🧪 testing |
| Sound | ⏳ later |

## How to install

**You need:** an iPhone on iOS 17.4 or later (tested on iOS 27), a free Apple ID, [SideStore](https://sidestore.io) or [LiveContainer](https://github.com/LiveContainer/LiveContainer), and [StikDebug](https://github.com/StephenDev0/StikDebug) with its pairing file set up. The iPhone 4 iOS 6 firmware is prepared by [Chestnut](https://github.com/blake-lucas/Chestnut) on a computer, from your own firmware file.

1. **Download** `Hexarium-0.N.ipa` from [Releases](https://github.com/loposlops/hexarium/releases).
2. **Install** it with SideStore, or add it to LiveContainer.
3. **Prepare the firmware.** Create an iPhone 4 device with iOS 6 in Chestnut. Find that device's folder: it holds `kboot.bin` and a `nand` folder. Copy the whole folder to your iPhone: Files → On My iPhone → Hexarium (or anywhere in Files).
4. **Turn on JIT.** Open StikDebug and enable JIT for Hexarium. If Hexarium is inside LiveContainer, launch it there with JIT. Without JIT the emulator won't start.
5. **Launch.** In Hexarium tap "Choose firmware folder", pick the folder from step 3, then tap "Start iPhone 4". The first boot takes longer than later ones.

**Controls.** The floating hexagon button opens a menu: Home, power, volume, paste text from your iPhone, shared folder, log and settings. You can drag the button around.

**Installing apps.** Floating button → "Install IPA or DEB" (or in Settings). An IPA goes to /Applications, a DEB is installed with dpkg (needs Cydia). App Store apps must be decrypted.

**Shared folder.** Files in Files → Hexarium → Shared show up inside iOS 6 at `/var/mobile/Media/Hexarium` (visible in iFile), and the other way round. You can also put an `.ipa` there and install it with iFile.

**Cydia says "certificate is invalid".** iOS 6 has outdated root certificates. In Safari inside iOS 6 open `http://tlsroot.litten.ca` (Hanabi's Updated Root CA's) and install the "Signed iOS Bundle".

**If something goes wrong.** Turn off Low Power Mode: it slows the emulator down a lot. If it freezes or crashes, open Settings → Log and attach it to an [issue](https://github.com/loposlops/hexarium/issues).

## How it works

```mermaid
flowchart LR
    A["Modern iPhone"] --> B["Hexarium app"] --> C["qemu-ios engine"] --> D["Emulated iPhone 4"] --> E["iOS 6"]
```

- **CPU.** iOS 6 is 32-bit and modern iPhones cannot run 32-bit code, so the engine translates it on the fly.
- **JIT.** Translation needs permission to run generated code. iOS only allows that while a debugger is attached, which is what StikDebug is for.
- **Graphics.** The engine passes the guest's OpenGL ES calls to ANGLE, which draws them on the phone's GPU through Metal.

## Building

You do not need a Mac: GitHub Actions builds every change. Logs and the result are in the **Actions** tab, in the `Hexarium` archive.

On a Mac with Xcode:

```sh
brew install pkgconf
python3 -m venv venv && source venv/bin/activate
pip install meson ninja packaging distlib setuptools
bash build-engine.sh
```

## Firmware

Apple firmware is **not included and never will be**: it belongs to Apple. Please do not post it here, in issues or in pull requests.

## Built on

| Project | Authors | What we use | License |
| --- | --- | --- | --- |
| [qemu-ios](https://github.com/samhenrigold/qemu-ios), [Chestnut fork](https://github.com/blake-lucas/qemu-ios) | samhenrigold, blake-lucas and contributors | the engine: old iPhone emulation and its iOS host code | GPL-2.0 |
| [QEMU](https://www.qemu.org) | Fabrice Bellard and the QEMU team | the base of the engine | GPL-2.0 |
| [UTM](https://github.com/utmapp/UTM) | UTM contributors | reference for building QEMU for iOS | Apache-2.0 |
| [libslirp](https://gitlab.freedesktop.org/slirp/libslirp) | libslirp contributors | networking | BSD-3-Clause |
| [ANGLE](https://github.com/google/angle) | The ANGLE Project Authors | OpenGL ES on top of Metal | BSD-3-Clause |
| [Nettle](https://www.lysator.liu.se/~nisse/nettle/) | Niels Möller and contributors | encryption of the iPhone 4 storage | LGPL-3.0-or-later / GPL-2.0-or-later |
| [GLib](https://gitlab.gnome.org/GNOME/glib) | the GNOME Project | system library | LGPL-2.1-or-later |
| [Pixman](https://www.pixman.org) | Pixman contributors | image handling | MIT |

## License

[GNU GPL version 2](LICENSE), like the engine. In short: use, study, change and share it, but anyone who gets the app must also be able to get its source under the same terms.

Not affiliated with Apple. iPhone and iOS are trademarks of their owners. QEMU is a trademark of Fabrice Bellard.
