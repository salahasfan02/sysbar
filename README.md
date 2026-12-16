<h1 align="center">SysBar</h1>

<p align="center">
  A tiny always-on-top system monitor for Apple Silicon Macs.<br>
  CPU · GPU · heat · RAM · network · storage, in a bar you can park on any edge of any screen.
</p>

<p align="center">
  <img src="docs/hero.png" alt="SysBar as a horizontal bar, expanded details panel, and vertical strip" width="900">
</p>

---

## Features

- **Live stats at a glance:** CPU, GPU, CPU temperature, RAM used, download and upload speed, and free disk space.
- **Colour-coded:** each value turns green, yellow or red as it gets busier.
- **Fits whichever edge you put it on:** a horizontal bar at the top or bottom of the screen, a vertical strip on the left or right side.
- **Click for details:** a panel with 90-second graphs, per-core CPU bars, every temperature sensor, memory and swap, network totals and disk usage.
- **Stays out of the way:** floats above every app, every Space and full-screen windows, with no Dock icon.
- **Remembers its spot:** position and orientation are kept between launches.
- **Native and light:** one Swift file, no dependencies, readings refreshed every 1.5 seconds.

## Screenshots

| Horizontal bar (top or bottom) | Vertical strip (left or right) |
| :---: | :---: |
| <img src="docs/bar.png" alt="Horizontal bar" width="560"> | <img src="docs/vertical.png" alt="Vertical strip" width="90"> |

**Expanded details panel** (click the bar):

<img src="docs/expanded.png" alt="Expanded details panel" width="520">

## How to use it

| Action | What happens |
| --- | --- |
| **Drag** | Move it anywhere, on any display. |
| **Drop near the left or right edge** | Becomes a vertical strip stuck to that side. |
| **Drop anywhere else** | Stays a horizontal bar and snaps flush to the top or bottom edge when close. |
| **Click** | Expands into the details panel, growing away from the edge it's docked to. Click again and it goes back exactly where it was. |
| **Right-click** | Menu with **Quit SysBar**. |

On screens without a notch the bar sits flush with the very top edge. On a MacBook's built-in screen it sits just under the menu bar, so the notch doesn't hide the middle of it.

## What it measures

| Stat | Source |
| --- | --- |
| CPU | Per-core load from `host_processor_info` |
| GPU | `Device Utilization %` from the IOAccelerator driver |
| Heat | CPU die sensors (average and hottest core), SSD and battery via the IOHID sensor service, plus the macOS thermal state |
| RAM | Same formula as Activity Monitor's "Memory Used" (app + wired + compressed), plus swap |
| Network | Wi-Fi/Ethernet (`en*`) byte counters, as speed and totals since launch |
| Storage | Free and used space on the startup disk |

## Install

1. Download **SysBar.zip** from the [latest release](../../releases/latest) and unzip it.
2. Move **SysBar.app** to your Applications folder.
3. The app isn't notarised by Apple, so the first launch is blocked. Either right-click it and choose **Open**, or run:

   ```bash
   xattr -dr com.apple.quarantine /Applications/SysBar.app
   ```

Needs an Apple Silicon Mac on macOS 14 or later.

## Build from source

Only the Xcode Command Line Tools are needed (`xcode-select --install`), no Xcode project:

```bash
./build.sh
open SysBar.app
```

Self-check (samples every stat twice and checks each reading is sane):

```bash
SysBar.app/Contents/MacOS/SysBar --selftest
```

## Known limits

- Temperatures come from a private macOS API, because Apple has no public way to read them on Apple Silicon. A future macOS update could break them. Every other stat uses public APIs.
- Network speed counts only Wi-Fi and Ethernet, so VPN traffic isn't counted twice.
- Not built yet: launch at login, fan speed, disk read/write speed.
