# <img src="assets/logo.svg" alt="WattDock" width="72" align="absmiddle"> WattDock

A native macOS menu bar utility for inspecting power input, system load, AC adapter capacity, and connected USB devices. Written in Swift with AppKit, SwiftUI and read-only IOKit queries. No extra runtime, network access, administrator service, or kernel extension.

## Quick start

1. [Download the latest release](https://github.com/refonzy/wattdock/releases/latest) for your Mac's architecture (Apple Silicon: arm64).
2. Open the DMG and drag WattDock.app to Applications, or extract the ZIP and move WattDock.app to Applications.
3. Open WattDock. The dashboard opens in a simple normal window on launch. The menu bar lightning icon reopens it. Select Settings to choose the main reading, show or hide the graph, electrical details, physical ports and USB device list, or configure the watt alert. Preferences are saved locally.

The release is ad-hoc signed, not Apple notarized. macOS may block a downloaded app; it can instead be built locally from the source with Apple's Command Line Tools.

### Build from source

macOS 13+ (Apple Silicon recommended; this first release is tested on M2). Install the Command Line Tools if necessary with `xcode-select --install`.

```bash
bash scripts/build.sh
open build/v0.1.2/WattDock.app
```

The build runs built-in parser and state tests and creates a ZIP and DMG. Version 0.1.2 passed a real visible-window, settings transition and status-item smoke test on M2. Run the optional UI test from a logged-in macOS desktop with `build/v0.1.2/WattDock.app/Contents/MacOS/WattDock --ui-smoke-test`. To capture a non-sensitive JSON snapshot:

```bash
build/v0.1.2/WattDock.app/Contents/MacOS/WattDock --diagnose
```

## What each reading means

| Reading | Meaning |
| --- | --- |
| Adapter capacity | Reported negotiated adapter wattage, not real-time consumption. |
| Estimated input | Mac-reported input power telemetry, cross-checked with voltage × current. |
| Estimated system load | The system-reported load estimate, when available. |
| Net battery power | Voltage × signed current; positive means energy entering the battery. |
| Physical ports | Best-effort active status and negotiated incoming power option from the IORegistry, where exposed. |
| USB inventory | Enumerated USB devices; reported current request/availability when the registry exposes those fields. This is not actual current draw. |

The power graph shows sampled estimates for the selected input or system-load metric. Unknown readings are shown as a dash, never as zero. Hardware telemetry properties vary by Mac and OS release and are not a stable public contract. The port status is not a guarantee of power direction or individual device draw.

## Watt alert, not a hardware limit

Select an input or system-load threshold. The panel and menu-bar text highlight readings above it. Optional local notifications are available on request. The app **does not** alter USB-C/Power Delivery contracts, cap power delivered to a phone, or set battery charge limits. macOS doesn't expose a documented, general-purpose API for actual per-device USB output wattage or adjustable source wattage. A compatible inline USB-C PD power meter and controllable power supply would be required for accurate device-specific measurement and control. A charge-only cable may not enumerate a device.

Do not equate the Mac's total input or a USB current budget with power delivered to an individual phone.

## Privacy and testing

No internet requests, telemetry uploads, device serial numbers, or logs are collected. History is in-memory, and the chosen display metric and alert threshold are saved locally. The JSON report is copied only when requested.

The first version was developed with AI coding assistance and tested on Apple Silicon; contributions and reproducible issues are welcome. Please include the macOS version and a sanitized report if useful.

MIT licensed. Read-only API reference: [IOPS adapter watts](https://developer.apple.com/documentation/iokit/kiopspoweradapterwattskey) and [IOUSBHostDevice](https://developer.apple.com/documentation/usbdriverkit/iousbhostdevice).
