# Wiremark

A native macOS network monitor for seeing what is using bandwidth, tracking a monthly data budget, and investigating traffic spikes. On macOS 26 and later, the dark interface uses Apple’s Liquid Glass for key controls. Earlier macOS versions and Reduce Transparency use solid dark controls.

## Open Wiremark

Unzip `dist/Wiremark.zip`, move `Wiremark.app` to Applications, and open it. The universal build targets Apple silicon and Intel Macs on macOS 14 or later. This local build is ad-hoc signed. Public distribution requires Developer ID signing and notarization.

Wiremark starts recording as soon as it opens and keeps monitoring when the dashboard window closes. The menu bar uses a compact two-line readout with download on top and upload below. Click it for full rates. Settings also offers an icon-only mode. Quit Wiremark or use **Pause Monitoring** to stop sampling. Enable **Open at login** in Settings for collection after signing in. Use **Settings → Preview data** to explore a set of examples in a temporary database.

## What you can do

| Screen | Features |
| --- | --- |
| **Overview** | This month’s usage, current speeds, seven-day chart, current network, and top processes with their macOS app icons where available. Set a monthly budget to see the balance. A month-end estimate appears after at least one day of elapsed tracking in the month. |
| **Live Monitor** | Download and upload rates over 60 seconds, 5 minutes, or 15 minutes. Filter by interface, search active processes, and select a process to isolate its traffic. |
| **Activity** | Device, process, and endpoint history. Choose a preset or dates, filter by network or interface, switch between timeline and heatmap, or drag across the timeline to zoom. Search or sort the breakdown and export the visible range as a timeline or breakdown CSV. |
| **Networks** | Review downloaded and uploaded data per router. Open a row for filtered history or click its pencil to name it Home, Office, or another label. |
| **Alerts** | Configure a monthly budget warning and cap event, a combined throughput threshold, and spike detection. Review stored alerts or enable macOS notifications in Settings. |
| **Settings** | Control sampling mode, menu-bar display, Wi-Fi names, login startup, app and endpoint recording, local retention, and history deletion. |

## How the measurements work

- **Device traffic.** Wiremark reads 64-bit macOS interface counters at a rate that adapts to what’s open and to Low Power Mode. The overall total uses Wi-Fi and Ethernet. Tunnel and loopback interfaces can be inspected individually. Excluding those interfaces from the device total avoids counting traffic at multiple layers. Device totals include local network transfers and protocol overhead and can differ from an ISP bill.
- **Router usage.** Wiremark uses the configured gateway’s hardware address from the Mac’s existing IPv4 ARP or IPv6 neighbor cache. It stores a salted identifier rather than the hardware address. Typical access points that share the same upstream gateway share one profile. Separate router hardware gets separate profiles, even when the routers use the same IP address. A gateway replacement creates a new profile. Wi-Fi names are optional and depend on macOS Location Services. Traffic without a reliable assignment, including history from before Wiremark 1.1, appears as **Unassigned**.
- **Process and endpoint traffic.** Wiremark reads numeric TCP and UDP socket statistics from the macOS `nettop` utility. Process names and remote IP addresses come from the snapshots. Wiremark opens `nettop` for each sampling round and resolves app icons only when their rows are displayed. Router-filtered process and endpoint history includes socket traffic Wiremark could associate with a physical interface and a stable router. A sampled connection can disappear between reads, and VPNs or proxies can limit attribution or account for traffic at different layers. Observed process and endpoint totals can differ from interface totals. An endpoint can be resolved on demand using the system’s reverse DNS resolver. A reverse DNS result can refer to shared infrastructure.
- **History and estimates.** Traffic is written in one-minute buckets to a local SQLite database. Longer chart ranges combine buckets into larger intervals. Date selections include whole stored minutes and use an exclusive end boundary. The timeline uses smooth curves that pass through the recorded values and leave gaps between unobserved intervals. Hover to inspect the measured value of a sample or time bucket. Paused, sleeping, and closed periods can leave gaps. The monthly estimate scales recorded usage by elapsed time and can be low when monitoring was intermittent.
- **Energy and performance.** Automatic mode samples interface counters every second with Live Monitor visible, around every three seconds in other foreground views, and every 8–15 seconds in the background. It uses slower one-shot process sampling outside Live Monitor and batches background database writes about every 45 seconds. Low impact and macOS Low Power Mode slow sampling further. Short spikes and connections are easier to miss at longer intervals. Sampling pauses during sleep.
- **Local data.** The database lives at `~/Library/Application Support/Wiremark/traffic.sqlite3`. History retention defaults to 90 days. Wiremark collects counters and metadata without reading packet payloads. It has no account or telemetry and stores history on this Mac.

## Build from source

With Xcode or the macOS Command Line Tools installed, from the project root run:

```sh
swift test
./Scripts/build-app.sh
open dist/Wiremark.app
```

Pass `arm64` or `x86_64` to the build script to create a single-architecture build. To launch directly into preview, use `open dist/Wiremark.app --args --preview` while Wiremark is closed.

Platform documentation: [MenuBarExtra](https://developer.apple.com/documentation/swiftui/menubarextra), [SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice), [NSWorkspace](https://developer.apple.com/documentation/appkit/nsworkspace), [Core WLAN](https://developer.apple.com/documentation/CoreWLAN), and the macOS `man nettop` manual.
