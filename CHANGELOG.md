# Changelog

Each release has up to three groups: New, Improved and Fixed. `Scripts/appcast.py` reads
this file, so the update window and this page always say the same thing. Keep the
headings exactly as they are below.

## 0.3.3

### New

- Sound Output Order and Microphone Order, in Extras. macOS moves to the last device you connect.
  With these on, a device takes over only if it is higher in your list. A device you choose by
  hand stays in use. Put the devices in order in Settings > Extras.
- Center Balance, in Extras: left and right go back to equal when macOS moves the balance.
- Microphone has a level, and a lock that puts it back when an app changes it. You can also choose
  the microphone the Mac uses.
- Blocked Shortcuts, in Tools: when an app has Secure Input on and shortcuts do not work, it says
  which app.

### Improved

- "With Bluetooth headphones, use the Mac's microphone" is now Microphone Order. If it was on, it
  stays on.

## 0.3.2

### New

- Today and Chip have their own settings: choose and reorder what they show.
- Eleven more drawings for the battery in the menu bar, among them a ring, a gauge and a disc,
  with or without the percentage. Choose one in Settings > Menu Bar.
- Wi-Fi in the menu bar, with twelve drawings and the signal as a percentage if you want it. On
  the hotspot of an iPhone it shows the two links, as macOS does. Add it in Settings > Menu Bar.
- The pills of the active tools can be on the left of the readouts.
- Bar, a new style for CPU, GPU, memory and disk: thin and solid. The one with the outline is
  now called Pill.

### Improved

- Settings has one page for each tab of the panel, and all of them work the same way: show
  or hide the tab, then choose and reorder what is in it. Settings > Panel is now
  Settings > Now.
- On macOS 27, the battery in the menu bar looks like the one of the Mac: a solid body, with
  the same bolt. It is yellow in Low Power Mode.
- The icons in the menu bar are bolder. The battery icon beside a number is the battery
  itself, at its charge.
- The gauges under the module rows are thicker and have more room. A mark shows the top of the
  usual range at this hour.
- The gear in the panel opens the settings of the tab you are looking at.

## 0.3.1

### New

- Tools is now a grid of tiles, like Control Center. The round icon turns a tool on or
  off: Keep Awake stays on until you turn it off, and Fans run at full speed. Press the
  rest of the tile to show the slider and choose a time or a speed.
- In Settings > Tools, drag a tile to move it and drag its corner to make it small, medium
  or large. The trackpad taps at each place and each size.
- Extras, a new tab with switches that are only on or off: Block Music, Hide Desktop Icons
  and Lock Keyboard, which was in Tools. Choose and reorder them in Settings > Extras, or
  hide the tab.
- Microphone has your mute shortcut on its tile: click it and press the keys.
- Microphone shows which app is using it, and lets you choose a microphone for each app.
  The Mac switches to it while the app records, and back when it stops. Works with apps
  that use the Mac's microphone. Needs macOS 14.4.
- Today lists the most active processes of the day.

### Improved

- Small text is easier to read, in light and in dark.
- Network keeps DNS, IPv6 and MAC addresses under Details.
- Bluetooth devices in Battery take one line each, orange at 20% or less.
- The sliders of Monitor and Sound by App have no tick marks. The lists in Settings have
  one frame.
- The text in the app is simpler and more direct, in English and in Italian.

## 0.3.0

### New

- Eject Disks, in Tools: when an external disk does not eject, μStats names the app that
  is using it and lets you quit it. Eject All is there for a hub with several disks.
- Monitor, in Tools: brightness and volume of external monitors that accept DDC/CI. Needs
  Apple silicon.
- Microphone, in Tools: one switch mutes every microphone, for every app. A pill in the
  menu bar shows it, and you can give it a shortcut. With Bluetooth headphones, it can
  keep the Mac's microphone in use, so the headphones keep their sound quality.
- Sound by App also chooses where each app plays: the Mac, a monitor or headphones.
- Network lists the apps that use the network now, with the download and upload of each.
- Keyboard Lock, in Tools: turns the keys off so you can clean them. Hold the button on
  screen to unlock. It unlocks by itself after 5 minutes.
- USB-C Cable, in Tools: the speed and power of each connected cable. On a hub or a
  monitor it lists each device with its speed, and the MAC address of a network adapter.
  Needs Apple silicon.
- Keep the Mac awake until an app quits or a process ends.
- Choose and order your tools in Settings > Tools, and the panel modules in Settings >
  Panel: click to show or hide, drag to move.
- Always on Efficiency Cores, in an app's right-click menu: μStats moves the app each time
  it opens.
- A letter beside each app says which cores it runs on: P for performance, E for
  efficiency, S for the super cores of an M5.
- Trackpad feedback: a light tap when you press a button and at each stop of a slider, a
  firm one where the slider lands. Turn it off in Settings > General.

### Improved

- Tools has a new look, with one card for each tool.
- The Chip view draws your own processor, from M1 to M6: its dies, cores, GPU and memory.
- Core names follow the chip. An M5 Max has super and performance cores, and each kind of
  an M6 has its own reading.
- Shorter texts in the whole app, in English and in Italian.
- While μStats learns what is usual for your Mac, the status line says which day it is on.
- The open panel does less work for each reading.
- The moustache in About is redrawn. It has four styles.

### Fixed

- On macOS 15 the panel kept its first height, and an open module had to be scrolled. The
  window now follows its content.
- The Chip view no longer closes μStats on a virtual Mac with an Intel processor.
- On macOS 27.2 Network showed a false MAC address, 02:00:00:00:00:00. It now shows the
  address of the hardware.

## 0.2.7

### Improved

- Battery shows system power consumption (`X W out`) in the panel row instead of the
  net battery balance, and live adapter input (`X W in`) beside the charging state when
  plugged in.

### Fixed

- Panel module rows keep a fixed width for captions and for Network upload/download
  rates so numbers no longer shift horizontally as live readings change.
- Expanded module headers, side-by-side CPU core clusters and two-tile detail grids
  align flush with the panel's right edge, and four-column Disk tile labels no longer
  truncate.
- The panel opens at the height of its content on macOS 15 too. It could open at the
  height it had before, with the list scrolling inside it, and its growth to fit no
  longer climbs a point at a time.
- A copy of μStats run from a build folder no longer adds itself to the login items,
  where macOS opened it in Terminal at every login.

## 0.2.6

### New

- Keep the Mac awake can go on with the lid closed. The Mac keeps running shut, even in
  a bag, and stops on its own at 20% battery or when it gets hot. It needs the helper,
  which now works on every Mac, Intel included.
- The menu bar shows a small pill for each tool that is on: the cup with the time left
  (∞ for Always, filled with the lid closed) and the fan with its share. Settings >
  Menu Bar > Show active tools turns them off, and Icons in the tool pills leaves the
  text alone.

- Top Processes can quit an app or a process, and force quit it after asking, from the
  row's menu or the button that appears on hover. System processes and other users'
  processes are left alone, and a reused process number is never signalled.
- Move to Efficiency Cores, on the same menu, keeps a process running on the efficiency
  cores (background priority on Intel) to cut heat, fan noise and battery use. Every
  process moved goes back when μStats quits, or at the next launch after a crash.
- Sound by app, in Tools: one lever per app that is playing, from Mute to 100%, kept
  for the next time that app plays. It has its own switch, off by default: off, nothing
  about it runs and no permission is asked. On, μStats handles an app's sound only while
  its lever is below 100%. A browser is one app, since its tabs share one sound. macOS
  14.4 or later. macOS asks once for the System Audio Recording permission; the sound
  is never recorded.

### Improved

- Tools has a new look: each tool is a lever on a printed scale, with Always and Auto
  in their own pocket, the end time shown while you drag, and less height.
- Tools and its Settings pane are in Italian.
- μStats offers Update Helper whenever the installed helper is not the one it carries,
  so a fixed helper always reaches you.

### Fixed

- A helper that could not confirm it had turned sleep off now turns it back on, so the
  Mac never stays unable to sleep.

## 0.2.5

### New

- Keep the Mac awake is a slider: 15 minutes to 8 hours, or Always at the far right.
  It starts when you let go and counts down to the second, 2h 59m 59s, with the slider.
- Fan speed is a slider too, on Apple silicon: Auto, 10% to 90% of each fan's range with
  the speed it means in rpm, or Max at the far right. The fans go back to Auto when you
  quit μStats or if the Mac gets hot. The fan helper from 0.2.4 needs Update Helper once.
- On a Force Touch trackpad the sliders tick at every step and click at both ends.
- Settings has a Tools pane with the same two sliders, and the fan helper's set up and
  removal.
- Panel > Tabs can hide the Tools tab. A tool you turned on stays on while the tab is
  hidden.

### Improved

- The desktop widgets are gone, with their Settings pane. μStats no longer installs a
  widget extension, and the app is smaller for it. If a μStats widget is still on the
  desktop, Control-click it and choose Remove Widget.

## 0.2.4

### New

- A Tools tab in the panel, for what μStats does rather than what it measures.
- Keep the Mac awake: one switch holds both the Mac and the display awake until you turn
  it off, and stays on across a restart of μStats.
- Fans at full speed, on Apple silicon: every fan at its own maximum, back to automatic
  when you turn it off or quit μStats. It needs a small helper that runs as root,
  installed only when you choose Set Up and removable with Remove Helper. The panel shows
  each fan's speed and mode as the hardware reports them.

### Improved

- The Now, Today, Chip and Tools selector is as wide as its words, so four tabs no
  longer fill the top of the panel.

## 0.2.3

### Improved

- The panel opens as the active window, so its glass and the Now, Today and Chip
  selector are drawn in full from the first frame, and one click opens a module. The
  keyboard goes back to the app you were using when the panel closes.
- Updates now live in Settings > About, with Install and Skip This Version. The gear in
  the panel keeps its badge and opens About while an update is waiting.
- The panel appears at once and fades only as it closes. Buttons and rows answer a
  press, and the panel's corners follow the cards inside it.

### Fixed

- Opening a module whose content arrives a moment later, such as System with "Keeping
  the Mac awake", no longer pushes the top of the panel out of view.

## 0.2.2

### New

- `mustats://toggle/<module>` toggles a panel module the way a row click does, for
  automation.

### Fixed

- A module could open as a stub of the panel on macOS 15: the disclosure now
  measures the final hierarchy only after SwiftUI has committed it, and finishes
  when both animations have landed.
- A crash when a module finished opening or collapsing inside SwiftUI's render
  pass: the closing measure no longer reenters the run loop.
- Tested on an Intel Mac running macOS 15 Sequoia.

## 0.2.1

### New

- A new app icon: a serif μ with the status dot, on the chip's floorplan drawn as a load
  map, where a darker cell is a busier one.

## 0.2.0

### New

- Chip view redrawn as the real package: the die with its cores, the GPU and the memory
  modules beside it. Each core glows with its own load, the memory cells fill with app,
  wired and compressed memory, and the die warms with the processor's temperature.
- This Mac's usual: charts show the range this Mac normally sits in at this hour, learnt
  from its own 30 days of history. The status line adds "usually 23%" beside a reading.
- Apps, not processes: the Top Processes module and the lists in CPU, Memory and Battery
  show one row per app with all of its helpers added up, with CPU, memory and energy
  side by side. Click a column to rank by it.
- Since you last looked: when the Mac is calm now, the status line says what happened
  while the panel was closed, for example "CPU peaked at 91% at 14:20, Xcode".
- The panel opens on the module that needs attention, and folds it again when it closes.
- Calm rows step back when another row needs attention.
- Disk forecast: "Disk full in about 12 days" when the startup disk keeps filling.
- Before and after a macOS update: the System module compares a typical hour of the week
  before the update with the days since.
- One download for Apple silicon and Intel Macs.
- Optional gauges under the module rows (Settings > Panel).

### Improved

- The network reads addresses and routes only when macOS reports a change.
- An hour of history is built from that hour, not from the whole day.
- Tests now fail when a hot path costs more than its budget.

## 0.1.1

### Fixed

- `mustats version` reports the real version when run through the Homebrew link.
- The D-S-K caption beside the disk bar is aligned on one left edge.

## 0.1.0

### New

- Activity rings in the menu bar, up to three, with six colour sets or your own colours.
- Rings and text readouts side by side, for example rings for CPU, memory and disk with
  temperature and network as text.
- A summary line that names what is wrong and which process is causing it.
- Today view: the last 24 hours of CPU with the notable moments marked.
- Chip view: a live floor plan of the cores, GPU and memory.
- Desktop widgets, Rings and Overview, in small, medium and large, set up from the app.
- Smart alerts for CPU, memory pressure, temperature, battery and disk.
- Per-process energy, and a `mustats` command-line tool.
- Update notice at the top of the panel, with Install and Skip, and a badge on the
  Settings button while an update is waiting.
- Settings > Panel: choose when the status line shows, which modules appear, and every
  part of their details. Hidden parts are not read.
