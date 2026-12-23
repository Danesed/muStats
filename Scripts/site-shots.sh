#!/bin/bash
# Renders every picture of the app: site/shots/ in light and in dark for the website,
# and docs/screenshots/ for the README.
#
#   Scripts/site-shots.sh
#
# Every picture comes from `muStats --render`, which draws the real views on fixture
# data without a screen. Run it after a change to the look of the app.
set -euo pipefail

cd "$(dirname "$0")/.."
swift build >/dev/null
BIN="$(swift build --show-bin-path)/muStats"
OUT="site/shots"
DOCS="docs/screenshots"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
WANTED=()

# one <file.png> <surface> [render flags…]: one picture, started in the background,
# with any MUSTATS_* set by the caller. Four at a time.
one() {
  local file="$1" surface="$2" folder; shift 2
  WANTED+=("$file")
  while [ "$(jobs -rp | wc -l)" -ge 4 ]; do sleep 0.05; done
  folder="$(mktemp -d "$TMP/one.XXXXXX")"
  { "$BIN" --render "$surface" --out "$folder" "$@" >/dev/null 2>&1 && mv "$folder"/*.png "$file"; } &
}

# render <name> <surface> [render flags…]: the same picture in light and in dark.
render() {
  local name="$1" surface="$2"; shift 2
  one "$OUT/light/$name.png" "$surface" --scale 2 --light "$@"
  one "$OUT/dark/$name.png" "$surface" --scale 2 --dark "$@"
}

rm -rf "$OUT"
mkdir -p "$OUT/light" "$OUT/dark" "$DOCS/rings"

export MUSTATS_RENDER_CHIP=1
render panel-cpu    panel --scenario nominal --open cpu
render panel-network panel --scenario nominal --open network
render panel-alert  panel --scenario underLoad --open memory
render panel-apps   panel --scenario underLoad --open processes
MUSTATS_RENDER_RECAP=360 render panel-recap panel --scenario nominal
MUSTATS_RENDER_TAB=today render panel-today panel --scenario nominal
MUSTATS_RENDER_TAB=chip  render panel-chip  panel --scenario nominal
MUSTATS_RENDER_TAB=chip  render panel-chip-load panel --scenario underLoad
unset MUSTATS_RENDER_CHIP

# Every tool at once: a timed keep-awake session, the fans at 40%, a monitor, apps with
# their own volume and output, headphones, an external disk and a USB-C cable. Then the settings that
# choose the tools.
export MUSTATS_RENDER_AWAKE=163 MUSTATS_RENDER_FANS=1 MUSTATS_RENDER_SOUND=1 \
  MUSTATS_RENDER_MONITOR=70 MUSTATS_RENDER_DISK=held MUSTATS_RENDER_CABLE=1 \
  MUSTATS_RENDER_MICROPHONE=mac
MUSTATS_RENDER_TAB=tools render panel-tools panel --scenario nominal
MUSTATS_SETTINGS_TAB=tools render settings-tools settings --scenario nominal
unset MUSTATS_RENDER_AWAKE MUSTATS_RENDER_FANS MUSTATS_RENDER_SOUND \
  MUSTATS_RENDER_MONITOR MUSTATS_RENDER_DISK MUSTATS_RENDER_CABLE MUSTATS_RENDER_MICROPHONE
MUSTATS_SETTINGS_TAB=menuBar MUSTATS_RINGS=1 \
  one "$DOCS/settings-menubar.png" settings --scale 2 --dark --scenario nominal

# Top Processes, with a force quit asking and an app on the efficiency cores.
MUSTATS_RENDER_PROCESS="confirm:Xcode,demoted:Google Chrome" \
  render panel-actions panel --scenario underLoad --open processes

render menubar-base   menuBar --scenario nominal
MUSTATS_RINGS=1 render menubar-rings menuBar --scenario nominal \
  --menubar cpuTemperature,networkThroughput
render menubar-graphs menuBar --scenario nominal \
  --menubar cpuUsage:graph,memoryPressure:miniGraph,gpuUsage:textAndGraph,diskActivity:stackedPair,networkThroughput:statusDot
render menubar-icons  menuBar --scenario nominal \
  --menubar cpuTemperature:iconAndText,fanSpeed:iconAndText,diskFree:iconAndText,uptime:iconAndText,batteryTime,battery:battery
# The pills of the tools that are on: keep awake held with the lid closed, and the fans.
MUSTATS_RENDER_AWAKE=179 MUSTATS_RENDER_FANS=1 MUSTATS_RENDER_LID=1 \
  render menubar-tools menuBar --scenario nominal

# The twelve drawings of each indicator.
MUSTATS_RENDER_LOOKS=battery render menubar-battery menuBar --scenario nominal
MUSTATS_RENDER_LOOKS=wifi    render menubar-wifi    menuBar --scenario nominal

# The rings alone, once per colour set: the one readout asked for is already a ring.
for colors in aurora ocean sunset neon mono fitness; do
  MUSTATS_RINGS=1 MUSTATS_RING_COLORS=$colors one "$DOCS/rings/$colors.png" \
    menuBar --scale 4 --dark --scenario nominal --menubar cpuUsage
done
wait

for file in "${WANTED[@]}"; do
  [ -s "$file" ] || { echo "Not rendered: $file" >&2; exit 1; }
done

# The README shows some of the website's dark pictures.
for name in menubar-base menubar-graphs menubar-icons menubar-rings menubar-tools \
            menubar-battery menubar-wifi \
            panel-actions panel-alert panel-apps panel-chip panel-today panel-tools settings-tools; do
  cp "$OUT/dark/$name.png" "$DOCS/$name.png"
done

# The picture at the top of the README is the desk of the website, in both themes.
swiftc -O Scripts/page-shot.swift -o "$TMP/page-shot"
Scripts/site.sh "$TMP/site" >/dev/null
"$TMP/page-shot" "$TMP/site/index.html#shot-dark-2x"  "$DOCS/hero.png"       1940
"$TMP/page-shot" "$TMP/site/index.html#shot-light-2x" "$DOCS/hero-light.png" 1940

du -sh "$OUT" "$DOCS"
