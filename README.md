# SysBar

A small always-on-top system monitor for macOS (Apple Silicon). It floats over every app and Space and shows:

- CPU usage (total and per core)
- GPU usage
- Heat: CPU die temperature (average and hottest core), SSD, battery, and the macOS thermal state
- RAM used (same formula as Activity Monitor's "Memory Used") and swap
- Network download/upload speed and totals since launch
- Storage free/used on the startup disk

## How it behaves

- **Horizontal at the top or bottom, vertical at the sides.** Drag the bar anywhere, on any display. Drop it near the left or right edge and it turns into a vertical strip stuck to that side. Drop it anywhere else and it stays a horizontal bar, snapping flush to the top or bottom edge when close.
- **Top edge:** on displays without a notch it sits flush with the very top of the screen. On the MacBook's built-in screen it sits just under the menu bar, so the notch doesn't hide it.
- **Click to expand** into a details panel with 90-second graphs for each stat. It grows away from the edge it's docked to. Click again to collapse, and it goes back to exactly where it was.
- **Right-click → Quit SysBar.**
- Values turn green, yellow or red as they get busier. Position and orientation are remembered between launches.

## Build and run

Only the Xcode Command Line Tools are needed (no Xcode project):

```bash
./build.sh
open SysBar.app
```

Self-check (samples every stat twice and checks the readings are sane):

```bash
SysBar.app/Contents/MacOS/SysBar --selftest
```

## Notes

- Temperatures use the private IOHID sensor API, because Apple has no public way to read them on Apple Silicon. A future macOS update could break them; every other stat uses public APIs.
- GPU usage comes from the IOAccelerator "Device Utilization %" counter.
- Network speed counts only `en*` interfaces (Wi-Fi/Ethernet), so VPN traffic isn't counted twice.
- Not built (yet): launch at login, fan speed, disk read/write speed.
