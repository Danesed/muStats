<div align="center">

<img src="docs/icon.png" alt="μStats app icon" width="128">

<h1>μStats</h1>

A lightweight system monitor for the Mac menu bar.

[![Website](https://img.shields.io/badge/website-danesed.github.io%2FmuStats-blue)](https://danesed.github.io/muStats/)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black?logo=apple)](#install)
[![Apple silicon and Intel](https://img.shields.io/badge/Apple%20silicon%20%2B%20Intel-universal-black)](#install)
[![Homebrew](https://img.shields.io/badge/brew-danesed%2Ftap%2Fmustats-orange?logo=homebrew)](#install)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
![Status: alpha](https://img.shields.io/badge/status-alpha-yellow)

<picture>
  <source media="(prefers-color-scheme: light)" srcset="docs/screenshots/hero-light.png">
  <img src="docs/screenshots/hero.png" alt="μStats: rings in the menu bar and the panel with the Now, Chip and Tools views" width="880">
</picture>

</div>

μStats shows CPU, memory, GPU, network, disk, battery, temperature and processes in the
menu bar. Click it to open a panel with details, history and the processes behind each
number.

## Install

```sh
brew install --cask danesed/tap/mustats
```

Or download [muStats.dmg](https://github.com/Danesed/muStats/releases/latest/download/muStats.dmg),
open it and drag μStats to Applications.

μStats is not notarized by Apple yet, so macOS blocks the first launch of the
downloaded app. Open it once, then go to **System Settings > Privacy & Security** and
click **Open Anyway**, or run:

```sh
xattr -dr com.apple.quarantine /Applications/muStats.app
```

Homebrew does this for you. Updates arrive through the app and are verified with the
project's own signing key.

Requires macOS 14 (Sonoma) or later. One download runs on Apple silicon and on Intel
Macs. The Intel build has been tested on one Intel Mac, with macOS 15 Sequoia: if yours
behaves differently, please [open an issue](https://github.com/Danesed/muStats/issues).

## Features

- **Menu bar:** 18 metrics as rings, bars, text, graphs or indicators, in one item or
  several.
- **Panel:** each module with its details, history from 5 minutes to 30 days, and the apps
  that use the most CPU, memory, disk or energy. Choose the modules and their order.
- **Status line:** says what is high and which app causes it, for example "Memory pressure
  88%, usually 23%, Google Chrome 8.2 GB".
- **What is usual:** μStats compares each reading with the same hour of the last 30 days on
  this Mac.
- **Apps, not processes:** one row per app, with its helpers added up. A letter shows which
  cores it runs on. Quit it, force quit it, or move it to the efficiency cores, once or
  each time it opens.
- **Who uses the network:** the apps that download and upload now, with the speed of each.
- **Today:** the last 24 hours of CPU, with the notable moments marked.
- **Chip:** a drawing of your processor, from M1 to M6, lit by its real load. The position
  of the blocks is illustrative.
- **Alerts:** CPU, memory, temperature, battery and disk, only when a condition lasts.
- **Command line:** `mustats status`, `mustats top`, JSON output for scripts.
- **Languages:** English and Italian.

## Tools

A tab in the panel, with a tile for each tool. Move and resize the tiles in Settings > Tools.

| Tool | What it does | Needs |
| --- | --- | --- |
| **Keep Awake** | From 15 minutes to Always, or until an app quits. Also with the lid closed: it stops at 20% battery or if the Mac gets hot. | Helper, for the closed lid |
| **Fans** | Speed from Auto to Max. | Apple silicon, helper |
| **Monitor** | Brightness and volume of external monitors. | Apple silicon, DDC/CI |
| **Sound by App** | A volume for each app that is playing, and where it plays: the Mac, a monitor or headphones. | System Audio Recording permission |
| **Microphone** | Mutes every microphone, shows which app is using one, and lets you choose one for each app. Sets the level, and can lock it so that apps do not change it. | macOS 14.4, for the choice by app |
| **Eject Disks** | Ejects external disks and names the app that blocks one. | |
| **USB-C Cable** | Speed and power of each connected cable, and the speed of each device on a hub. | Apple silicon |
| **Blocked Shortcuts** | Appears when an app has Secure Input on, and names it. Shortcuts of other apps can fail then. | |

You install the helper once, with your password, and can remove it at any time. μStats
never records sound. A small pill in the menu bar shows that a tool is on.

## Extras

A tab in the panel with switches that are only on or off. Choose and reorder them in
Settings > Extras, or hide the tab.

| Switch | What it does |
| --- | --- |
| **Sound Output Order** | A monitor or a dock takes the sound only if it is higher in your list. |
| **Microphone Order** | Headphones become the microphone only if they are higher in your list. |
| **Center Balance** | Left and right stay equal. |
| **Block Music** | Apple Music does not open, also when you press Play. |
| **Hide Desktop Icons** | Uses the setting in System Settings > Desktop & Dock. The files stay in the Desktop folder. |
| **Lock Keyboard** | Turns the keys off so you can clean them. |

## The menu bar

**Default.** CPU, memory and disk as bars, temperature and network as text.

<img src="docs/screenshots/menubar-base.png" alt="Menu bar: CPU, memory and disk bars, temperature, network up and down" height="37">

**Rings.** Up to three readings as concentric rings, on their own or next to other
readouts.

<img src="docs/screenshots/rings/aurora.png" alt="Rings for CPU, memory and disk" height="37">&nbsp;&nbsp;&nbsp;
<img src="docs/screenshots/menubar-rings.png" alt="Rings next to temperature and network" height="37">

**Ring colours.** Six sets, or pick your own colour for each ring in Appearance.

| Aurora | Ocean | Sunset | Neon | Mono | Fitness |
| :---: | :---: | :---: | :---: | :---: | :---: |
| <img src="docs/screenshots/rings/aurora.png" alt="Aurora" height="37"> | <img src="docs/screenshots/rings/ocean.png" alt="Ocean" height="37"> | <img src="docs/screenshots/rings/sunset.png" alt="Sunset" height="37"> | <img src="docs/screenshots/rings/neon.png" alt="Neon" height="37"> | <img src="docs/screenshots/rings/mono.png" alt="Mono" height="37"> | <img src="docs/screenshots/rings/fitness.png" alt="Fitness" height="37"> |

**Other styles.** Graph, mini graph, text with graph, stacked pair and status dots:

<img src="docs/screenshots/menubar-graphs.png" alt="CPU graph, memory pressure mini graph, GPU text and graph, disk read and write, network status dots" height="37">

Icon with text, time left and the battery indicator:

<img src="docs/screenshots/menubar-icons.png" alt="Temperature, fan speed, disk free and uptime with icons, battery time left and battery indicator" height="37">

**Battery and Wi-Fi.** Twelve drawings each, with or without the percentage. On the hotspot of
an iPhone, Wi-Fi shows the two links, as macOS does.

<img src="docs/screenshots/menubar-battery.png" alt="The twelve battery drawings" height="37">

<img src="docs/screenshots/menubar-wifi.png" alt="The twelve Wi-Fi drawings" height="37">

The pills of the tools that are on, here Keep Awake with the lid closed and the fans at
40%:

<img src="docs/screenshots/menubar-tools.png" alt="Tool pills: Keep Awake with the lid closed, 2h 59 left, and the fans at 40%" height="37">

Available metrics: CPU usage, temperature and frequency; memory usage and pressure; GPU;
network up, down or both; Wi-Fi signal; disk activity, free space and usage; battery charge, time
left and power draw; fan speed; uptime.

## The panel

<table>
<tr>
<td width="50%" valign="top">

**Under load**

<img src="docs/screenshots/panel-alert.png" alt="Panel under load: memory pressure 88% with Xcode named, memory breakdown and top processes" width="380">

</td>
<td width="50%" valign="top">

**Today**

<img src="docs/screenshots/panel-today.png" alt="Today view: CPU over the last 24 hours with one event marked" width="380">

**Chip**

<img src="docs/screenshots/panel-chip.png" alt="Chip view: load on performance cores, efficiency cores, GPU and memory" width="380">

</td>
</tr>
<tr>
<td valign="top">

**Tools**

<img src="docs/screenshots/panel-tools.png" alt="Tools: a tile for each tool, with Keep Awake on and the fans at 40%" width="380">

</td>
<td valign="top">

**Quit or move to the efficiency cores**

<img src="docs/screenshots/panel-actions.png" alt="Top Processes asking before it force quits Xcode, Chrome on the efficiency cores" width="380">

</td>
</tr>
<tr>
<td valign="top">

**Menu bar settings**

<img src="docs/screenshots/settings-menubar.png" alt="Menu Bar settings with ring pickers and a live preview" width="420">

</td>
<td valign="top">

**Tools settings**

<img src="docs/screenshots/settings-tools.png" alt="Tools settings: the tools as tiles to move and resize" width="420">

</td>
</tr>
</table>

## Command line

The app binary is also a command-line tool. Homebrew links it as `mustats`.

```sh
mustats status                    # every module, one line each
mustats cpu --json                # one module as JSON
mustats top -n 5 --sort energy    # top processes by energy
mustats watch network             # refresh in place, Ctrl-C to stop
```

Without Homebrew:

```sh
ln -s /Applications/muStats.app/Contents/MacOS/muStats /usr/local/bin/mustats
```

## Privacy

Everything is read locally through Mach, IOKit, sysctl and CoreWLAN. There is no account
and no analytics. The app makes these network requests and no others:

| Request | When |
| --- | --- |
| `captive.apple.com` | While the Network details are open, to measure latency. |
| `api.ipify.org` | Only if you turn on "Look up my public IP address". Off by default. |
| GitHub Releases | When you check for updates. |

## Resource use

Measured on an M4 Pro with the panel closed: 25 MB of memory (`footprint`) and 0.4% of one
core on average over 40 seconds (`ps`). μStats samples only what is on screen, so the
numbers depend on what you show.

## Build from source

Requires Xcode 26 or later, for the macOS 26 SDK.

```sh
git clone https://github.com/Danesed/muStats.git && cd muStats
Scripts/build.sh release
ditto .build/out/Products/Release/muStats.app /Applications/muStats.app
open /Applications/muStats.app
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for tests and code layout, and
[docs/RELEASING.md](docs/RELEASING.md) for signing, updates and the Homebrew tap.

## Feedback

Bugs and requests go on the [issue tracker](https://github.com/Danesed/muStats/issues).

## Support

μStats is free and open source, and it stays that way. If it earns a place in your menu
bar, [star it on GitHub](https://github.com/Danesed/muStats): stars are how other people
find it.

## Credits

Forked from [AirStats](https://github.com/byrencheema/airstats), Copyright (c) 2026 Byren
Cheema, MIT License.

Updates use [Sparkle](https://sparkle-project.org).

## License

MIT. See [LICENSE](LICENSE).
