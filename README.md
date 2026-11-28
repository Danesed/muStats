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
  <img src="docs/screenshots/hero.png" alt="μStats: rings in the menu bar and the panel with the Now, Today and Chip views" width="880">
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
Macs. The Intel build has not been tested on a real Intel Mac yet: if you try it,
please [open an issue](https://github.com/Danesed/muStats/issues) and say how it went.

## Features

- **Menu bar:** rings, bars, text, graphs and indicators for 17 metrics, in one item or
  several.
- **Panel:** every module with its details, history charts (5 minutes to 30 days) and
  the apps using the most CPU, memory, disk or energy.
- **Summary line:** when something is high, the top of the panel says what and which
  app, for example "Memory pressure 88%, usually 23%, Google Chrome 8.2 GB". When all is
  calm it says what you missed while the panel was closed.
- **This Mac's usual:** μStats learns from 30 days of its own history where this Mac
  normally sits at each hour. Charts draw that range, and a reading far above it is
  pointed out even when it is below every fixed threshold.
- **Apps, not processes:** one row per app with all of its helpers added up, and CPU,
  memory and energy side by side.
- **Forecasts:** how many days until the startup disk is full, and how this Mac changed
  after a macOS update.
- **Today:** CPU over the last 24 hours, with notable moments marked.
- **Chip:** the processor drawn as its package, with every core, the GPU and the memory
  modules lit by their real load.
- **Alerts:** notifications for CPU, memory pressure, temperature, battery and disk,
  sent only when a condition lasts, with a cooldown.
- **Tools:** a tab in the panel, which you can hide.
  - Keep the Mac awake from 15 minutes to Always, with the lid closed too. It stops on
    its own at 20% battery or when the Mac gets hot.
  - Fan speed from Auto to Max, on Apple silicon.
  - Sound by app: one lever per app that is playing, from Mute to 100%. Off by default,
    and with it off nothing runs.
  - The fans and the lid-closed mode go through a small helper you install once with
    your password and can remove at any time. Sound by app asks once for the System
    Audio Recording permission; the sound is never recorded.
  - A small pill in the menu bar for each tool that is on.
- **Act on the culprit:** quit or force quit an app from its row, or move it to the
  efficiency cores to cut heat and fan noise without quitting it. System processes and
  other users' processes are left alone.
- **Command line:** `mustats status`, `mustats top`, JSON output for scripts.
- **Languages:** English and Italian.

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

The pills of the tools that are on, here keep awake with the lid closed and 2h 59 left,
and the fans at 40%:

<img src="docs/screenshots/menubar-tools.png" alt="Tool pills: keep awake with the lid closed, 2h 59 left, and the fans at 40%" height="37">

Available metrics: CPU usage, temperature and frequency; memory usage and pressure; GPU;
network up, down or both; disk activity, free space and usage; battery charge, time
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

<img src="docs/screenshots/panel-tools.png" alt="Tools: keep awake with 2h 43m left, fans at 40%, two apps with their own volume" width="380">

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

<img src="docs/screenshots/settings-tools.png" alt="Tools settings: keep awake with a timer, the fan speed, and sound by app" width="420">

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

Measured on an M4 Pro with the panel closed and the default menu bar: 21 MB of memory
(`footprint`) and 0.5% of one core on average over 20 seconds (`top`). It samples only
what is on screen, so the numbers depend on what you show.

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

μStats is a fork of [AirStats](https://github.com/byrencheema/airstats) by Byren Cheema.
Updates use [Sparkle](https://sparkle-project.org).

## License

MIT. See [LICENSE](LICENSE), which keeps the original AirStats copyright.
