<p align="center">
  <img src="Resources/Wiremark.png" width="112" height="112" alt="Wiremark app icon">
</p>

<h1 align="center">Wiremark</h1>

<p align="center">
  A lightweight, local-first network usage monitor for macOS.
</p>

<p align="center">
  <a href="https://github.com/Lekshan-Rajapaksha/wiremark/releases/latest/download/Wiremark.dmg"><strong>Download for Mac</strong></a>
  · <a href="https://github.com/Lekshan-Rajapaksha/wiremark/releases">Releases</a>
  · <a href="https://github.com/Lekshan-Rajapaksha/wiremark/archive/refs/heads/main.zip">Download source code</a>
</p>

Wiremark shows what is using your Mac’s bandwidth, how much data you used on each network, and whether you are approaching a monthly data budget. It runs in the menu bar and stores history on your Mac.

## Screenshots

Captured from Wiremark running in **Preview Data** mode.

### Overview

![Monthly usage, current throughput, router totals, and seven days of download and upload curves](Resources/Screenshots/overview.png)

### Activity

![Seven days of recorded app traffic with download and upload curves and the app breakdown](Resources/Screenshots/activity.png)

### Live Monitor

![Live download and upload rates, a rolling throughput chart, and active processes with native app icons](Resources/Screenshots/live-monitor.png)

## Install

Wiremark supports **macOS 14 or later** on **Apple silicon and Intel**. Open `Wiremark.dmg`, drag **Wiremark** into the **Applications** folder shown in the disk image, then eject the image. Open Wiremark from Applications.

Check the [release notes](https://github.com/Lekshan-Rajapaksha/wiremark/releases/latest) for signing and notarization status. macOS Gatekeeper may block downloaded builds that lack Apple notarization. You can also [build from source](#build-from-source).

Recording starts when Wiremark opens. Close the dashboard with the red window button or **⌘W** to keep recording in the background. Use **Open Dashboard** in the menu bar to return, **Pause Monitoring** to take a break, or **Quit Wiremark** to stop recording and exit. Enable **Open at login** in Settings to start recording when you sign in. Try **Settings → Preview data** to see sample charts.

## Features

| View | What it shows |
| --- | --- |
| **Overview** | Monthly usage, seven-day trends, current speeds, and top processes with their macOS app icons. |
| **Live Monitor** | Download and upload over 60 seconds, 5 minutes, or 15 minutes. Filter by interface or focus on an active process. |
| **Activity** | Search and filter device, app, and endpoint history by date, interface, or network. Inspect a timeline or heatmap and export as CSV. |
| **Networks** | Download, upload, and total usage for each detected router. Give routers labels such as Home or Office. |
| **Alerts** | Monthly budget warnings, throughput thresholds, and spike detection, with optional macOS notifications. |
| **Menu bar** | Stacked download and upload rates, with an icon-only option. |

Live Monitor shows the time of the last sample and whether the reading is current. To inspect chart samples with the keyboard, tab to the chart and use the arrow keys. In Activity, press **Space** to mark a range start, move to the other end, and press **Return** to zoom. **Esc** clears the selection.

On macOS 26 and later, key controls use Apple’s Liquid Glass. Earlier macOS versions and Reduce Transparency use solid dark controls.

## Power and CPU

| Mode | What to expect |
| --- | --- |
| **Automatic** | Adapts to AC power, battery, macOS Low Power Mode, and dashboard visibility. Live Monitor keeps sampling frequently when you switch apps and slows down when its window is covered. |
| **Low impact** | Uses slower sampling even on AC power. |
| **Battery Saver** | Reads device and router counters about once a minute with the dashboard closed. App and endpoint collection runs only while Live Monitor is open. |

Background writes are batched. Wiremark pauses sampling during sleep, skips many idle socket reads, and formats menu-bar rates only when the compact display is enabled. Slower samples still capture cumulative device bytes. Brief throughput spikes and short-lived connections can be missed at slower rates. Short CPU measurements and battery life vary with network activity, hardware, and system settings.

To profile a running copy, find its PID in Activity Monitor and run the profiler for each sampling mode with Live Monitor visible, covered, and closed. Use at least 60 seconds per run, and keep power source and network activity comparable.

```sh
mkdir -p .build
xcrun clang -O2 -Wall -Wextra Scripts/profile-wiremark.c -o .build/profile-wiremark
.build/profile-wiremark <PID> 60
```

The profiler reports CPU time for Wiremark and its exited child processes, including `nettop`, package idle wakeups, and memory. On Macs that expose the process CPU energy counter, it also reports average CPU power for Wiremark itself. These measurements cover a short window and cannot predict battery life on their own.

## Measurements and privacy

- **Device usage** comes from the Mac’s 64-bit interface counters. The overall total combines Wi-Fi and Ethernet. Tunnel and loopback interfaces can be inspected separately. Device totals include local transfers and protocol overhead, so they can differ from an ISP bill.
- **Router usage** uses a salted identifier derived from the configured gateway’s hardware address in the local neighbor cache. Wiremark stores the identifier. Optional Wi-Fi names require Location Services. Traffic without a reliable router assignment appears under **Unassigned**.
- **Apps and endpoints** use one-shot snapshots from macOS `nettop`. App rows use the owning bundle’s icon, including for nested helpers. Standalone processes use a process symbol. Short connections, VPNs, and proxies can affect coverage. Endpoint hostname lookup is optional and uses the system’s reverse DNS resolver.
- **Charts and history** use local one-minute buckets. When a device, app, or endpoint counter sample spans multiple minutes, the app estimates each minute's share in proportion to elapsed time and preserves the total. Solid curves pass through the recorded or apportioned values. Dashed connections mark gaps in recording. SQLite history lives at `~/Library/Application Support/Wiremark/traffic.sqlite3` and defaults to 90 days of retention.
- **Data stays on the Mac.** Wiremark has no account or telemetry and does not inspect packet payloads.

## Build from source

Install **Xcode 26 or later**, then run:

```sh
git clone https://github.com/Lekshan-Rajapaksha/wiremark.git
cd wiremark
swift test
./Scripts/build-app.sh
open dist/Wiremark.app
```

The script creates a universal app, a drag-to-Applications installer at `dist/Wiremark.dmg`, and a ZIP archive. Pass `arm64` or `x86_64` for a single architecture. With the app closed, run `open dist/Wiremark.app --args --preview` to launch with sample data.

The project uses SwiftUI, AppKit, SystemConfiguration, IOKit, and SQLite. It has no third-party runtime dependencies.

## Publish a release

For public distribution, install a **Developer ID Application** certificate and its private key in your macOS Keychain. Save an Apple notarization profile in Keychain, then build the release DMG. `notarytool` prompts for your app-specific password when you create the profile. [Apple Developer ID](https://developer.apple.com/developer-id/) · [Apple’s notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow)

```sh
xcrun notarytool store-credentials Wiremark --apple-id '<Apple Account email>' --team-id '<Team ID>'
CODESIGN_IDENTITY='Developer ID Application: Your Name (TEAMID)' \
NOTARY_KEYCHAIN_PROFILE=Wiremark ./Scripts/build-app.sh
```

The script signs the app and DMG, waits for Apple to accept the submission, and attaches the notarization ticket. Run the installer check with the planned release tag before uploading `dist/Wiremark.dmg` as `Wiremark.dmg` on the latest GitHub release. The README download button resolves to that asset.

```sh
bash Scripts/verify-dmg.sh dist/Wiremark.dmg v1.4.0
```

GitHub Actions tests pull requests and `main` on Apple silicon and Intel. It also downloads and checks the installer when a release is published.

## License

Wiremark is available under the [MIT License](LICENSE).

Report reproducible bugs or request features through [GitHub Issues](https://github.com/Lekshan-Rajapaksha/wiremark/issues).
